from typing import Sequence
from uuid import UUID

from app.models.message import Message
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.message_repository import MessageRepository
from app.models.conversation import ConversationMember
from app.services.membership import is_member


class MessageService:
    def __init__(
        self,
        message_repository: MessageRepository,
        conversation_repository: ConversationRepository,
    ):
        self.message_repository = message_repository
        self.conversation_repository = conversation_repository

    async def get_messages(
        self,
        conversation_id: UUID,
        user_id: UUID,
        limit: int = 50,
        before: UUID | None = None,
    ) -> Sequence[Message]:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise LookupError("Conversation not found")

        db = self.conversation_repository.db
        if not await is_member(db, conversation, user_id):
            raise PermissionError("User is not a participant in this conversation")

        # Group members see what was sent from when they joined.
        since = None
        if conversation.is_group:
            row = await db.get(ConversationMember, (conversation_id, user_id))
            since = row.joined_at if row else None
        return await self.message_repository.list_messages(
            conversation_id, limit, before, viewer=user_id, since=since
        )

    async def check_can_mark_read(self, message_id: UUID, user_id: UUID) -> UUID:
        """Only the recipient may mark a message read. Returns its conversation id."""
        message = await self.message_repository.get_by_id(message_id)
        if not message:
            raise LookupError("Message not found")
        conversation = await self.conversation_repository.get_by_id(message.conversation_id)
        if conversation is None or not await is_member(
            self.conversation_repository.db, conversation, user_id
        ):
            raise LookupError("Message not found")
        if message.sender_id == user_id:
            raise PermissionError("You cannot mark your own message as read")
        return message.conversation_id
