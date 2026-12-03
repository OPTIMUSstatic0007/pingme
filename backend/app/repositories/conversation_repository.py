from typing import Sequence
from uuid import UUID

from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.conversation import Conversation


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
        result = await self.db.execute(
            select(Conversation).where(
                or_(
                    Conversation.participant_1_id == user_id,
                    Conversation.participant_2_id == user_id,
                )
            )
        )
        return result.scalars().all()
