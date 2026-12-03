from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import Boolean, DateTime, ForeignKey, Index, String
from sqlalchemy.dialects.postgresql import UUID as PG_UUID
from sqlalchemy.orm import Mapped, mapped_column

from app.core.time import utcnow
from app.database.base import Base


class CallStatus:
    RINGING = "ringing"
    ACTIVE = "active"
    ENDED = "ended"  # answered, then hung up
    REJECTED = "rejected"  # callee declined
    CANCELLED = "cancelled"  # caller gave up before an answer
    MISSED = "missed"  # nobody answered before the ring timeout
    BUSY = "busy"  # callee was already in a call
    UNAVAILABLE = "unavailable"  # callee was offline
    FAILED = "failed"  # server restart or error

    OPEN = (RINGING, ACTIVE)
    MISSED_FOR_CALLEE = (CANCELLED, MISSED, BUSY, UNAVAILABLE)


class Call(Base):
    __tablename__ = "calls"
    __table_args__ = (
        Index("ix_calls_caller_started", "caller_id", "started_at"),
        Index("ix_calls_callee_started", "callee_id", "started_at"),
    )

    id: Mapped[UUID] = mapped_column(PG_UUID(as_uuid=True), primary_key=True, default=uuid4)

    caller_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    callee_id: Mapped[UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )

    status: Mapped[str] = mapped_column(String(16), nullable=False, default=CallStatus.RINGING)
    end_reason: Mapped[str | None] = mapped_column(String(32), nullable=True)
    is_video: Mapped[bool] = mapped_column(Boolean, nullable=False, default=False)

    started_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, default=utcnow
    )
    answered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
