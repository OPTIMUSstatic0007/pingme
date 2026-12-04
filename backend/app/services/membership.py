"""Who is in a conversation, for direct chats (two columns) and groups
(conversation_members rows) alike. Every access check goes through here."""

from uuid import UUID

from sqlalchemy import or_, select

from app.models.conversation import Conversation, ConversationMember


def conversations_of(user: UUID):
    """SQL condition on Conversation: the user is in it."""
    return or_(
        Conversation.participant_1_id == user,
        Conversation.participant_2_id == user,
        Conversation.id.in_(
            select(ConversationMember.conversation_id).where(ConversationMember.user_id == user)
        ),
    )


async def member_row(db, conversation_id: UUID, user: UUID) -> ConversationMember | None:
    return await db.get(ConversationMember, (conversation_id, user))


async def is_member(db, conversation: Conversation, user: UUID) -> bool:
    if not conversation.is_group:
        return user in (conversation.participant_1_id, conversation.participant_2_id)
    return await member_row(db, conversation.id, user) is not None


async def member_ids(db, conversation: Conversation) -> list[UUID]:
    if not conversation.is_group:
        return [conversation.participant_1_id, conversation.participant_2_id]
    return list(
        (
            await db.scalars(
                select(ConversationMember.user_id).where(
                    ConversationMember.conversation_id == conversation.id
                )
            )
        ).all()
    )


async def members(db, conversation_id: UUID) -> list[ConversationMember]:
    return list(
        (
            await db.scalars(
                select(ConversationMember)
                .where(ConversationMember.conversation_id == conversation_id)
                .order_by(ConversationMember.joined_at, ConversationMember.user_id)
            )
        ).all()
    )


def other_person(conversation: Conversation, user: UUID) -> UUID | None:
    """The other person in a direct chat (None for groups)."""
    if conversation.is_group:
        return None
    if conversation.participant_1_id == user:
        return conversation.participant_2_id
    return conversation.participant_1_id
