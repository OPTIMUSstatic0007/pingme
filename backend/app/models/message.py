from datetime import datetime
from typing import TYPE_CHECKING
from uuid import uuid4

from sqlalchemy import Boolean, DateTime, ForeignKey, Index, String, Text, UniqueConstraint, false
from sqlalchemy.dialects.postgresql import UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.core.time import utcnow
from app.database.base import Base

if TYPE_CHECKING:
    from app.models.user import User
    from app.models.conversation import Conversation
    from app.models.media import MediaFile


class Message(Base):
    __tablename__ = "messages"
    __table_args__ = (
        # A retried send with the same client-generated ID never makes a duplicate.
        UniqueConstraint("sender_id", "client_id", name="uq_messages_sender_client_id"),
        UniqueConstraint("media_id", name="uq_messages_media_id"),
        Index("ix_messages_conversation_created", "conversation_id", "created_at"),
    )

    id: Mapped[UUID] = mapped_column(
        UUID(as_uuid=True),
        primary_key=True,
        default=uuid4,
    )

    conversation_id: Mapped[UUID] = mapped_column(
        ForeignKey("conversations.id", ondelete="CASCADE"),
        nullable=False,
    )

    sender_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
    )

    content: Mapped[str] = mapped_column(
        Text,
        nullable=False,
    )

    # ID the phone generated for this message (idempotent retries).
    client_id: Mapped[str | None] = mapped_column(String(64), nullable=True)

    # Sender's Ed25519 signature (base64) over the message, made on their
    # phone. The server only stores and relays it; the other phone checks it.
    signature: Mapped[str | None] = mapped_column(String(100), nullable=True)

    # Ticks: delivered = the recipient's phone has it, read = they opened it.
    delivered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    # The message this one answers (swipe to reply). Kept if that one is
    # deleted for everyone; the preview then says it was deleted.
    reply_to_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("messages.id", ondelete="SET NULL"),
        nullable=True,
    )

    # A photo or PDF sent with this message (the content is then an optional
    # caption). One file belongs to one message.
    media_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("media_files.id", ondelete="SET NULL"),
        nullable=True,
    )

    # Set when the sender deleted it for everyone; content is then emptied.
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    # True once the recipient's phone was told about the deletion.
    deletion_notified: Mapped[bool] = mapped_column(
        Boolean, default=False, server_default=false()
    )

    is_read: Mapped[bool] = mapped_column(
        Boolean,
        default=False,
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utcnow,
    )

    conversation: Mapped["Conversation"] = relationship(
        "Conversation",
        back_populates="messages",
    )

    sender: Mapped["User"] = relationship(
        "User",
    )

    media: Mapped["MediaFile | None"] = relationship("MediaFile", lazy="selectin")

    # Loaded with the message (one level deep) for the reply preview.
    reply_to: Mapped["Message | None"] = relationship(
        "Message",
        remote_side="Message.id",
        lazy="selectin",
        join_depth=1,  # self-referencing: without this it is never eager-loaded
    )

    @property
    def media_kind(self) -> str | None:
        return self.media.kind if self.media is not None else None


class MessageHide(Base):
    """'Delete for me': the message stays for the other person."""

    __tablename__ = "message_hides"

    user_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    message_id: Mapped[UUID] = mapped_column(
        ForeignKey("messages.id", ondelete="CASCADE"), primary_key=True, index=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
