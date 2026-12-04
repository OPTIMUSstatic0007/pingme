from datetime import datetime
from typing import TYPE_CHECKING, List
from uuid import UUID, uuid4

from sqlalchemy import Boolean, DateTime, ForeignKey, LargeBinary, String, true
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.core.time import utcnow
from app.database.base import Base

if TYPE_CHECKING:
    from app.models.conversation import Conversation
    from app.models.message import Message


class User(Base):
    __tablename__ = "users"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)

    email: Mapped[str] = mapped_column(
        String(255),
        unique=True,
        nullable=False,
        index=True,
    )

    username: Mapped[str] = mapped_column(
        String(50),
        unique=True,
        nullable=False,
        index=True,
    )

    # Empty for accounts that only sign in with Google.
    password_hash: Mapped[str | None] = mapped_column(
        String(255),
        nullable=True,
    )

    # Google account ID ("sub" claim), set when the user signs in with Google.
    google_sub: Mapped[str | None] = mapped_column(
        String(255),
        unique=True,
        nullable=True,
    )

    display_name: Mapped[str | None] = mapped_column(
        String(100),
        nullable=True,
    )

    # Short status line shown on your profile ("Available", "At work").
    about: Mapped[str | None] = mapped_column(String(140), nullable=True)

    # When the profile photo last changed; None = no photo. Also used to
    # bust caches: the photo URL carries it.
    avatar_updated_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )

    # Public half of the user's identity key (Ed25519, base64). The phone
    # makes the key pair and keeps the private half; others use this to
    # check message signatures and to compare security codes.
    identity_key: Mapped[str | None] = mapped_column(String(64), nullable=True)
    identity_key_updated_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )

    # --- settings ---
    # Off: others don't see when you read their messages, and you don't
    # see theirs (both ways, like WhatsApp).
    read_receipts: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())
    # "everyone" or "nobody".
    photo_visibility: Mapped[str] = mapped_column(
        String(16), default="everyone", server_default="everyone"
    )
    # Push notifications for new messages (calls always ring).
    notify_messages: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())

    # Off: others don't see when you're online or last seen, and you don't
    # see theirs.
    show_last_seen: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())
    # When the user's live connection last closed (or opened).
    last_seen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    is_active: Mapped[bool] = mapped_column(
        Boolean,
        default=True,
    )

    is_verified: Mapped[bool] = mapped_column(
        Boolean,
        default=False,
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

    # Read-only views; Conversation and Message own the foreign keys.
    conversations_as_user1: Mapped[List["Conversation"]] = relationship(
        "Conversation",
        foreign_keys="Conversation.participant_1_id",
        viewonly=True,
    )

    conversations_as_user2: Mapped[List["Conversation"]] = relationship(
        "Conversation",
        foreign_keys="Conversation.participant_2_id",
        viewonly=True,
    )

    messages: Mapped[List["Message"]] = relationship(
        "Message",
        viewonly=True,
    )


class UserAvatar(Base):
    """Profile photo bytes, kept in the database so backups include them."""

    __tablename__ = "user_avatars"

    user_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"),
        primary_key=True,
    )
    data: Mapped[bytes] = mapped_column(LargeBinary, nullable=False)
    content_type: Mapped[str] = mapped_column(String(32), nullable=False)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utcnow,
        onupdate=utcnow,
    )
