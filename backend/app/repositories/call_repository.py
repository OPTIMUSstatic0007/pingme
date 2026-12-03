from datetime import datetime
from typing import Any, Sequence
from uuid import UUID

from sqlalchemy import or_, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import aliased

from app.core.time import utcnow
from app.models.call import Call, CallStatus
from app.models.user import User


class CallRepository:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def create(self, call: Call) -> Call:
        self.db.add(call)
        await self.db.commit()
        return call

    async def update(self, call_id: UUID, **fields: Any) -> None:
        await self.db.execute(update(Call).where(Call.id == call_id).values(**fields))
        await self.db.commit()

    async def close_open_calls(self, reason: str) -> int:
        """Mark calls left ringing/active (e.g. by a server restart) as failed."""
        result = await self.db.execute(
            update(Call)
            .where(Call.status.in_(CallStatus.OPEN))
            .values(status=CallStatus.FAILED, end_reason=reason, ended_at=utcnow())
        )
        await self.db.commit()
        return result.rowcount or 0

    async def history_for_user(
        self, user_id: UUID, limit: int, before: datetime | None
    ) -> Sequence[tuple[Call, str, str]]:
        """Calls the user made or received, newest first, with both usernames."""
        caller = aliased(User)
        callee = aliased(User)
        query = (
            select(Call, caller.username, callee.username)
            .join(caller, caller.id == Call.caller_id)
            .join(callee, callee.id == Call.callee_id)
            .where(or_(Call.caller_id == user_id, Call.callee_id == user_id))
            .order_by(Call.started_at.desc())
            .limit(limit)
        )
        if before is not None:
            query = query.where(Call.started_at < before)
        result = await self.db.execute(query)
        return result.all()
