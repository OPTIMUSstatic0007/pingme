"""
WebRTC signaling relay.

Secure route: /ws
    Authenticate with the access token, either as a header
        Authorization: Bearer <access token>
    or, for clients that cannot set headers, as the first frame (within 10 s):
        {"type": "auth", "token": "<access token>"}
    The server replies {"from": "server", "type": "connected",
    "payload": {"user_id": "<your id>"}} and then relays messages.

Dev-only route: /ws/{user_id}
    Exists only when ALLOW_INSECURE_DEV_WS=true. Trusts the ID in the URL.
"""

import asyncio
import json
import logging
from uuid import UUID

from fastapi import APIRouter, HTTPException, WebSocket, WebSocketDisconnect
from pydantic import ValidationError

from app.core.config import settings
from app.core.dependencies import user_from_access_token
from app.core.rate_limit import limiter
from app.database.session import AsyncSessionLocal
from app.schemas.signaling import SignalingMessage
from app.services.chat_service import deliver_pending
from app.services.presence import announce, unwatch
from app.websocket.call_tracker import CallTracker
from app.websocket.chat_handler import handle_chat
from app.websocket.connection_manager import manager
from app.websocket.events import (
    AUTH_TIMEOUT_SECONDS,
    CLOSE_MESSAGE_TOO_BIG,
    CLOSE_POLICY_VIOLATION,
    CLOSE_UNAUTHORIZED,
    CLOSE_UNSUPPORTED_DATA,
    WS_MESSAGE_LIMIT,
    WS_MESSAGE_WINDOW_SECONDS,
)

logger = logging.getLogger(__name__)

router = APIRouter(
    tags=["Websocket"],
)


async def send_to_user(user_id: str, message: dict) -> bool:
    return await manager.send_json(user_id, message)


_background_tasks: set[asyncio.Task] = set()


def _task_done(task: asyncio.Task) -> None:
    _background_tasks.discard(task)
    if not task.cancelled() and task.exception() is not None:
        logger.error("background task failed", exc_info=task.exception())


def run_detached(coro) -> None:
    """Run work to completion in the background, even if the caller is cancelled."""
    task = asyncio.ensure_future(coro)
    _background_tasks.add(task)
    task.add_done_callback(_task_done)


call_tracker = CallTracker(
    send=send_to_user,
    is_online=lambda user_id: user_id in manager.active_connections,
)


async def _user_id_for_token(token: str) -> str | None:
    async with AsyncSessionLocal() as db:
        try:
            user = await user_from_access_token(token, db)
        except HTTPException:
            return None
    return str(user.id)


def _bearer_token(websocket: WebSocket) -> str | None:
    header = websocket.headers.get("authorization", "")
    scheme, _, token = header.partition(" ")
    if scheme.lower() == "bearer" and token:
        return token.strip()
    return None


async def _token_from_first_frame(websocket: WebSocket) -> str | None:
    try:
        raw = await asyncio.wait_for(websocket.receive_text(), timeout=AUTH_TIMEOUT_SECONDS)
        data = json.loads(raw)
    except (asyncio.TimeoutError, json.JSONDecodeError, RuntimeError, WebSocketDisconnect):
        return None
    if isinstance(data, dict) and data.get("type") == "auth" and isinstance(data.get("token"), str):
        return data["token"]
    return None


@router.websocket("/ws")
async def secure_websocket_endpoint(websocket: WebSocket):
    header_token = _bearer_token(websocket)

    if header_token is not None:
        user_id = await _user_id_for_token(header_token)
        if user_id is None:
            # Reject the handshake itself.
            await websocket.close(code=CLOSE_UNAUTHORIZED)
            return
        await manager.connect(user_id, websocket)
    else:
        await websocket.accept()
        token = await _token_from_first_frame(websocket)
        user_id = await _user_id_for_token(token) if token else None
        if user_id is None:
            await websocket.close(code=CLOSE_UNAUTHORIZED, reason="authentication required")
            return
        await manager.connect(user_id, websocket, accept=False)

    await websocket.send_json(
        {"from": "server", "type": "connected", "payload": {"user_id": user_id}}
    )
    await call_tracker.on_connect(user_id)
    run_detached(announce(user_id))
    try:
        await deliver_pending(UUID(user_id))
    except Exception:
        logger.exception(f"could not deliver pending messages to {user_id!r}")
    await _relay_loop(websocket, user_id)


async def insecure_dev_websocket_endpoint(websocket: WebSocket, user_id: str):
    await manager.connect(user_id, websocket)
    await call_tracker.on_connect(user_id)
    await _relay_loop(websocket, user_id)


if settings.ALLOW_INSECURE_DEV_WS:
    logger.warning(
        "ALLOW_INSECURE_DEV_WS is on: /ws/{user_id} trusts the URL. Never use this in production."
    )
    router.add_api_websocket_route("/ws/{user_id}", insecure_dev_websocket_endpoint)


async def _relay_loop(websocket: WebSocket, user_id: str) -> None:
    logger.info(
        f"connected user={user_id!r} client={websocket.client} "
        f"active={list(manager.active_connections.keys())}"
    )
    try:
        while True:
            event = await websocket.receive()
            if event["type"] == "websocket.disconnect":
                logger.info(f"peer-close user={user_id!r} code={event.get('code')}")
                break

            text_data = event.get("text")
            if text_data is None:
                logger.warning(f"unsupported binary frame from user={user_id!r}")
                await websocket.close(code=CLOSE_UNSUPPORTED_DATA, reason="text JSON required")
                break

            if len(text_data.encode("utf-8")) > settings.WS_MAX_MESSAGE_BYTES:
                logger.warning(f"oversized frame from user={user_id!r}")
                await websocket.close(code=CLOSE_MESSAGE_TOO_BIG, reason="message too big")
                break

            if settings.RATE_LIMIT_ENABLED and limiter.hit(
                f"ws:{user_id}", WS_MESSAGE_LIMIT, WS_MESSAGE_WINDOW_SECONDS
            ):
                logger.warning(f"rate limit hit by user={user_id!r}")
                await websocket.close(code=CLOSE_POLICY_VIOLATION, reason="too many messages")
                break

            await _relay(user_id, text_data)
    except WebSocketDisconnect as exc:
        logger.info(f"websocket-disconnect user={user_id!r} code={exc.code}")
    except Exception:
        logger.exception(f"connection error for user={user_id!r}")
    finally:
        removed = manager.disconnect(user_id, websocket)
        if removed:
            # Only when this was the user's current connection; a reconnect
            # that replaced it keeps the call going. Runs as its own task so
            # the peer is still told even if this handler is being cancelled.
            run_detached(call_tracker.on_disconnect(user_id))
            unwatch(user_id)
            run_detached(announce(user_id))
        logger.info(
            f"cleanup user={user_id!r} removed={removed} "
            f"active={list(manager.active_connections.keys())}"
        )


async def _relay(sender_id: str, text_data: str) -> None:
    try:
        data = json.loads(text_data)
    except json.JSONDecodeError:
        logger.warning(f"ignored invalid JSON from {sender_id!r}")
        return

    if isinstance(data, dict) and str(data.get("type", "")).startswith("chat."):
        await handle_chat(sender_id, data)
        return

    try:
        message = SignalingMessage(**data)
    except (TypeError, ValidationError) as e:
        logger.warning(f"ignored invalid message from {sender_id!r}: {type(e).__name__}")
        return

    if message.to == sender_id:
        return

    if not await call_tracker.on_message(sender_id, message):
        return

    delivered = await send_to_user(
        message.to, {"from": sender_id, "type": message.type, "payload": message.payload}
    )
    if delivered:
        logger.debug(f"relayed {message.type} from={sender_id!r} to={message.to!r}")
    else:
        logger.info(f"recipient {message.to!r} not connected")
