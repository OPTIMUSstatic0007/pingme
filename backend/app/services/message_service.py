from typing import Sequence
from uuid import UUID

from app.models.message import Message
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.message_repository import MessageRepository


class MessageService:
    def __init__(
        self,
        message_repository: MessageRepository,
        conversation_repository: ConversationRepository,
    ):
        self.message_repository = message_repository
        self.conversation_repository = conversation_repository

    async def send_message(
        self, conversation_id: UUID | str, sender_id: UUID | str, content: str
    ) -> Message:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise ValueError("Conversation not found")

        # Verify sender belongs to the conversation
        if (
            str(conversation.participant_1_id) != str(sender_id)
            and str(conversation.participant_2_id) != str(sender_id)
        ):
            raise ValueError("Sender is not a participant in this conversation")

        message = Message(
            conversation_id=conversation_id,
            sender_id=sender_id,
            content=content,
        )
        return await self.message_repository.create(message)

    async def get_messages(
        self, conversation_id: UUID | str, user_id: UUID | str
    ) -> Sequence[Message]:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise ValueError("Conversation not found")

        # Verify user belongs to the conversation before fetching messages
        if (
            str(conversation.participant_1_id) != str(user_id)
            and str(conversation.participant_2_id) != str(user_id)
        ):
            raise ValueError("User is not a participant in this conversation")

        return await self.message_repository.list_messages(conversation_id)

    async def mark_message_read(self, message: Message) -> None:
        await self.message_repository.mark_read(message)
