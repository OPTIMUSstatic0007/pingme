from uuid import UUID

from fastapi import Depends, HTTPException, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.security import decode_access_token, oauth2_scheme
from app.database.session import get_db
from app.models.user import User
from app.repositories.user_repository import UserRepository


def _unauthorized(detail: str) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail=detail,
        headers={"WWW-Authenticate": "Bearer"},
    )


async def user_from_access_token(token: str, db: AsyncSession) -> User:
    """Return the active user an access token belongs to, or raise 401."""
    payload = decode_access_token(token)

    try:
        user_id = UUID(payload["sub"])
    except (KeyError, ValueError, TypeError):
        raise _unauthorized("Invalid token")

    user = await UserRepository(db).get_by_id(user_id)

    if user is None or not user.is_active:
        raise _unauthorized("User not found or inactive")

    return user


async def get_current_user(
    token: str = Depends(oauth2_scheme),
    db: AsyncSession = Depends(get_db),
) -> User:
    return await user_from_access_token(token, db)
