from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, EmailStr, Field, computed_field, field_validator

from app.core.keys import check_public_key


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
    # Your settings (only you see these).
    read_receipts: bool = True
    photo_visibility: str = "everyone"
    notify_messages: bool = True
    show_last_seen: bool = True
    identity_key: str | None = None

    model_config = ConfigDict(from_attributes=True)


class IdentityKeyUpdate(BaseModel):
    # Ed25519 public key, base64 (32 bytes).
    public_key: str

    @field_validator("public_key")
    @classmethod
    def key_shape(cls, value: str) -> str:
        return check_public_key(value)


class UserUpdate(BaseModel):
    username: str | None = Field(
        default=None, min_length=3, max_length=50, pattern=r"^[A-Za-z0-9_.]+$"
    )
    display_name: str | None = Field(default=None, min_length=1, max_length=100)
    # "" clears it.
    about: str | None = Field(default=None, max_length=140)
    read_receipts: bool | None = None
    photo_visibility: Literal["everyone", "nobody"] | None = None
    notify_messages: bool | None = None
    show_last_seen: bool | None = None


class PublicUser(_Avatar):
    """What other people may see about you: no email."""

    username: str
    display_name: str | None = None
    about: str | None = None
    # Public identity key, for checking signatures and security codes.
    identity_key: str | None = None
    photo_visibility: str = Field(default="everyone", exclude=True)

    @computed_field  # type: ignore[prop-decorator]
    @property
    def avatar_url(self) -> str | None:
        if self.photo_visibility == "nobody":
            return None  # the owner hid their photo
        return avatar_path(self.id, self.avatar_updated_at)

    model_config = ConfigDict(from_attributes=True)


class DeleteAccount(BaseModel):
    # Type your username to confirm.
    confirm_username: str


class Presence(BaseModel):
    """Online / last seen. Both are empty when either person hides them."""

    user_id: UUID
    online: bool = False
    last_seen_at: datetime | None = None
