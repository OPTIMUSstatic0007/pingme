from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from app.core.keys import check_signature

MAX_MESSAGE_LENGTH = 4000


class MessageCreate(BaseModel):
    conversation_id: UUID
    # With a photo or PDF this is an optional caption.
    content: str = Field(default="", max_length=MAX_MESSAGE_LENGTH)
    # A file uploaded with POST /media to this conversation.
    media_id: UUID | None = None
    # Optional ID made by the phone; sending again with the same ID returns
    # the first message instead of creating a duplicate.
    client_id: str | None = Field(default=None, min_length=1, max_length=64)
    # Answer to this message (same conversation).
    reply_to_id: UUID | None = None
    # Sender's Ed25519 signature over the message (base64, 64 bytes).
    signature: str | None = None

    @field_validator("signature")
    @classmethod
    def signature_shape(cls, value: str | None) -> str | None:
        return check_signature(value)

    @model_validator(mode="after")
    def content_not_blank(self) -> "MessageCreate":
        if self.media_id is None and not self.content.strip():
            raise ValueError("Message cannot be empty")
        return self


class MediaInfo(BaseModel):
    """A photo or PDF attached to a message."""

    id: UUID
    kind: str  # "image" or "pdf"
    content_type: str
    size: int
    name: str | None = None
    sha256: str
    expires_at: datetime
    # False once the server deleted the file (after 48 hours, or deleted for
    # everyone). Phones keep the copy they already downloaded.
    available: bool

    model_config = ConfigDict(from_attributes=True)


REPLY_PREVIEW_LENGTH = 200


class ReplyPreview(BaseModel):
    """The quoted message shown above a reply."""

    id: UUID
    sender_id: UUID
    content: str
    deleted_at: datetime | None = None
    # "image" or "pdf" when the quoted message has a file.
    media_kind: str | None = None
    # The viewer deleted the quoted message for themselves: no text is sent.
    hidden: bool = False

    model_config = ConfigDict(from_attributes=True)

    @field_validator("content")
    @classmethod
    def shorten(cls, value: str) -> str:
        return value[:REPLY_PREVIEW_LENGTH]


class MessageResponse(BaseModel):
    id: UUID
    conversation_id: UUID
    sender_id: UUID
    content: str
    client_id: str | None = None
    is_read: bool
    created_at: datetime
    delivered_at: datetime | None = None
    read_at: datetime | None = None
    reply_to: ReplyPreview | None = None
    # Deleted for everyone: content is empty.
    deleted_at: datetime | None = None
    signature: str | None = None
    media: MediaInfo | None = None

    model_config = ConfigDict(from_attributes=True)

    def hiding_quotes(self, hidden: set) -> "MessageResponse":
        """Blank the quote if the viewer deleted the quoted message for themselves."""
        if self.reply_to is None or self.reply_to.id not in hidden:
            return self
        quote = ReplyPreview(
            id=self.reply_to.id, sender_id=self.reply_to.sender_id, content="", hidden=True
        )
        return self.model_copy(update={"reply_to": quote})
