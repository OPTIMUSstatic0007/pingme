from typing import Sequence
from uuid import UUID

from app.models.message import Message
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.message_repository import MessageRepository
from app.services.conversation_service import is_participant


class MessageService:
    def __init__(
        self,
        message_repository: MessageRepository,
        conversation_repository: ConversationRepository,
    ):
        self.message_repository = message_repository
        self.conversation_repository = conversation_repository

    async def send_message(self, conversation_id: UUID, sender_id: UUID, content: str) -> Message:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise LookupError("Conversation not found")

        if not is_participant(conversation, sender_id):
            raise PermissionError("Sender is not a participant in this conversation")

        message = Message(
            conversation_id=conversation_id,
            sender_id=sender_id,
            content=content,
        )
        return await self.message_repository.create(message)

    async def recipient_of(self, conversation_id: UUID, sender_id: UUID) -> UUID | None:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if conversation is None:
            return None
        if conversation.participant_1_id == sender_id:
            return conversation.participant_2_id
        return conversation.participant_1_id

    async def get_messages(self, conversation_id: UUID, user_id: UUID) -> Sequence[Message]:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise LookupError("Conversation not found")

        if not is_participant(conversation, user_id):
            raise PermissionError("User is not a participant in this conversation")

        return await self.message_repository.list_messages(conversation_id)

    async def mark_message_read(self, message_id: UUID, user_id: UUID) -> None:
        """Only the recipient (the participant who did not send it) can mark it read."""
        message = await self.message_repository.get_by_id(message_id)
        if not message:
            raise LookupError("Message not found")

        conversation = await self.conversation_repository.get_by_id(message.conversation_id)
        if conversation is None or not is_participant(conversation, user_id):
            # Same answer as a missing message, so outsiders learn nothing.
            raise LookupError("Message not found")

        if message.sender_id == user_id:
            raise PermissionError("You cannot mark your own message as read")

        if not message.is_read:
            await self.message_repository.mark_read(message)
