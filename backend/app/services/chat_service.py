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
    chat.deleted    to the recipient   {conversation_id, message_id, deleted_at}
    chat.error      to the sender      {client_id?, detail}

Deleting for everyone is allowed for your own messages, up to
DELETE_FOR_EVERYONE_WINDOW after sending. A recipient who was offline gets
chat.deleted when they reconnect.
"""

import logging
from datetime import datetime, timedelta
from typing import Sequence
from uuid import UUID

from sqlalchemy import and_, func, select, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.exc import IntegrityError

from app.core.keys import check_signature
from app.core.config import settings
from app.core.rate_limit import limiter
from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.conversation import Conversation, ConversationMember
from app.models.media import MediaFile
from app.models.message import Message, MessageHide
from app.models.user import User
from app.repositories.message_repository import not_hidden_for
from app.schemas.message import MAX_MESSAGE_LENGTH, MessageResponse
from app.services import media_service
from app.services.push_service import get_push_sender
from app.websocket.connection_manager import manager
from app.services.membership import conversations_of, is_member, member_ids
from app.services.privacy import blocked_either_way, has_blocked, receipts_between

logger = logging.getLogger(__name__)

MAX_ACK_IDS = 500
PENDING_BATCH = 500
DELETE_FOR_EVERYONE_WINDOW = timedelta(hours=1)


class ChatError(Exception):
    def __init__(self, detail: str, status: int = 400):
        super().__init__(detail)
        self.detail = detail
        self.status = status


def message_json(message: Message, hidden_quotes: set = frozenset()) -> dict:
    response = MessageResponse.model_validate(message).hiding_quotes(hidden_quotes)
    return response.model_dump(mode="json")


def _other(conversation: Conversation, user_id: UUID) -> UUID:
    """The other person in a direct chat."""
    if conversation.participant_1_id == user_id:
        return conversation.participant_2_id
    return conversation.participant_1_id


async def _conversation_for(db, conversation_id: UUID, user_id: UUID) -> Conversation:
    conversation = await db.get(Conversation, conversation_id)
    if conversation is None or not await is_member(db, conversation, user_id):
        # Same answer for "missing" and "not yours".
        raise ChatError("Conversation not found", status=404)
    return conversation


async def _others(db, conversation: Conversation, user_id: UUID) -> list[UUID]:
    """Everyone in the conversation except this user."""
    return [m for m in await member_ids(db, conversation) if m != user_id]


def validate_content(content: str | None, with_media: bool = False) -> str:
    if with_media and content is None:
        content = ""  # a photo or PDF needs no caption
    if not isinstance(content, str) or (not with_media and not content.strip()):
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
    reply_to_id: UUID | None = None,
    signature: str | None = None,
    media_id: UUID | None = None,
) -> Message:
    """Save the message, then deliver it (live, or by push if offline)."""
    content = validate_content(content, with_media=media_id is not None)
    try:
        signature = check_signature(signature)
    except ValueError as e:
        raise ChatError(str(e), status=422)

    async with AsyncSessionLocal() as db:
        conversation = await _conversation_for(db, conversation_id, sender)
        recipients = await _others(db, conversation, sender)
        group_title = conversation.title if conversation.is_group else None

        if not conversation.is_group:
            # Blocking applies to direct chats; in a group you can leave instead.
            recipient = recipients[0]
            if await has_blocked(db, sender, recipient):
                raise ChatError(
                    "You blocked this person. Unblock them to send messages.", status=403
                )
            if await has_blocked(db, recipient, sender):
                raise ChatError("Message not delivered", status=403)
        wants_push = set(
            (
                await db.scalars(
                    select(User.id).where(User.id.in_(recipients), User.notify_messages.is_(True))
                )
            ).all()
        )

        if client_id is not None:
            existing = await db.scalar(
                select(Message).where(Message.sender_id == sender, Message.client_id == client_id)
            )
            if existing is not None:
                return existing  # retry of a message we already have

        if reply_to_id is not None:
            quoted = await db.get(Message, reply_to_id)
            if quoted is None or quoted.conversation_id != conversation_id:
                raise ChatError("The message you replied to was not found", status=422)

        if media_id is not None:
            media = await db.get(MediaFile, media_id)
            if (
                media is None
                or media.uploader_id != sender
                or media.conversation_id != conversation_id
            ):
                raise ChatError("File not found", status=422)
            if not media.available:
                raise ChatError("This file is no longer on the server. Send it again.", status=422)
            if await db.scalar(select(Message.id).where(Message.media_id == media_id)):
                raise ChatError("This file was already sent", status=422)

        message = Message(
            conversation_id=conversation_id,
            sender_id=sender,
            content=content,
            client_id=client_id,
            reply_to_id=reply_to_id,
            signature=signature,
            media_id=media_id,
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
        # Load the quoted message now; the session is closed before it is sent.
        await db.refresh(message, ["reply_to", "media"])

    payload = message_json(message)
    event = {"from": str(sender), "type": "chat.message", "payload": {"message": payload}}
    for recipient in recipients:
        frame = event
        if message.reply_to_id is not None:
            # Quoting something this person deleted for themselves: no text.
            async with AsyncSessionLocal() as db:
                hidden = await hidden_from(db, recipient, [message.reply_to_id])
            if hidden:
                frame = {**event, "payload": {"message": message_json(message, hidden)}}
        if not await manager.send_json(str(recipient), frame) and recipient in wants_push:
            await _push_new_message(recipient, sender, sender_name, message, group_title)
    return message


async def _push_new_message(
    recipient: UUID,
    sender: UUID,
    sender_name: str,
    message: Message,
    group_title: str | None = None,
):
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
            notification={
                "title": "PingMe",
                "body": (
                    f"New message in {group_title}"
                    if group_title
                    else f"New message from {sender_name}"
                ),
            },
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
        await _advance_group_watermarks(db, user, list(message_ids)[:MAX_ACK_IDS], read=False)
        rows = (
            await db.execute(
                update(Message)
                .where(
                    Message.id.in_(list(message_ids)[:MAX_ACK_IDS]),
                    Message.sender_id != user,
                    Message.delivered_at.is_(None),
                    Message.conversation_id.in_(select(Conversation.id).where(conversations_of(user))),
                )
                # In a group: delivered to at least one member (two grey ticks).
                .values(delivered_at=utcnow())
                .returning(Message.id, Message.sender_id, Message.conversation_id)
            )
        ).all()
        await db.commit()

    by_sender: dict[tuple[UUID, UUID], list[str]] = {}
    # RETURNING has no order; keep the order the phone sent.
    position = {str(m): i for i, m in enumerate(message_ids)}
    rows = sorted(rows, key=lambda r: position.get(str(r[0]), 0))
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
        if conversation.is_group:
            return await _mark_group_read(db, user, conversation, up_to)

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
        others = await _others(db, conversation, user)
        if not conversation.is_group and await blocked_either_way(db, user, others[0]):
            return
    for other in others:
        await manager.send_json(
            str(other),
            {
                "from": str(user),
                "type": "chat.typing",
                "payload": {"conversation_id": str(conversation_id), "typing": bool(typing)},
            },
        )


async def delete_message(user: UUID, message_id: UUID, for_everyone: bool) -> None:
    """Delete for me (hide it on my side) or for everyone (sender only, in time)."""
    async with AsyncSessionLocal() as db:
        message = await db.get(Message, message_id)
        if message is None:
            raise ChatError("Message not found", status=404)
        conversation = await _conversation_for(db, message.conversation_id, user)

        if not for_everyone:
            await db.execute(
                insert(MessageHide)
                .values(user_id=user, message_id=message_id, created_at=utcnow())
                .on_conflict_do_nothing()
            )
            await db.commit()
            return

        if message.sender_id != user:
            raise ChatError("You can only delete your own messages for everyone", status=403)
        if message.deleted_at is not None:
            return  # already deleted
        if utcnow() - message.created_at > DELETE_FOR_EVERYONE_WINDOW:
            raise ChatError(
                "Too late to delete for everyone. You can still delete it for yourself.",
                status=403,
            )
        message.content = ""
        message.signature = None
        message.reply_to_id = None
        message.deleted_at = utcnow()
        if message.media is not None:
            media_service.remove_file(message.media)
            message.media = None
        await db.commit()
        recipients = await _others(db, conversation, user)
        event = {
            "from": str(user),
            "type": "chat.deleted",
            "payload": {
                "conversation_id": str(message.conversation_id),
                "message_id": str(message.id),
                "deleted_at": message.deleted_at.isoformat(),
            },
        }
        told = [await manager.send_json(str(r), event) for r in recipients]
        # Groups: members who were offline see it when they next open the chat
        # (the history has deleted_at), so this isn't retried per member.
        if all(told) or conversation.is_group:
            message.deletion_notified = True
            await db.commit()


async def hidden_from(db, viewer: UUID, message_ids) -> set[UUID]:
    """Which of these messages the viewer deleted for themselves."""
    ids = set(message_ids)
    if not ids:
        return set()
    visible = await db.scalars(
        select(Message.id).where(Message.id.in_(ids), not_hidden_for(viewer))
    )
    return ids - set(visible.all())


async def _deliver_pending_deletions(user: UUID) -> None:
    """Tell a reconnecting phone about messages deleted while it was offline."""
    async with AsyncSessionLocal() as db:
        messages = (
            await db.scalars(
                select(Message)
                .join(Conversation, Conversation.id == Message.conversation_id)
                .where(
                    conversations_of(user),
                    Message.sender_id != user,
                    Message.deleted_at.is_not(None),
                    Message.deletion_notified.is_(False),
                )
                .limit(PENDING_BATCH)
            )
        ).all()
        # Messages this person already deleted for themselves (one by one or
        # by deleting the chat): nothing to tell, just mark them done.
        hidden = await hidden_from(db, user, [m.id for m in messages])
        told = [m.id for m in messages if m.id in hidden]
        for message in messages:
            if message.id in hidden:
                continue
            sent = await manager.send_json(
                str(user),
                {
                    "from": str(message.sender_id),
                    "type": "chat.deleted",
                    "payload": {
                        "conversation_id": str(message.conversation_id),
                        "message_id": str(message.id),
                        "deleted_at": message.deleted_at.isoformat(),
                    },
                },
            )
            if sent:
                told.append(message.id)
        if told:
            await db.execute(
                update(Message).where(Message.id.in_(told)).values(deletion_notified=True)
            )
            await db.commit()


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
                        not_hidden_for(user),
                    )
                )
                .order_by(Message.created_at)
                .limit(PENDING_BATCH)
            )
        ).all()
        messages = list(messages) + await _pending_group_messages(db, user)
        hidden = await hidden_from(db, user, [m.reply_to_id for m in messages if m.reply_to_id])

    for message in messages:
        await manager.send_json(
            str(user),
            {
                "from": str(message.sender_id),
                "type": "chat.message",
                "payload": {"message": message_json(message, hidden)},
            },
        )
    await _deliver_pending_deletions(user)
    return len(messages)


async def _pending_group_messages(db, user: UUID) -> list[Message]:
    """Group messages sent since this member's phone last confirmed delivery."""
    rows = (
        await db.scalars(select(ConversationMember).where(ConversationMember.user_id == user))
    ).all()
    pending: list[Message] = []
    for row in rows:
        since = max(filter(None, [row.joined_at, row.delivered_up_to]))
        pending += (
            await db.scalars(
                select(Message)
                .where(
                    Message.conversation_id == row.conversation_id,
                    Message.sender_id != user,
                    Message.created_at > since,
                )
                .order_by(Message.created_at)
                .limit(PENDING_BATCH)
            )
        ).all()
    return pending


async def _advance_group_watermarks(db, user: UUID, message_ids: list[UUID], read: bool) -> None:
    """Move this member's delivered (and read) marks forward in their groups."""
    latest = (
        await db.execute(
            select(Message.conversation_id, func.max(Message.created_at))
            .join(
                ConversationMember,
                (ConversationMember.conversation_id == Message.conversation_id)
                & (ConversationMember.user_id == user),
            )
            .where(Message.id.in_(message_ids), Message.sender_id != user)
            .group_by(Message.conversation_id)
        )
    ).all()
    for conversation_id, created_at in latest:
        row = await db.get(ConversationMember, (conversation_id, user))
        if row.delivered_up_to is None or row.delivered_up_to < created_at:
            row.delivered_up_to = created_at
        if read and (row.read_up_to is None or row.read_up_to < created_at):
            row.read_up_to = created_at
    await db.commit()


async def _mark_group_read(db, user: UUID, conversation: Conversation, up_to: Message):
    """Group read ticks: a message is read once every member who was there
    when it was sent (other than its sender) has read up to it."""
    row = await db.get(ConversationMember, (conversation.id, user))
    if row.read_up_to is not None and row.read_up_to >= up_to.created_at:
        return None  # nothing new
    row.read_up_to = up_to.created_at
    if row.delivered_up_to is None or row.delivered_up_to < up_to.created_at:
        row.delivered_up_to = up_to.created_at
    await db.flush()

    everyone = (
        await db.scalars(
            select(ConversationMember).where(ConversationMember.conversation_id == conversation.id)
        )
    ).all()
    candidates = (
        await db.scalars(
            select(Message)
            .where(
                Message.conversation_id == conversation.id,
                Message.read_at.is_(None),
                Message.created_at <= up_to.created_at,
            )
            .order_by(Message.created_at)
        )
    ).all()
    now = utcnow()
    newest_read_by_sender: dict[UUID, Message] = {}
    for message in candidates:
        readers = [
            m
            for m in everyone
            if m.user_id != message.sender_id and m.joined_at <= message.created_at
        ]
        if all(m.read_up_to is not None and m.read_up_to >= message.created_at for m in readers):
            message.read_at = now
            message.is_read = True
            message.delivered_at = message.delivered_at or now
            newest_read_by_sender[message.sender_id] = message
    await db.commit()

    for sender, message in newest_read_by_sender.items():
        await manager.send_json(
            str(sender),
            {
                "from": "server",
                "type": "chat.read",
                "payload": {
                    "conversation_id": str(conversation.id),
                    "up_to_message_id": str(message.id),
                    "read_at": now.isoformat(),
                },
            },
        )
    return now


def over_send_limit(user: UUID) -> bool:
    """Same 60/min budget as POST /messages."""
    return settings.RATE_LIMIT_ENABLED and limiter.hit(
        f"message_send:user:{user}", 60, 60
    ) is not None
