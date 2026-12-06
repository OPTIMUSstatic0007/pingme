from datetime import datetime
from typing import TYPE_CHECKING, List
from uuid import uuid4

from sqlalchemy import CheckConstraint, DateTime, ForeignKey, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.core.time import utcnow
from app.database.base import Base

if TYPE_CHECKING:
    from app.models.user import User
    from app.models.message import Message


class Conversation(Base):
    __tablename__ = "conversations"
    __table_args__ = (
        # Participants are stored in a fixed order (smaller UUID first), so one
        # pair of users can only ever have one conversation.
        UniqueConstraint(
            "participant_1_id", "participant_2_id", name="uq_conversations_participants"
        ),
        CheckConstraint(
            "participant_1_id < participant_2_id", name="ck_conversations_participant_order"
        ),
        # A direct chat has its two people in the columns above; a group has
        # none there and lists its members in conversation_members.
        CheckConstraint(
            "(kind = 'direct' AND participant_1_id IS NOT NULL AND participant_2_id IS NOT NULL)"
            " OR (kind = 'group' AND participant_1_id IS NULL AND participant_2_id IS NULL"
            " AND title IS NOT NULL)",
            name="ck_conversations_kind",
        ),
    )

    id: Mapped[UUID] = mapped_column(
        UUID(as_uuid=True),
        primary_key=True,
        default=uuid4,
    )

    # "direct" (two people) or "group" (up to MAX_GROUP_MEMBERS).
    kind: Mapped[str] = mapped_column(String(10), default="direct", server_default="direct")

    # Direct chats only.
    participant_1_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=True,
    )

    participant_2_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=True,
    )

    # Groups only.
    title: Mapped[str | None] = mapped_column(String(60), nullable=True)
    created_by_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="SET NULL"),
        nullable=True,
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utcnow,
    )

    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utcnow,
        onupdate=utcnow,
    )

    participant_1: Mapped["User"] = relationship(
        "User",
        foreign_keys=[participant_1_id],
    )

    participant_2: Mapped["User"] = relationship(
        "User",
        foreign_keys=[participant_2_id],
    )

    messages: Mapped[List["Message"]] = relationship(
        "Message",
        back_populates="conversation",
        cascade="all, delete-orphan",
        # The database removes them (ON DELETE CASCADE); don't load them first.
        passive_deletes=True,
    )

    @property
    def is_group(self) -> bool:
        return self.kind == "group"


MAX_GROUP_MEMBERS = 10


class ConversationMember(Base):
    """Someone in a group chat. Direct chats don't use this table."""

    __tablename__ = "conversation_members"

    conversation_id: Mapped[UUID] = mapped_column(
        ForeignKey("conversations.id", ondelete="CASCADE"), primary_key=True
    )
    user_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), primary_key=True, index=True
    )
    # "admin" or "member". Admins add, remove and promote people and rename.
    role: Mapped[str] = mapped_column(String(10), default="member")
    joined_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    # Watermarks (message created_at): what this member's phone has received
    # and read. A group message is "read" once every other member read it.
    delivered_up_to: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    read_up_to: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

    user: Mapped["User"] = relationship("User", lazy="selectin")


class ConversationClear(Base):
    """'Delete chat' for one person: their messages up to cleared_at are gone
    for them. The other person keeps everything."""

    __tablename__ = "conversation_clears"

    user_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    conversation_id: Mapped[UUID] = mapped_column(
        ForeignKey("conversations.id", ondelete="CASCADE"), primary_key=True
    )
    cleared_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
