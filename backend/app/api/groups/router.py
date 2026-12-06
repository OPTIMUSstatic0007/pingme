from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.models.user import User
from app.schemas.group import GroupAddMembers, GroupCreate, GroupDetail, GroupRename, GroupRole
from app.services import group_service
from app.services.group_service import GroupError

router = APIRouter(prefix="/groups", tags=["Groups"])

_limit = Depends(limit_by_user("group_change", limit=30, window_seconds=60))


async def _detail(conversation_id: UUID, user: UUID) -> GroupDetail:
    data = await group_service.group_detail(conversation_id, user)
    conversation = data["conversation"]
    return GroupDetail(
        id=conversation.id,
        title=conversation.title,
        created_by_id=conversation.created_by_id,
        created_at=conversation.created_at,
        members=data["members"],
    )


def _http(error: GroupError) -> HTTPException:
    return HTTPException(status_code=error.status, detail=error.detail)


@router.post("/", response_model=GroupDetail, status_code=status.HTTP_201_CREATED,
             dependencies=[_limit])
async def create_group(request: GroupCreate, current_user: User = Depends(get_current_user)):
    """New group. You become its admin."""
    try:
        group_id = await group_service.create_group(
            current_user.id, request.title, request.member_ids
        )
        return await _detail(group_id, current_user.id)
    except GroupError as e:
        raise _http(e)


@router.get("/{conversation_id}", response_model=GroupDetail)
async def get_group(conversation_id: UUID, current_user: User = Depends(get_current_user)):
    try:
        return await _detail(conversation_id, current_user.id)
    except GroupError as e:
        raise _http(e)


@router.patch("/{conversation_id}", response_model=GroupDetail, dependencies=[_limit])
async def rename_group(
    conversation_id: UUID, request: GroupRename, current_user: User = Depends(get_current_user)
):
    """Admins only."""
    try:
        await group_service.rename(conversation_id, current_user.id, request.title)
        return await _detail(conversation_id, current_user.id)
    except GroupError as e:
        raise _http(e)


@router.post("/{conversation_id}/members", response_model=GroupDetail, dependencies=[_limit])
async def add_members(
    conversation_id: UUID, request: GroupAddMembers, current_user: User = Depends(get_current_user)
):
    """Admins only. A group holds up to 10 people."""
    try:
        await group_service.add_members(conversation_id, current_user.id, request.user_ids)
        return await _detail(conversation_id, current_user.id)
    except GroupError as e:
        raise _http(e)


@router.delete(
    "/{conversation_id}/members/{user_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[_limit],
)
async def remove_member(
    conversation_id: UUID, user_id: UUID, current_user: User = Depends(get_current_user)
):
    """Admins remove someone; pass your own id to leave."""
    try:
        await group_service.remove_member(conversation_id, current_user.id, user_id)
    except GroupError as e:
        raise _http(e)


@router.delete(
    "/{conversation_id}", status_code=status.HTTP_204_NO_CONTENT, dependencies=[_limit]
)
async def delete_group(conversation_id: UUID, current_user: User = Depends(get_current_user)):
    """Admins only: delete the group and its messages for everyone."""
    try:
        await group_service.delete_group(conversation_id, current_user.id)
    except GroupError as e:
        raise _http(e)


@router.put(
    "/{conversation_id}/members/{user_id}/role",
    response_model=GroupDetail,
    dependencies=[_limit],
)
async def set_role(
    conversation_id: UUID,
    user_id: UUID,
    request: GroupRole,
    current_user: User = Depends(get_current_user),
):
    """Admins make others admin, or take it away (a group keeps at least one)."""
    try:
        await group_service.set_role(conversation_id, current_user.id, user_id, request.role)
        return await _detail(conversation_id, current_user.id)
    except GroupError as e:
        raise _http(e)
