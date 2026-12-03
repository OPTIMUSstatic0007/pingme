from datetime import datetime
from uuid import UUID

from pydantic import BaseModel


class IceServer(BaseModel):
    urls: list[str]
    username: str | None = None
    credential: str | None = None


class IceServersResponse(BaseModel):
    ice_servers: list[IceServer]
    ttl_seconds: int
    has_turn: bool


class CallHistoryItem(BaseModel):
    id: UUID
    direction: str  # "outgoing" | "incoming"
    other_user_id: UUID
    other_username: str
    status: str
    missed: bool  # true for incoming calls you never answered
    is_video: bool
    end_reason: str | None
    started_at: datetime
    answered_at: datetime | None
    ended_at: datetime | None
    duration_seconds: int | None
