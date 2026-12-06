from typing import Sequence
from uuid import UUID

from sqlalchemy.exc import IntegrityError

from app.models.conversation import Conversation
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.user_repository import UserRepository
from app.services.membership import is_member
from app.services.privacy import has_blocked


def ordered_pair(user_a: UUID, user_b: UUID) -> tuple[UUID, UUID]:
    """Participants are stored smaller UUID first (matches the DB check constraint)."""
    return (user_a, user_b) if user_a < user_b else (user_b, user_a)


def is_participant(conversation: Conversation, user_id: UUID) -> bool:
    """Direct chats only; use membership.is_member for any conversation."""
    return user_id in (conversation.participant_1_id, conversation.participant_2_id)


class ConversationService:
    def __init__(
        self,
        conversation_repository: ConversationRepository,
        user_repository: UserRepository | None = None,
    ):
        self.conversation_repository = conversation_repository
        self.user_repository = user_repository

    async def create_conversation(self, user1_id: UUID, user2_id: UUID) -> Conversation:
        if user1_id == user2_id:
            raise ValueError("Cannot create a conversation with yourself")

        if self.user_repository is not None:
            other = await self.user_repository.get_by_id(user2_id)
            if other is None or not other.is_active:
                raise LookupError("User not found")
            # Blocked by them: as if they did not exist.
            if await has_blocked(self.user_repository.db, user2_id, user1_id):
                raise LookupError("User not found")

        first, second = ordered_pair(user1_id, user2_id)

        existing = await self.conversation_repository.find_between_users(first, second)
        if existing:
            await self.conversation_repository.reopen_if_cleared(existing, user1_id)
            return existing

        try:
            return await self.conversation_repository.create(
                Conversation(participant_1_id=first, participant_2_id=second)
            )
        except IntegrityError:
            # Another request created it at the same moment; use that one.
            await self.conversation_repository.rollback()
            existing = await self.conversation_repository.find_between_users(first, second)
            if existing is None:
                raise
            return existing

    async def get_conversation(self, conversation_id: UUID, user_id: UUID) -> Conversation:
        conversation = await self.conversation_repository.get_by_id(conversation_id)
        if not conversation:
            raise LookupError("Conversation not found")

        if not await is_member(self.conversation_repository.db, conversation, user_id):
            raise PermissionError("Not a participant in this conversation")

        return conversation

    async def list_conversations(self, user_id: UUID) -> Sequence[Conversation]:
        return await self.conversation_repository.list_for_user(user_id)
