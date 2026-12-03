from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.user import User
from app.repositories.user_repository import UserRepository
from app.schemas.user import PublicUser, UserResponse, UserUpdate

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
    if user is None or not user.is_active:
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
        current_user.display_name = request.display_name

    return await repository.save(current_user)
