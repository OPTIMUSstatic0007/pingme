from datetime import datetime
from uuid import UUID

from pydantic import BaseModel, ConfigDict, EmailStr, Field, computed_field


def avatar_path(user_id: UUID, updated_at: datetime | None) -> str | None:
    """Relative URL of the profile photo; changes whenever the photo does."""
    if updated_at is None:
        return None
    return f"/users/{user_id}/avatar?v={int(updated_at.timestamp())}"


class _Avatar(BaseModel):
    id: UUID
    avatar_updated_at: datetime | None = Field(default=None, exclude=True)

    @computed_field  # type: ignore[prop-decorator]
    @property
    def avatar_url(self) -> str | None:
        return avatar_path(self.id, self.avatar_updated_at)


class UserResponse(_Avatar):
    email: EmailStr
    username: str
    display_name: str | None = None
    about: str | None = None
    is_active: bool
    is_verified: bool
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)


class UserUpdate(BaseModel):
    username: str | None = Field(
        default=None, min_length=3, max_length=50, pattern=r"^[A-Za-z0-9_.]+$"
    )
    display_name: str | None = Field(default=None, min_length=1, max_length=100)
    # "" clears it.
    about: str | None = Field(default=None, max_length=140)


class PublicUser(_Avatar):
    """What other people may see about you: no email."""

    username: str
    display_name: str | None = None
    about: str | None = None

    model_config = ConfigDict(from_attributes=True)
