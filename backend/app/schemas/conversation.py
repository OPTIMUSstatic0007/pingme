from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict

from app.schemas.message import MessageResponse
from app.schemas.user import PublicUser


class ConversationCreate(BaseModel):
    user_id: UUID


class ConversationResponse(BaseModel):
    id: UUID
    participant_1_id: UUID
    participant_2_id: UUID
    created_at: datetime
    updated_at: datetime

    model_config = ConfigDict(from_attributes=True)


class ConversationSummary(ConversationResponse):
    """One row of the chat list."""

    other_user: PublicUser
    last_message: MessageResponse | None = None
    unread_count: int = 0
