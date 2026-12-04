from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import FileResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.user import User
from app.schemas.message import MediaInfo
from app.services import media_service
from app.services.media_service import MediaError

router = APIRouter(prefix="/media", tags=["media"])


def _http(error: MediaError) -> HTTPException:
    return HTTPException(status_code=error.status, detail=error.detail)


@router.post(
    "/",
    response_model=MediaInfo,
    status_code=201,
    dependencies=[Depends(limit_by_user("media_upload", limit=30, window_seconds=600))],
)
async def upload_media(
    request: Request,
    conversation_id: UUID = Query(...),
    name: str | None = Query(default=None, max_length=255),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Upload a photo (JPEG, PNG, WebP) or PDF for one chat. Body: the file
    bytes. Then send a message with the returned id as media_id. The server
    keeps the file for 48 hours."""
    try:
        return await media_service.save_upload(
            db, current_user.id, conversation_id, request.stream(), name
        )
    except MediaError as e:
        raise _http(e)


@router.get("/{media_id}")
async def download_media(
    media_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """The file, for the two people in its chat, while it is on the server
    (410 after that)."""
    try:
        media = await media_service.open_for(db, media_id, current_user.id)
    except MediaError as e:
        raise _http(e)
    return FileResponse(
        media_service.path_of(media),
        media_type=media.content_type,
        filename=media.name,
        content_disposition_type="inline",
        headers={
            "Cache-Control": "private, max-age=172800, immutable",
            "X-Content-Type-Options": "nosniff",
        },
    )
