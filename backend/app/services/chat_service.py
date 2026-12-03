"""
Real-time chat: send, deliver, ticks, typing.

One path for every message, whether it came from POST /messages or from a
"chat.send" frame on /ws: save first, then deliver.

Events the server sends on /ws ("from" is "server" unless noted):
    chat.sent       to the sender      {client_id, message}   saved (one tick)
    chat.message    to the recipient   {message}              "from" = sender
    chat.delivered  to the sender      {conversation_id, message_ids}   (two ticks)
    chat.read       to the sender      {conversation_id, up_to_message_id, read_at}
    chat.typing     to the recipient   {conversation_id, typing}        "from" = typist
    chat.error      to the sender      {client_id?, detail}
"""

import logging
from datetime import datetime
from typing import Sequence
from uuid import UUID

from sqlalchemy import and_, func, select, update
from sqlalchemy.exc import IntegrityError

from app.core.config import settings
from app.core.rate_limit import limiter
from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.conversation import Conversation
from app.models.message import Message
from app.models.user import User
from app.schemas.message import MAX_MESSAGE_LENGTH, MessageResponse
from app.services.push_service import get_push_sender
from app.websocket.connection_manager import manager
from app.services.privacy import blocked_either_way, has_blocked, receipts_between

logger = logging.getLogger(__name__)

MAX_ACK_IDS = 500
PENDING_BATCH = 500


class ChatError(Exception):
    def __init__(self, detail: str, status: int = 400):
        super().__init__(detail)
        self.detail = detail
        self.status = status


def message_json(message: Message) -> dict:
    return MessageResponse.model_validate(message).model_dump(mode="json")


def _other(conversation: Conversation, user_id: UUID) -> UUID:
    if conversation.participant_1_id == user_id:
        return conversation.participant_2_id
    return conversation.participant_1_id


async def _conversation_for(db, conversation_id: UUID, user_id: UUID) -> Conversation:
    conversation = await db.get(Conversation, conversation_id)
    if conversation is None or user_id not in (
        conversation.participant_1_id,
        conversation.participant_2_id,
    ):
        # Same answer for "missing" and "not yours".
        raise ChatError("Conversation not found", status=404)
    return conversation


def validate_content(content: str) -> str:
    if not isinstance(content, str) or not content.strip():
        raise ChatError("Message cannot be empty", status=422)
    if len(content) > MAX_MESSAGE_LENGTH:
        raise ChatError(f"Message is longer than {MAX_MESSAGE_LENGTH} characters", status=422)
    return content


async def send_message(
    sender: UUID,
    sender_name: str,
    conversation_id: UUID,
    content: str,
    client_id: str | None = None,
) -> Message:
    """Save the message, then deliver it (live, or by push if offline)."""
    content = validate_content(content)

    async with AsyncSessionLocal() as db:
        conversation = await _conversation_for(db, conversation_id, sender)
        recipient = _other(conversation, sender)

        if await has_blocked(db, sender, recipient):
            raise ChatError("You blocked this person. Unblock them to send messages.", status=403)
        if await has_blocked(db, recipient, sender):
            raise ChatError("Message not delivered", status=403)
        recipient_user = await db.get(User, recipient)
        wants_push = recipient_user is not None and recipient_user.notify_messages

        if client_id is not None:
            existing = await db.scalar(
                select(Message).where(Message.sender_id == sender, Message.client_id == client_id)
            )
            if existing is not None:
                return existing  # retry of a message we already have

        message = Message(
            conversation_id=conversation_id,
            sender_id=sender,
            content=content,
            client_id=client_id,
        )
        db.add(message)
        conversation.updated_at = utcnow()  # chat list sorts by latest activity
        try:
            await db.commit()
        except IntegrityError:
            # Same client_id sent twice at the same moment.
            await db.rollback()
            existing = await db.scalar(
                select(Message).where(Message.sender_id == sender, Message.client_id == client_id)
            )
            if existing is None:
                raise
            return existing
        await db.refresh(message)

    payload = message_json(message)
    event = {"from": str(sender), "type": "chat.message", "payload": {"message": payload}}
    if not await manager.send_json(str(recipient), event) and wants_push:
        await _push_new_message(recipient, sender, sender_name, message)
    return message


async def _push_new_message(recipient: UUID, sender: UUID, sender_name: str, message: Message):
    try:
        await get_push_sender().send_to_user(
            recipient,
            {
                "type": "new_message",
                "conversation_id": str(message.conversation_id),
                "message_id": str(message.id),
                "sender_id": str(sender),
            },
            # The message text is never sent through Google.
            notification={"title": "PingMe", "body": f"New message from {sender_name}"},
            ttl_seconds=7 * 24 * 60 * 60,
            collapse_key=str(message.conversation_id),
        )
    except Exception:
        logger.exception("new_message push failed")


async def mark_delivered(user: UUID, message_ids: Sequence[UUID]) -> None:
    """The recipient's phone has these messages: set delivered and tell the senders."""
    if not message_ids:
        return
    async with AsyncSessionLocal() as db:
        rows = (
            await db.execute(
                update(Message)
                .where(
                    Message.id.in_(list(message_ids)[:MAX_ACK_IDS]),
                    Message.sender_id != user,
                    Message.delivered_at.is_(None),
                    Message.conversation_id.in_(
                        select(Conversation.id).where(
                            (Conversation.participant_1_id == user)
                            | (Conversation.participant_2_id == user)
                        )
                    ),
                )
                .values(delivered_at=utcnow())
                .returning(Message.id, Message.sender_id, Message.conversation_id)
            )
        ).all()
        await db.commit()

    by_sender: dict[tuple[UUID, UUID], list[str]] = {}
    for message_id, sender_id, conversation_id in rows:
        by_sender.setdefault((sender_id, conversation_id), []).append(str(message_id))
    for (sender_id, conversation_id), ids in by_sender.items():
        await manager.send_json(
            str(sender_id),
            {
                "from": "server",
                "type": "chat.delivered",
                "payload": {"conversation_id": str(conversation_id), "message_ids": ids},
            },
        )


async def mark_read(user: UUID, conversation_id: UUID, up_to_message_id: UUID) -> datetime | None:
    """Mark everything the other person sent up to that message as read."""
    async with AsyncSessionLocal() as db:
        conversation = await _conversation_for(db, conversation_id, user)
        up_to = await db.get(Message, up_to_message_id)
        if up_to is None or up_to.conversation_id != conversation_id:
            raise ChatError("Message not found", status=404)

        now = utcnow()
        updated = (
            await db.execute(
                update(Message)
                .where(
                    Message.conversation_id == conversation_id,
                    Message.sender_id != user,
                    Message.read_at.is_(None),
                    Message.created_at <= up_to.created_at,
                )
                .values(
                    read_at=now,
                    is_read=True,
                    delivered_at=func.coalesce(Message.delivered_at, now),
                )
                .returning(Message.id)
            )
        ).all()
        await db.commit()
        other = _other(conversation, user)
        # Receipts off on either side: the sender is not told.
        tell_sender = await receipts_between(db, user, other)

    if updated:
        if tell_sender:
            await manager.send_json(
                str(other),
                {
                    "from": "server",
                    "type": "chat.read",
                    "payload": {
                        "conversation_id": str(conversation_id),
                        "up_to_message_id": str(up_to_message_id),
                        "read_at": now.isoformat(),
                    },
                },
            )
        return now
    return None


async def relay_typing(user: UUID, conversation_id: UUID, typing: bool) -> None:
    async with AsyncSessionLocal() as db:
        conversation = await _conversation_for(db, conversation_id, user)
        if await blocked_either_way(db, user, _other(conversation, user)):
            return
    await manager.send_json(
        str(_other(conversation, user)),
        {
            "from": str(user),
            "type": "chat.typing",
            "payload": {"conversation_id": str(conversation_id), "typing": bool(typing)},
        },
    )


async def deliver_pending(user: UUID) -> int:
    """On connect: send messages that arrived while the user was offline."""
    async with AsyncSessionLocal() as db:
        messages = (
            await db.scalars(
                select(Message)
                .join(Conversation, Conversation.id == Message.conversation_id)
                .where(
                    and_(
                        (Conversation.participant_1_id == user)
                        | (Conversation.participant_2_id == user),
                        Message.sender_id != user,
                        Message.delivered_at.is_(None),
                    )
                )
                .order_by(Message.created_at)
                .limit(PENDING_BATCH)
            )
        ).all()

    for message in messages:
        await manager.send_json(
            str(user),
            {
                "from": str(message.sender_id),
                "type": "chat.message",
                "payload": {"message": message_json(message)},
            },
        )
    return len(messages)


def over_send_limit(user: UUID) -> bool:
    """Same 60/min budget as POST /messages."""
    return settings.RATE_LIMIT_ENABLED and limiter.hit(
        f"message_send:user:{user}", 60, 60
    ) is not None
