"""Handle "chat.*" frames from a signed-in user's /ws connection.

Client frames:
    {"type": "chat.send",      "payload": {"conversation_id", "client_id", "content",
                                           "reply_to_id"?, "signature"?}}
    {"type": "chat.delivered", "payload": {"message_ids": [...]}}
    {"type": "chat.read",      "payload": {"conversation_id", "up_to_message_id"}}
    {"type": "chat.typing",    "payload": {"conversation_id", "typing": true|false}}
    {"type": "chat.watch",     "payload": {"user_id"}}   online / last seen updates
    {"type": "chat.unwatch",   "payload": {"user_id"}}
"""

import logging
from uuid import UUID

from app.database.session import AsyncSessionLocal
from app.models.user import User
from app.services import chat_service, presence
from app.services.chat_service import ChatError, message_json
from app.websocket.connection_manager import manager

logger = logging.getLogger(__name__)


def _uuid(value) -> UUID:
    try:
        return UUID(str(value))
    except (ValueError, TypeError):
        raise ChatError("Invalid id")


async def _error(user: str, detail: str, client_id=None) -> None:
    payload = {"detail": detail}
    if client_id is not None:
        payload["client_id"] = client_id
    await manager.send_json(user, {"from": "server", "type": "chat.error", "payload": payload})


async def handle_chat(user_id: str, data: dict) -> None:
    payload = data.get("payload") if isinstance(data.get("payload"), dict) else {}
    kind = data.get("type")
    client_id = payload.get("client_id")

    try:
        user = _uuid(user_id)
    except ChatError:
        await _error(user_id, "Chat needs a signed-in account")
        return

    try:
        if kind == "chat.send":
            await _send(user, user_id, payload)
        elif kind == "chat.delivered":
            ids = payload.get("message_ids")
            if not isinstance(ids, list):
                raise ChatError("message_ids must be a list")
            await chat_service.mark_delivered(user, [_uuid(i) for i in ids])
        elif kind == "chat.read":
            await chat_service.mark_read(
                user,
                _uuid(payload.get("conversation_id")),
                _uuid(payload.get("up_to_message_id")),
            )
        elif kind == "chat.typing":
            await chat_service.relay_typing(
                user, _uuid(payload.get("conversation_id")), bool(payload.get("typing"))
            )
        elif kind == "chat.watch":
            await presence.watch(user, _uuid(payload.get("user_id")))
        elif kind == "chat.unwatch":
            presence.unwatch(user, _uuid(payload.get("user_id")))
        else:
            raise ChatError(f"Unknown chat event {kind!r}")
    except ChatError as e:
        await _error(user_id, e.detail, client_id)
    except Exception:
        logger.exception(f"chat event {kind!r} from {user_id!r} failed")
        await _error(user_id, "Server error", client_id)


async def _send(user: UUID, user_id: str, payload: dict) -> None:
    client_id = payload.get("client_id")
    if not isinstance(client_id, str) or not 1 <= len(client_id) <= 64:
        raise ChatError("client_id (1-64 characters) is required")
    if chat_service.over_send_limit(user):
        raise ChatError("Too many messages. Slow down.")

    async with AsyncSessionLocal() as db:
        sender = await db.get(User, user)
        sender_name = sender.username if sender else "someone"

    message = await chat_service.send_message(
        user,
        sender_name,
        _uuid(payload.get("conversation_id")),
        payload.get("content"),
        client_id,
        _uuid(payload["reply_to_id"]) if payload.get("reply_to_id") else None,
        payload.get("signature"),
        _uuid(payload["media_id"]) if payload.get("media_id") else None,
    )
    await manager.send_json(
        user_id,
        {
            "from": "server",
            "type": "chat.sent",
            "payload": {"client_id": client_id, "message": message_json(message)},
        },
    )
