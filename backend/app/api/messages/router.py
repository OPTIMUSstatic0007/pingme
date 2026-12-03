from typing import List
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.user import User
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.message_repository import MessageRepository
from app.schemas.message import MessageCreate, MessageResponse
from app.services.message_service import MessageService
from app.services.push_service import get_push_sender
from app.websocket.connection_manager import manager
from app.websocket.router import run_detached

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
    service: MessageService = Depends(get_message_service),
):
    try:
        message = await service.send_message(
            conversation_id=request.conversation_id,
            sender_id=current_user.id,
            content=request.content,
        )
    except (LookupError, PermissionError) as e:
        raise _http_error(e)

    recipient_id = await service.recipient_of(request.conversation_id, current_user.id)
    if recipient_id is not None and str(recipient_id) not in manager.active_connections:
        # Offline: tell their phone. The text itself is not sent through Google.
        run_detached(
            get_push_sender().send_to_user(
                recipient_id,
                {
                    "type": "new_message",
                    "conversation_id": str(message.conversation_id),
                    "message_id": str(message.id),
                    "sender_id": str(current_user.id),
                },
                notification={
                    "title": "PingMe",
                    "body": f"New message from {current_user.username}",
                },
                ttl_seconds=7 * 24 * 60 * 60,
                collapse_key=str(message.conversation_id),
            )
        )
    return message


@router.get("/{conversation_id}", response_model=List[MessageResponse])
async def get_messages(
    conversation_id: UUID,
    current_user: User = Depends(get_current_user),
    service: MessageService = Depends(get_message_service),
):
    try:
        return await service.get_messages(
            conversation_id=conversation_id,
            user_id=current_user.id,
        )
    except (LookupError, PermissionError) as e:
        raise _http_error(e)


@router.patch("/{message_id}/read", status_code=status.HTTP_204_NO_CONTENT)
async def mark_message_read(
    message_id: UUID,
    current_user: User = Depends(get_current_user),
    service: MessageService = Depends(get_message_service),
):
    try:
        await service.mark_message_read(
            message_id=message_id,
            user_id=current_user.id,
        )
    except (LookupError, PermissionError) as e:
        raise _http_error(e)
