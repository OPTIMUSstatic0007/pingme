from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict

from app.schemas.message import MessageResponse
from app.schemas.user import PublicUser


class ConversationCreate(BaseModel):
    user_id: UUID


class ConversationResponse(BaseModel):
    id: UUID
    kind: str = "direct"
    participant_1_id: UUID | None = None
    participant_2_id: UUID | None = None
    title: str | None = None
    created_at: datetime
    updated_at: datetime

    model_config = ConfigDict(from_attributes=True)


class ConversationSummary(ConversationResponse):
    """One row of the chat list."""

    other_user: PublicUser | None = None  # direct chats
    member_count: int | None = None  # groups
    my_role: str | None = None  # groups: "admin" or "member"
    last_message: MessageResponse | None = None
    unread_count: int = 0
