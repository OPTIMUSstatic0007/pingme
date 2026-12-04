from datetime import datetime
from uuid import uuid4

from sqlalchemy import BigInteger, DateTime, ForeignKey, Index, String
from sqlalchemy.dialects.postgresql import UUID
from sqlalchemy.orm import Mapped, mapped_column

from app.core.time import utcnow
from app.database.base import Base


class MediaFile(Base):
    """A photo or PDF uploaded to one conversation.

    The bytes live on disk under MEDIA_DIR, named by id. They are deleted
    after MEDIA_RETENTION_HOURS (or when the message is deleted for everyone);
    this row stays so the chat can say the file is no longer on the server.
    """

    __tablename__ = "media_files"
    __table_args__ = (Index("ix_media_files_expires_at", "expires_at"),)

    id: Mapped[UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid4)
    uploader_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    conversation_id: Mapped[UUID] = mapped_column(
        ForeignKey("conversations.id", ondelete="CASCADE"), nullable=False, index=True
    )
    # "image" or "pdf"
    kind: Mapped[str] = mapped_column(String(16), nullable=False)
    content_type: Mapped[str] = mapped_column(String(32), nullable=False)
    size: Mapped[int] = mapped_column(BigInteger, nullable=False)
    # File name shown for PDFs.
    name: Mapped[str | None] = mapped_column(String(200), nullable=True)
    # Hex SHA-256 of the bytes. The sender signs it, so the other phone can
    # tell the file it downloaded is the one that was sent.
    sha256: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    # Set once the bytes are gone from disk.
    removed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    @property
    def available(self) -> bool:
        """The bytes can still be downloaded."""
        return self.removed_at is None and self.expires_at > utcnow()
