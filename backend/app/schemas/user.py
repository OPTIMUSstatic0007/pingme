from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict, EmailStr, Field


class UserResponse(BaseModel):
    id: UUID
    email: EmailStr
    username: str
    display_name: str | None = None
    is_active: bool
    is_verified: bool
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)


class UserUpdate(BaseModel):
    username: str | None = Field(
        default=None, min_length=3, max_length=50, pattern=r"^[A-Za-z0-9_.]+$"
    )
    display_name: str | None = Field(default=None, min_length=1, max_length=100)


class PublicUser(BaseModel):
    """What other people may see about you: no email."""

    id: UUID
    username: str
    display_name: str | None = None

    model_config = ConfigDict(from_attributes=True)
