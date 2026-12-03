from typing import Sequence
from uuid import UUID

from app.models.conversation import Conversation
from app.repositories.conversation_repository import ConversationRepository


class ConversationService:
    def __init__(
        self,
        conversation_repository: ConversationRepository,
    ):
        self.conversation_repository = conversation_repository

    async def create_conversation(
        self, user1_id: UUID | str, user2_id: UUID | str
    ) -> Conversation:
        if str(user1_id) == str(user2_id):
            raise ValueError("Cannot create a conversation with yourself")

        existing = await self.conversation_repository.find_between_users(
            user1_id, user2_id
        )
        if existing:
            return existing

        conversation = Conversation(
            participant_1_id=user1_id,
            participant_2_id=user2_id,
        )
        return await self.conversation_repository.create(conversation)

    async def get_conversation(
        self, conversation_id: UUID | str, user_id: UUID | str
    ) -> Conversation:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise ValueError("Conversation not found")
        
        if (
            str(conversation.participant_1_id) != str(user_id)
            and str(conversation.participant_2_id) != str(user_id)
        ):
            raise ValueError("Not a participant in this conversation")
            
        return conversation

    async def list_conversations(self, user_id: UUID | str) -> Sequence[Conversation]:
        return await self.conversation_repository.list_for_user(user_id)
