from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator

MAX_MESSAGE_LENGTH = 4000


class MessageCreate(BaseModel):
    conversation_id: UUID
    content: str = Field(max_length=MAX_MESSAGE_LENGTH)
    # Optional ID made by the phone; sending again with the same ID returns
    # the first message instead of creating a duplicate.
    client_id: str | None = Field(default=None, min_length=1, max_length=64)
    # Answer to this message (same conversation).
    reply_to_id: UUID | None = None

    @field_validator("content")
    @classmethod
    def content_not_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("Message cannot be empty")
        return value


REPLY_PREVIEW_LENGTH = 200


class ReplyPreview(BaseModel):
    """The quoted message shown above a reply."""

    id: UUID
    sender_id: UUID
    content: str
    deleted_at: datetime | None = None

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

    model_config = ConfigDict(from_attributes=True)
