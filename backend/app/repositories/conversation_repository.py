from typing import Sequence
from uuid import UUID

from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.conversation import Conversation, ConversationClear, ConversationMember
from app.models.message import Message
from app.core.time import utcnow
from app.models.user import User
from app.repositories.message_repository import not_hidden_for
from app.services.membership import conversations_of


def _since_joined(user_id):
    """Group messages from before the user joined don't count for them."""
    joined = (
        select(ConversationMember.joined_at)
        .where(
            ConversationMember.conversation_id == Message.conversation_id,
            ConversationMember.user_id == user_id,
        )
        .scalar_subquery()
    )
    return or_(joined.is_(None), Message.created_at >= joined)


class ConversationRepository:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def create(self, conversation: Conversation) -> Conversation:
        self.db.add(conversation)
        await self.db.commit()
        await self.db.refresh(conversation)
        return conversation

    async def rollback(self) -> None:
        await self.db.rollback()

    async def get_by_id(self, conversation_id: UUID | str) -> Conversation | None:
        result = await self.db.execute(
            select(Conversation).where(Conversation.id == conversation_id)
        )
        return result.scalar_one_or_none()

    async def reopen_if_cleared(self, conversation: Conversation, user_id: UUID) -> None:
        """Someone who deleted this chat starts it again: show it in their list
        (still without the deleted messages)."""
        if await self.db.get(ConversationClear, (user_id, conversation.id)) is None:
            return
        conversation.updated_at = utcnow()
        await self.db.commit()

    async def find_between_users(
        self, user1_id: UUID | str, user2_id: UUID | str
    ) -> Conversation | None:
        result = await self.db.execute(
            select(Conversation).where(
                or_(
                    (Conversation.participant_1_id == user1_id)
                    & (Conversation.participant_2_id == user2_id),
                    (Conversation.participant_1_id == user2_id)
                    & (Conversation.participant_2_id == user1_id),
                )
            )
        )
        return result.scalar_one_or_none()

    async def list_for_user(
        self, user_id: UUID | str, include_groups: bool = True
    ) -> Sequence[Conversation]:
        """The user's conversations, most recent activity first."""
        query = select(Conversation).where(conversations_of(user_id))
        if not include_groups:
            query = query.where(Conversation.kind == "direct")
        result = await self.db.execute(query.order_by(Conversation.updated_at.desc()))
        return result.scalars().all()

    async def summaries_for_user(self, user_id: UUID, include_groups: bool = False) -> list[dict]:
        """Chat list rows: conversation + other user (or group info) + last
        message + unread count."""
        conversations = list(await self.list_for_user(user_id, include_groups))
        if not conversations:
            return []
        ids = [c.id for c in conversations]
        direct = [c for c in conversations if not c.is_group]
        others = {
            c.id: (c.participant_2_id if c.participant_1_id == user_id else c.participant_1_id)
            for c in direct
        }
        my_rows = {
            m.conversation_id: m
            for m in (
                await self.db.scalars(
                    select(ConversationMember).where(
                        ConversationMember.user_id == user_id,
                        ConversationMember.conversation_id.in_(ids),
                    )
                )
            ).all()
        }
        counts = dict(
            (
                await self.db.execute(
                    select(ConversationMember.conversation_id, func.count())
                    .where(ConversationMember.conversation_id.in_(list(my_rows)))
                    .group_by(ConversationMember.conversation_id)
                )
            ).all()
        ) if my_rows else {}

        # Direct chats I deleted stay out of my list until something happens
        # after that: a new message, or I start the chat again.
        cleared = dict(
            (
                await self.db.execute(
                    select(ConversationClear.conversation_id, ConversationClear.cleared_at).where(
                        ConversationClear.user_id == user_id,
                        ConversationClear.conversation_id.in_([c.id for c in direct]),
                    )
                )
            ).all()
        ) if direct else {}

        users = {
            u.id: u
            for u in (
                await self.db.scalars(select(User).where(User.id.in_(set(others.values()))))
            ).all()
        }
        last_messages = {
            m.conversation_id: m
            for m in (
                await self.db.scalars(
                    select(Message)
                    .where(
                        Message.conversation_id.in_(ids),
                        not_hidden_for(user_id),
                        _since_joined(user_id),
                    )
                    .distinct(Message.conversation_id)
                    .order_by(Message.conversation_id, Message.created_at.desc(), Message.id.desc())
                )
            ).all()
        }
        unread = dict(
            (
                await self.db.execute(
                    select(Message.conversation_id, func.count())
                    .where(
                        Message.conversation_id.in_([c.id for c in direct]),
                        Message.sender_id != user_id,
                        Message.read_at.is_(None),
                        Message.deleted_at.is_(None),
                        not_hidden_for(user_id),
                    )
                    .group_by(Message.conversation_id)
                )
            ).all()
        )
        # Groups: unread = from others, after what I read (and after I joined).
        for conversation_id, row in my_rows.items():
            since = max(filter(None, [row.joined_at, row.read_up_to]))
            unread[conversation_id] = await self.db.scalar(
                select(func.count()).where(
                    Message.conversation_id == conversation_id,
                    Message.sender_id != user_id,
                    Message.created_at > since,
                    Message.deleted_at.is_(None),
                    not_hidden_for(user_id),
                )
            )

        rows = []
        for c in conversations:
            row = {
                "conversation": c,
                "last_message": last_messages.get(c.id),
                "unread_count": unread.get(c.id, 0),
            }
            if c.is_group:
                if c.id not in my_rows:
                    continue
                row.update(member_count=counts.get(c.id, 0), my_role=my_rows[c.id].role)
            else:
                if others[c.id] not in users:
                    continue
                if c.id in cleared and c.updated_at <= cleared[c.id]:
                    continue
                row["other_user"] = users[others[c.id]]
            rows.append(row)
        return rows
