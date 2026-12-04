from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.core.time import utcnow
from app.models.block import Block
from app.models.user import User, UserAvatar
from app.repositories.user_repository import UserRepository
from app.schemas.user import (
    DeleteAccount,
    IdentityKeyUpdate,
    Presence,
    PublicUser,
    UserResponse,
    UserUpdate,
)
from app.services.presence import presence_of
from app.services.privacy import has_blocked
from app.websocket.connection_manager import manager

router = APIRouter(
    prefix="/users",
    tags=["Users"],
)


@router.get(
    "/me",
    response_model=UserResponse,
)
async def me(
    current_user: User = Depends(get_current_user),
):
    return current_user


@router.get(
    "/lookup",
    response_model=PublicUser,
    dependencies=[Depends(limit_by_user("user_lookup", limit=60, window_seconds=60))],
)
async def lookup_user(
    username: str = Query(min_length=3, max_length=50),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Find someone by exact username (to call or message them). Email is never shown."""
    user = await UserRepository(db).get_by_username(username)
    if user is None or not user.is_active or await has_blocked(db, user.id, current_user.id):
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found")
    return user


@router.patch("/me", response_model=UserResponse)
async def update_me(
    request: UserUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Change your username (others find you by it) or display name."""
    repository = UserRepository(db)

    if request.username is not None and request.username != current_user.username:
        taken = await repository.get_by_username(request.username)
        if taken is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT, detail="Username already taken"
            )
        current_user.username = request.username

    if request.display_name is not None:
        current_user.display_name = request.display_name.strip() or None

    if request.about is not None:
        current_user.about = request.about.strip() or None

    if request.read_receipts is not None:
        current_user.read_receipts = request.read_receipts
    if request.photo_visibility is not None:
        current_user.photo_visibility = request.photo_visibility
    if request.notify_messages is not None:
        current_user.notify_messages = request.notify_messages
    if request.show_last_seen is not None:
        current_user.show_last_seen = request.show_last_seen

    return await repository.save(current_user)


# --- profile photo ------------------------------------------------------------

MAX_AVATAR_BYTES = 512 * 1024  # the app sends ~50 KB; this is a hard ceiling

_IMAGE_SIGNATURES = {
    bytes.fromhex("ffd8ff"): "image/jpeg",
    bytes.fromhex("89504e470d0a1a0a"): "image/png",
}


def _image_type(data: bytes) -> str | None:
    for signature, content_type in _IMAGE_SIGNATURES.items():
        if data.startswith(signature):
            return content_type
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


@router.put(
    "/me/avatar",
    response_model=UserResponse,
    dependencies=[Depends(limit_by_user("avatar_upload", limit=10, window_seconds=600))],
)
async def upload_avatar(
    request: Request,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Set your profile photo. Body: the JPEG, PNG or WebP bytes."""
    data = bytearray()
    async for chunk in request.stream():
        data.extend(chunk)
        if len(data) > MAX_AVATAR_BYTES:
            raise HTTPException(
                status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="Photo is too large"
            )
    content_type = _image_type(bytes(data))
    if content_type is None:
        raise HTTPException(
            status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
            detail="Send a JPEG, PNG or WebP photo",
        )

    avatar = await db.get(UserAvatar, current_user.id)
    if avatar is None:
        avatar = UserAvatar(user_id=current_user.id, data=bytes(data), content_type=content_type)
        db.add(avatar)
    else:
        avatar.data, avatar.content_type = bytes(data), content_type
    current_user.avatar_updated_at = utcnow()
    return await UserRepository(db).save(current_user)


@router.delete("/me/avatar", response_model=UserResponse)
async def remove_avatar(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    avatar = await db.get(UserAvatar, current_user.id)
    if avatar is not None:
        await db.delete(avatar)
    current_user.avatar_updated_at = None
    return await UserRepository(db).save(current_user)


@router.put(
    "/me/identity-key",
    response_model=UserResponse,
    dependencies=[Depends(limit_by_user("identity_key", limit=10, window_seconds=3600))],
)
async def set_identity_key(
    request: IdentityKeyUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Publish the public half of this phone's identity key. A new key (new
    phone or reinstall) replaces the old one; your contacts see that their
    security code with you changed."""
    if current_user.identity_key != request.public_key:
        current_user.identity_key = request.public_key
        current_user.identity_key_updated_at = utcnow()
        await db.commit()
        await db.refresh(current_user)
    return current_user


@router.get("/{user_id}/avatar")
async def get_avatar(
    user_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Someone's profile photo (signed-in users only)."""
    avatar = await db.get(UserAvatar, user_id)
    owner = await db.get(User, user_id)
    hidden = (
        owner is not None and owner.photo_visibility == "nobody" and owner.id != current_user.id
    )
    if avatar is None or hidden:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="No photo")
    return Response(
        content=avatar.data,
        media_type=avatar.content_type,
        headers={
            # The URL changes with every new photo (?v=...), so it can be cached.
            "Cache-Control": "private, max-age=31536000, immutable",
            "X-Content-Type-Options": "nosniff",
        },
    )


@router.get("/{user_id}/presence", response_model=Presence)
async def get_presence(
    user_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Online / last seen. Empty when either person hides it, or after a block."""
    target = await db.get(User, user_id)
    if target is None or not target.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found")
    return await presence_of(db, current_user, target)


# --- blocking ---------------------------------------------------------------


@router.get("/me/blocked", response_model=list[PublicUser])
async def blocked_users(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """People you blocked, most recent first."""
    rows = await db.execute(
        select(User)
        .join(Block, Block.blocked_id == User.id)
        .where(Block.blocker_id == current_user.id)
        .order_by(Block.created_at.desc())
    )
    return rows.scalars().all()


@router.put("/{user_id}/block", status_code=status.HTTP_204_NO_CONTENT)
async def block_user(
    user_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """They can't message you, call you or find you by username."""
    if user_id == current_user.id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail="You can't block yourself"
        )
    if await db.get(User, user_id) is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found")
    if not await has_blocked(db, current_user.id, user_id):
        db.add(Block(blocker_id=current_user.id, blocked_id=user_id))
        await db.commit()


@router.delete("/{user_id}/block", status_code=status.HTTP_204_NO_CONTENT)
async def unblock_user(
    user_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    block = await db.get(Block, (current_user.id, user_id))
    if block is not None:
        await db.delete(block)
        await db.commit()


# --- delete account -----------------------------------------------------------


@router.delete(
    "/me",
    status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[Depends(limit_by_user("account_delete", limit=5, window_seconds=600))],
)
async def delete_account(
    request: DeleteAccount,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Delete your account and everything stored about you: profile, photo,
    chats, calls, devices and sessions. Cannot be undone."""
    if request.confirm_username != current_user.username:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail="Type your username to confirm"
        )
    user_id = str(current_user.id)
    await db.delete(current_user)  # chats, messages, calls, photo... go with it
    await db.commit()
    await manager.close(user_id, reason="account deleted")
