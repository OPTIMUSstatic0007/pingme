from typing import List
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.conversation import Conversation
from app.models.user import User
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.message_repository import MessageRepository
from app.schemas.message import MessageCreate, MessageResponse
from app.services import chat_service
from app.services.chat_service import ChatError, hidden_from
from app.services.membership import other_person
from app.services.message_service import MessageService
from app.services.privacy import receipts_between

router = APIRouter(
    prefix="/messages",
    tags=["Messages"],
)


def get_message_service(db: AsyncSession = Depends(get_db)) -> MessageService:
    return MessageService(MessageRepository(db), ConversationRepository(db))


def _http_error(error: Exception) -> HTTPException:
    if isinstance(error, LookupError):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(error))
    return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(error))


@router.post(
    "/",
    response_model=MessageResponse,
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(limit_by_user("message_send", limit=60, window_seconds=60))],
)
async def send_message(
    request: MessageCreate,
    current_user: User = Depends(get_current_user),
):
    """Send a message. The recipient gets it live on /ws, or by push if offline.
    The app should prefer the "chat.send" frame on /ws; this is the same path."""
    try:
        return await chat_service.send_message(
            current_user.id,
            current_user.username,
            request.conversation_id,
            request.content,
            request.client_id,
            request.reply_to_id,
            request.signature,
            request.media_id,
        )
    except ChatError as e:
        status_code = status.HTTP_403_FORBIDDEN if e.status == 404 else e.status
        raise HTTPException(status_code=status_code, detail=e.detail)


@router.get("/{conversation_id}", response_model=List[MessageResponse])
async def get_messages(
    conversation_id: UUID,
    limit: int = Query(default=50, ge=1, le=200),
    before: UUID | None = Query(
        default=None, description="Message id: return the messages sent before it (paging)."
    ),
    current_user: User = Depends(get_current_user),
    service: MessageService = Depends(get_message_service),
    db: AsyncSession = Depends(get_db),
):
    """Newest page of messages, oldest first within the page. For older
    messages, pass the id of the first message you have as `before`."""
    try:
        messages = await service.get_messages(
            conversation_id=conversation_id,
            user_id=current_user.id,
            limit=limit,
            before=before,
        )
    except (LookupError, PermissionError) as e:
        raise _http_error(e)

    quoted = [m.reply_to_id for m in messages if m.reply_to_id]
    hidden = await hidden_from(db, current_user.id, quoted)
    rows = [MessageResponse.model_validate(m).hiding_quotes(hidden) for m in messages]
    conversation = await db.get(Conversation, conversation_id)
    # Groups always show read ticks; direct chats respect both people's setting.
    if rows and conversation is not None and not conversation.is_group:
        other = other_person(conversation, current_user.id)
        if not await receipts_between(db, current_user.id, other):
            rows = [
                r.model_copy(update={"read_at": None, "is_read": False})
                if r.sender_id == current_user.id
                else r
                for r in rows
            ]
    return rows


@router.patch("/{message_id}/read", status_code=status.HTTP_204_NO_CONTENT)
async def mark_message_read(
    message_id: UUID,
    current_user: User = Depends(get_current_user),
    service: MessageService = Depends(get_message_service),
):
    """Mark this message, and everything before it from the other person, as read."""
    try:
        conversation_id = await service.check_can_mark_read(
            message_id=message_id,
            user_id=current_user.id,
        )
    except (LookupError, PermissionError) as e:
        raise _http_error(e)
    await chat_service.mark_read(current_user.id, conversation_id, message_id)


@router.delete("/{message_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_message(
    message_id: UUID,
    for_everyone: bool = Query(
        default=False,
        description="true: remove it for both people (your own messages, within 1 hour). "
        "false: hide it only on your side.",
    ),
    current_user: User = Depends(get_current_user),
):
    """Delete a message for yourself, or for everyone."""
    try:
        await chat_service.delete_message(current_user.id, message_id, for_everyone)
    except ChatError as e:
        raise HTTPException(status_code=e.status, detail=e.detail)
