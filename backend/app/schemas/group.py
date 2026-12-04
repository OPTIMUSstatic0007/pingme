from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from app.models.conversation import MAX_GROUP_MEMBERS
from app.schemas.user import PublicUser


class GroupCreate(BaseModel):
    title: str = Field(max_length=200)
    member_ids: list[UUID] = Field(min_length=1, max_length=MAX_GROUP_MEMBERS - 1)


class GroupRename(BaseModel):
    title: str = Field(max_length=200)


class GroupAddMembers(BaseModel):
    user_ids: list[UUID] = Field(min_length=1, max_length=MAX_GROUP_MEMBERS - 1)


class GroupRole(BaseModel):
    role: Literal["admin", "member"]


class GroupMember(BaseModel):
    user: PublicUser
    role: str
    joined_at: datetime

    model_config = ConfigDict(from_attributes=True)


class GroupDetail(BaseModel):
    id: UUID
    title: str
    created_by_id: UUID | None = None
    created_at: datetime
    max_members: int = MAX_GROUP_MEMBERS
    members: list[GroupMember]
