from typing import Sequence
from uuid import UUID

from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.conversation import Conversation
from app.models.message import Message
from app.models.user import User
from app.repositories.message_repository import not_hidden_for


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

    async def list_for_user(self, user_id: UUID | str) -> Sequence[Conversation]:
        """The user's conversations, most recent activity first."""
        result = await self.db.execute(
            select(Conversation)
            .where(
                or_(
                    Conversation.participant_1_id == user_id,
                    Conversation.participant_2_id == user_id,
                )
            )
            .order_by(Conversation.updated_at.desc())
        )
        return result.scalars().all()

    async def summaries_for_user(self, user_id: UUID) -> list[dict]:
        """Chat list rows: conversation + other user + last message + unread count."""
        conversations = list(await self.list_for_user(user_id))
        if not conversations:
            return []
        ids = [c.id for c in conversations]
        others = {
            c.id: (c.participant_2_id if c.participant_1_id == user_id else c.participant_1_id)
            for c in conversations
        }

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
                    .where(Message.conversation_id.in_(ids), not_hidden_for(user_id))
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
                        Message.conversation_id.in_(ids),
                        Message.sender_id != user_id,
                        Message.read_at.is_(None),
                        Message.deleted_at.is_(None),
                        not_hidden_for(user_id),
                    )
                    .group_by(Message.conversation_id)
                )
            ).all()
        )

        return [
            {
                "conversation": c,
                "other_user": users[others[c.id]],
                "last_message": last_messages.get(c.id),
                "unread_count": unread.get(c.id, 0),
            }
            for c in conversations
            if others[c.id] in users
        ]
