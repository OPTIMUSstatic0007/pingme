from datetime import datetime
from typing import List

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.call import CallStatus
from app.models.user import User
from app.repositories.call_repository import CallRepository
from app.schemas.call import CallHistoryItem, IceServersResponse
from app.services.ice_service import build_ice_servers

router = APIRouter(
    prefix="/calls",
    tags=["Calls"],
)


@router.get(
    "/ice-servers",
    response_model=IceServersResponse,
    dependencies=[Depends(limit_by_user("ice_servers", limit=30, window_seconds=60))],
)
async def ice_servers(current_user: User = Depends(get_current_user)):
    """STUN/TURN servers for RTCPeerConnection. Fetch before each call."""
    return await build_ice_servers(str(current_user.id))


@router.post("/{call_id}/decline", status_code=status.HTTP_204_NO_CONTENT)
async def decline_call(call_id: str, current_user: User = Depends(get_current_user)):
    """Decline a ringing call from the lock-screen call UI, without a /ws connection.
    The caller gets "reject" with reason "declined" straight away."""
    from app.websocket.router import call_tracker

    if not await call_tracker.decline(str(current_user.id), call_id):
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="No such ringing call")


@router.get("/history", response_model=List[CallHistoryItem])
async def call_history(
    limit: int = Query(default=50, ge=1, le=100),
    before: datetime | None = Query(
        default=None, description="Return calls started before this time (for paging)."
    ),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    rows = await CallRepository(db).history_for_user(current_user.id, limit, before)

    items = []
    for call, caller_name, callee_name in rows:
        outgoing = call.caller_id == current_user.id
        duration = None
        if call.answered_at and call.ended_at:
            duration = max(0, int((call.ended_at - call.answered_at).total_seconds()))
        items.append(
            CallHistoryItem(
                id=call.id,
                direction="outgoing" if outgoing else "incoming",
                other_user_id=call.callee_id if outgoing else call.caller_id,
                other_username=callee_name if outgoing else caller_name,
                status=call.status,
                missed=not outgoing and call.status in CallStatus.MISSED_FOR_CALLEE,
                is_video=call.is_video,
                end_reason=call.end_reason,
                started_at=call.started_at,
                answered_at=call.answered_at,
                ended_at=call.ended_at,
                duration_seconds=duration,
            )
        )
    return items
