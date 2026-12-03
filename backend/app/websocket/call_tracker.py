"""
Tracks live calls on the server.

The server follows each call (ring, answer, hang up) so it can:
- end unanswered calls after CALL_RING_TIMEOUT_SECONDS (missed call)
- tell a second caller the person is busy
- wake an offline callee's phone with a push (Phase 3); if they have no
  registered phone, tell the caller the person is offline
- hand a waiting call to the callee as soon as their app connects
- tell the other side when someone drops off mid-call
- refuse offer/answer/ICE messages between people who are not in a call
- write every call to the calls table (call history)

Server notices reuse the message types the app already handles, with
"from" set to the other person and a "reason" in the payload:
    caller gets  {"type": "reject", "payload": {"reason": "busy" | "unavailable" | "no-answer" ...}}
    callee gets  {"type": "cancel", "payload": {"reason": "no-answer" | "disconnected"}}
    peer gets    {"type": "hangup", "payload": {"reason": "disconnected"}}

State lives in memory, so a server restart drops live calls; on startup the
calls still marked ringing/active are closed as failed.
"""

import asyncio
import logging
from dataclasses import dataclass, field
from typing import Awaitable, Callable
from uuid import UUID, uuid4

from app.core.config import settings
from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.call import Call, CallStatus
from app.repositories.call_repository import CallRepository
from app.repositories.user_repository import UserRepository
from app.schemas.signaling import SignalingMessage
from app.services.privacy import blocked_either_way
from app.services.push_service import get_push_sender, has_push_tokens

logger = logging.getLogger(__name__)

SendFn = Callable[[str, dict], Awaitable[bool]]
IsOnlineFn = Callable[[str], bool]

# Media messages are only relayed between two people in the same call.
MEDIA_TYPES = {"offer", "answer", "ice-candidate", "call-start", "call-end", "video-state"}

RINGING = "ringing"
ACTIVE = "active"


def _as_uuid(value: str) -> UUID | None:
    try:
        return UUID(value)
    except (ValueError, TypeError):
        return None


@dataclass
class LiveCall:
    caller: str
    callee: str
    is_video: bool = False
    id: UUID = field(default_factory=uuid4)
    state: str = RINGING
    recorded: bool = False
    pushed: bool = False  # callee was offline and woken by push
    caller_name: str | None = None
    timeout_task: asyncio.Task | None = None

    def peer_of(self, user_id: str) -> str:
        return self.callee if user_id == self.caller else self.caller

    def involves(self, a: str, b: str) -> bool:
        return {a, b} == {self.caller, self.callee}


class CallTracker:
    def __init__(self, send: SendFn, is_online: IsOnlineFn):
        self._send = send
        self._is_online = is_online
        self._by_user: dict[str, LiveCall] = {}

    # --- queries -------------------------------------------------------------

    def call_of(self, user_id: str) -> LiveCall | None:
        return self._by_user.get(user_id)

    def call_between(self, a: str, b: str) -> LiveCall | None:
        call = self._by_user.get(a)
        return call if call is not None and call.involves(a, b) else None

    def reset(self) -> None:
        for call in set(self._by_user.values()):
            if call.timeout_task is not None:
                call.timeout_task.cancel()
        self._by_user.clear()

    # --- incoming messages ---------------------------------------------------

    async def on_message(self, sender: str, message: SignalingMessage) -> bool:
        """Update call state. Returns True if the message should be relayed."""
        handler = {
            "call": self._on_call,
            "accept": self._on_accept,
            "reject": self._on_reject,
            "cancel": self._on_cancel,
            "hangup": self._on_hangup,
        }.get(message.type)

        if handler is not None:
            return await handler(sender, message)

        if message.type in MEDIA_TYPES:
            if self.call_between(sender, message.to) is None:
                logger.info(f"dropped {message.type} {sender!r}->{message.to!r}: not in a call")
                return False
        return True

    async def _on_call(self, sender: str, message: SignalingMessage) -> bool:
        callee = message.to
        existing = self.call_of(sender)
        if existing is not None:
            if existing.callee == callee and existing.state == RINGING:
                return False  # repeated invite for the same call
            await self._notify(sender, callee, "reject", "already-in-call")
            return False

        call = LiveCall(caller=sender, callee=callee, is_video=bool(message.payload.get("video")))
        call.caller_name = await self._username(sender)

        if await self._blocked(sender, callee):
            # Looks like any unreachable phone: no ring, no push, no hint of the block.
            await self._notify(sender, callee, "reject", "unavailable")
            return False

        if not self._is_online(callee):
            if await self._can_push(callee):
                # Ring the phone by push; the call waits for the app to connect.
                self._start_ringing(call)
                call.pushed = True
                await self._record_start(call)
                if await self._push_incoming_call(call) == 0:
                    # No phone accepted the push (e.g. all tokens dead).
                    await self._finish(call, CallStatus.UNAVAILABLE, reason="push-failed")
                    await self._notify(sender, callee, "reject", "unavailable", call.id)
                return False
            await self._record_finished(call, CallStatus.UNAVAILABLE)
            await self._notify(sender, callee, "reject", "unavailable", call.id)
            return False

        if self.call_of(callee) is not None:
            await self._record_finished(call, CallStatus.BUSY)
            await self._notify(sender, callee, "reject", "busy", call.id)
            return False

        self._start_ringing(call)
        await self._record_start(call)

        message.payload["call_id"] = str(call.id)
        message.payload["caller_name"] = call.caller_name
        return True

    async def _on_accept(self, sender: str, message: SignalingMessage) -> bool:
        call = self.call_between(sender, message.to)
        if call is None or call.callee != sender or call.state != RINGING:
            return False
        call.state = ACTIVE
        self._cancel_timeout(call)
        await self._record(call, status=CallStatus.ACTIVE, answered_at=utcnow())
        return True

    async def _on_reject(self, sender: str, message: SignalingMessage) -> bool:
        call = self.call_between(sender, message.to)
        if call is None or call.callee != sender or call.state != RINGING:
            return False
        await self._finish(call, CallStatus.REJECTED)
        return True

    async def _on_cancel(self, sender: str, message: SignalingMessage) -> bool:
        call = self.call_between(sender, message.to)
        if call is None or call.caller != sender or call.state != RINGING:
            return False
        await self._finish(call, CallStatus.CANCELLED)
        await self._push_ring_stopped(call, "cancelled")
        return True

    async def _on_hangup(self, sender: str, message: SignalingMessage) -> bool:
        call = self.call_between(sender, message.to)
        if call is not None:
            if call.state == ACTIVE:
                await self._finish(call, CallStatus.ENDED, reason="hangup")
            elif sender == call.caller:
                await self._finish(call, CallStatus.CANCELLED)
            else:
                await self._finish(call, CallStatus.REJECTED)
        # Relay even without a tracked call so both apps can clean up.
        return True

    async def decline(self, callee: str, call_id: str) -> bool:
        """Callee declined from the phone's incoming-call screen (app not connected)."""
        call = self.call_of(callee)
        if call is None or str(call.id) != call_id:
            return False
        if call.callee != callee or call.state != RINGING:
            return False
        await self._finish(call, CallStatus.REJECTED, reason="declined")
        await self._notify(call.caller, callee, "reject", "declined", call.id)
        return True

    # --- connection and timer events ------------------------------------------

    async def on_connect(self, user_id: str) -> None:
        """Hand a call that is still ringing for this user to their new connection."""
        call = self.call_of(user_id)
        if call is None or call.callee != user_id or call.state != RINGING:
            return
        payload = {
            "call_id": str(call.id),
            "video": call.is_video,
            "caller_name": call.caller_name,
        }
        await self._send(user_id, {"from": call.caller, "type": "call", "payload": payload})

    async def on_disconnect(self, user_id: str) -> None:
        """The user's last connection closed: end their call and tell the peer."""
        call = self.call_of(user_id)
        if call is None:
            return
        peer = call.peer_of(user_id)

        if call.state == ACTIVE:
            await self._finish(call, CallStatus.ENDED, reason="disconnected")
            await self._notify(peer, user_id, "hangup", "disconnected", call.id)
        elif user_id == call.caller:
            await self._finish(call, CallStatus.CANCELLED, reason="disconnected")
            await self._notify(peer, user_id, "cancel", "disconnected", call.id)
            await self._push_ring_stopped(call, "cancelled")
        else:
            await self._finish(call, CallStatus.MISSED, reason="disconnected")
            await self._notify(peer, user_id, "reject", "unavailable", call.id)

    async def _ring_timeout(self, call: LiveCall) -> None:
        try:
            await asyncio.sleep(settings.CALL_RING_TIMEOUT_SECONDS)
        except asyncio.CancelledError:
            return
        if self._by_user.get(call.caller) is not call or call.state != RINGING:
            return
        call.timeout_task = None  # do not cancel ourselves in _finish
        await self._finish(call, CallStatus.MISSED, reason="no-answer")
        await self._notify(call.caller, call.callee, "reject", "no-answer", call.id)
        await self._notify(call.callee, call.caller, "cancel", "no-answer", call.id)
        await self._push_ring_stopped(call, "missed")

    # --- helpers -------------------------------------------------------------

    def _start_ringing(self, call: LiveCall) -> None:
        self._by_user[call.caller] = call
        self._by_user[call.callee] = call
        call.timeout_task = asyncio.create_task(self._ring_timeout(call))

    # --- push (only for real users, i.e. UUID ids) ---------------------------

    async def _can_push(self, user_id: str) -> bool:
        uid = _as_uuid(user_id)
        if uid is None or not get_push_sender().enabled:
            return False
        try:
            return await has_push_tokens(uid)
        except Exception:
            logger.exception("could not look up push tokens")
            return False

    async def _blocked(self, a: str, b: str) -> bool:
        ua, ub = _as_uuid(a), _as_uuid(b)
        if ua is None or ub is None:
            return False
        try:
            async with AsyncSessionLocal() as db:
                return await blocked_either_way(db, ua, ub)
        except Exception:
            logger.exception("could not check blocks")
            return False

    async def _username(self, user_id: str) -> str:
        """Username for the call screens; the id itself for dev-route test ids."""
        uid = _as_uuid(user_id)
        if uid is None:
            return user_id
        try:
            async with AsyncSessionLocal() as db:
                user = await UserRepository(db).get_by_id(uid)
            if user is None:
                return user_id
            return user.display_name or user.username
        except Exception:
            logger.exception("could not look up caller name")
            return user_id

    async def _push_incoming_call(self, call: LiveCall) -> int:
        caller_name = call.caller_name or call.caller

        return await self._push(
            call.callee,
            {
                "type": "incoming_call",
                "call_id": str(call.id),
                "caller_id": call.caller,
                "caller_name": caller_name,
                "is_video": "true" if call.is_video else "false",
            },
            ttl_seconds=settings.CALL_RING_TIMEOUT_SECONDS,
        )

    async def _push_ring_stopped(self, call: LiveCall, outcome: str) -> None:
        """Stop the push-started ringing on a phone whose app never connected."""
        if not call.pushed or self._is_online(call.callee):
            return
        await self._push(
            call.callee,
            {
                "type": "call_ended",
                "call_id": str(call.id),
                "caller_id": call.caller,
                "outcome": outcome,  # "cancelled" or "missed"
            },
            ttl_seconds=24 * 60 * 60,
        )

    async def _push(self, user_id: str, data: dict[str, str], ttl_seconds: int) -> int:
        """Returns how many phones accepted the push."""
        try:
            return await get_push_sender().send_to_user(
                UUID(user_id), data, ttl_seconds=ttl_seconds, collapse_key=data.get("call_id")
            )
        except Exception:
            logger.exception(f"push {data.get('type')} to {user_id!r} failed")
            return 0

    def _cancel_timeout(self, call: LiveCall) -> None:
        if call.timeout_task is not None:
            call.timeout_task.cancel()
            call.timeout_task = None

    async def _finish(self, call: LiveCall, status: str, reason: str | None = None) -> None:
        self._cancel_timeout(call)
        for user in (call.caller, call.callee):
            if self._by_user.get(user) is call:
                del self._by_user[user]
        await self._record(call, status=status, end_reason=reason, ended_at=utcnow())

    async def _notify(
        self, to: str, about: str, type_: str, reason: str, call_id: UUID | None = None
    ) -> None:
        payload: dict = {"reason": reason}
        if call_id is not None:
            payload["call_id"] = str(call_id)
        await self._send(to, {"from": about, "type": type_, "payload": payload})

    # --- persistence (only for real users, i.e. UUID ids) --------------------

    def _db_ids(self, call: LiveCall) -> tuple[UUID, UUID] | None:
        caller, callee = _as_uuid(call.caller), _as_uuid(call.callee)
        return (caller, callee) if caller and callee else None

    async def _record_start(self, call: LiveCall) -> None:
        ids = self._db_ids(call)
        if ids is None:
            return
        try:
            async with AsyncSessionLocal() as db:
                await CallRepository(db).create(
                    Call(
                        id=call.id,
                        caller_id=ids[0],
                        callee_id=ids[1],
                        status=CallStatus.RINGING,
                        is_video=call.is_video,
                    )
                )
            call.recorded = True
        except Exception:
            logger.exception(f"could not record call {call.id}")

    async def _record_finished(self, call: LiveCall, status: str) -> None:
        ids = self._db_ids(call)
        if ids is None:
            return
        try:
            async with AsyncSessionLocal() as db:
                now = utcnow()
                await CallRepository(db).create(
                    Call(
                        id=call.id,
                        caller_id=ids[0],
                        callee_id=ids[1],
                        status=status,
                        is_video=call.is_video,
                        started_at=now,
                        ended_at=now,
                    )
                )
        except Exception:
            logger.exception(f"could not record call {call.id}")

    async def _record(self, call: LiveCall, **fields) -> None:
        if not call.recorded:
            return
        try:
            async with AsyncSessionLocal() as db:
                await CallRepository(db).update(call.id, **fields)
        except Exception:
            logger.exception(f"could not update call {call.id}")


async def close_calls_left_open() -> None:
    """On startup: calls still ringing/active were cut off by a restart."""
    async def close() -> int:
        async with AsyncSessionLocal() as db:
            return await CallRepository(db).close_open_calls(reason="server-restart")

    try:
        # Never block startup for long if the database is unreachable.
        closed = await asyncio.wait_for(close(), timeout=5)
        if closed:
            logger.info(f"closed {closed} call(s) left open by the last run")
    except Exception as e:
        logger.warning(f"could not close calls left open: {type(e).__name__}")
