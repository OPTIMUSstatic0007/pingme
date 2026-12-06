from typing import Sequence
from uuid import UUID

from sqlalchemy import and_, exists, select, tuple_
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.conversation import ConversationClear
from app.models.message import Message, MessageHide


def not_hidden_for(user_id: UUID):
    """Filter: messages the user has not deleted for themselves, one at a time
    or by deleting the whole chat (everything up to cleared_at)."""
    return and_(
        ~exists().where(MessageHide.user_id == user_id, MessageHide.message_id == Message.id),
        ~exists().where(
            ConversationClear.user_id == user_id,
            ConversationClear.conversation_id == Message.conversation_id,
            Message.created_at <= ConversationClear.cleared_at,
        ),
    )



class MessageRepository:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def create(self, message: Message) -> Message:
        self.db.add(message)
        await self.db.commit()
        await self.db.refresh(message)
        return message

    async def list_messages(
        self,
        conversation_id: UUID | str,
        limit: int = 50,
        before: UUID | None = None,
        viewer: UUID | None = None,
        since=None,
    ) -> Sequence[Message]:
        """The newest `limit` messages (older than `before` if given), oldest first.
        With `viewer`, messages they deleted for themselves are left out."""
        query = select(Message).where(Message.conversation_id == conversation_id)
        if viewer is not None:
            query = query.where(not_hidden_for(viewer))
        if since is not None:
            query = query.where(Message.created_at >= since)
        if before is not None:
            cursor = await self.get_by_id(before)
            if cursor is None or cursor.conversation_id != conversation_id:
                return []
            query = query.where(
                tuple_(Message.created_at, Message.id) < tuple_(cursor.created_at, cursor.id)
            )
        result = await self.db.execute(
            query.order_by(Message.created_at.desc(), Message.id.desc()).limit(limit)
        )
        return list(reversed(result.scalars().all()))

    async def get_by_id(self, message_id: UUID | str) -> Message | None:
        result = await self.db.execute(
            select(Message).where(Message.id == message_id)
        )
        return result.scalar_one_or_none()
