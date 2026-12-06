from typing import List
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.user import User
from app.repositories.conversation_repository import ConversationRepository
from app.repositories.user_repository import UserRepository
from app.schemas.conversation import (
    ConversationCreate,
    ConversationResponse,
    ConversationSummary,
)
from app.schemas.message import MessageResponse
from app.services.chat_delete import ChatDeleteError, clear_chat
from app.services.conversation_service import ConversationService

router = APIRouter(
    prefix="/conversations",
    tags=["Conversations"],
)


def get_conversation_service(db: AsyncSession = Depends(get_db)) -> ConversationService:
    return ConversationService(ConversationRepository(db), UserRepository(db))


@router.post(
    "/",
    response_model=ConversationResponse,
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(limit_by_user("conversation_create", limit=30, window_seconds=60))],
)
async def create_conversation(
    request: ConversationCreate,
    current_user: User = Depends(get_current_user),
    service: ConversationService = Depends(get_conversation_service),
):
    try:
        return await service.create_conversation(
            user1_id=current_user.id,
            user2_id=request.user_id,
        )
    except LookupError as e:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(e))
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.get("/", response_model=List[ConversationSummary])
async def list_conversations(
    include_groups: bool = Query(
        default=False, description="true: groups too. Older apps leave it out and see only 1:1."
    ),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Chat list: newest activity first, with the other person (or group info),
    last message and unread count."""
    rows = await ConversationRepository(db).summaries_for_user(current_user.id, include_groups)
    summaries = []
    for row in rows:
        last = row["last_message"]
        last = None if last is None else MessageResponse.model_validate(last)
        other = row.get("other_user")
        receipts = other is None or (current_user.read_receipts and other.read_receipts)
        if last is not None and not receipts and last.sender_id == current_user.id:
            last = last.model_copy(update={"read_at": None, "is_read": False})
        summaries.append(
            ConversationSummary(
                **ConversationResponse.model_validate(row["conversation"]).model_dump(),
                other_user=other,
                member_count=row.get("member_count"),
                my_role=row.get("my_role"),
                last_message=last,
                unread_count=row["unread_count"],
            )
        )
    return summaries


@router.get("/{conversation_id}", response_model=ConversationResponse)
async def get_conversation(
    conversation_id: UUID,
    current_user: User = Depends(get_current_user),
    service: ConversationService = Depends(get_conversation_service),
):
    try:
        return await service.get_conversation(conversation_id, current_user.id)
    except LookupError as e:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(e))
    except PermissionError as e:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(e))


@router.delete(
    "/{conversation_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[Depends(limit_by_user("chat_delete", limit=30, window_seconds=60))],
)
async def delete_conversation(
    conversation_id: UUID, current_user: User = Depends(get_current_user)
):
    """Delete a chat from my list (the other people keep theirs). For a group
    this means leaving it."""
    try:
        await clear_chat(current_user.id, conversation_id)
    except ChatDeleteError as e:
        raise HTTPException(status_code=e.status, detail=e.detail)
