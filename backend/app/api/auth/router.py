from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy import delete, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.rate_limit import client_ip, limit_by_ip, login_lockout, too_many_requests
from app.core.dependencies import get_current_user
from app.database.session import get_db
from app.models.device_token import DeviceToken
from app.models.refresh_token import RefreshToken
from app.models.user import User
from app.repositories.refresh_token_repository import RefreshTokenRepository
from app.repositories.user_repository import UserRepository
from app.schemas.auth import (
    GoogleLoginRequest,
    LoginRequest,
    LogoutRequest,
    RefreshTokenRequest,
    RegisterRequest,
    TokenResponse,
)
from app.schemas.user import UserResponse
from app.services.auth_service import AuthError, AuthService
from app.websocket.connection_manager import manager

router = APIRouter(
    prefix="/auth",
    tags=["Authentication"],
)


def get_auth_service(db: AsyncSession = Depends(get_db)) -> AuthService:
    return AuthService(UserRepository(db), RefreshTokenRepository(db))


def _unauthorized(error: AuthError) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail=str(error),
        headers={"WWW-Authenticate": "Bearer"},
    )


@router.post(
    "/register",
    response_model=UserResponse,
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(limit_by_ip("register", limit=10, window_seconds=600))],
)
async def register(
    request: RegisterRequest,
    service: AuthService = Depends(get_auth_service),
):
    try:
        return await service.register(request)
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post(
    "/login",
    response_model=TokenResponse,
    dependencies=[Depends(limit_by_ip("login", limit=20, window_seconds=60))],
)
async def login(
    request: LoginRequest,
    http_request: Request,
    service: AuthService = Depends(get_auth_service),
):
    lockout_key = f"{request.email.lower()}|{client_ip(http_request)}"

    if settings.RATE_LIMIT_ENABLED:
        wait = login_lockout.retry_after(lockout_key)
        if wait is not None:
            raise too_many_requests(wait)

    try:
        tokens = await service.login(request)
    except AuthError as e:
        if settings.RATE_LIMIT_ENABLED:
            login_lockout.record_failure(lockout_key)
        raise _unauthorized(e)

    login_lockout.clear(lockout_key)
    return tokens


@router.post(
    "/google",
    response_model=TokenResponse,
    dependencies=[Depends(limit_by_ip("google_login", limit=20, window_seconds=60))],
)
async def google_login(
    request: GoogleLoginRequest,
    service: AuthService = Depends(get_auth_service),
):
    """Sign in or sign up with the ID token from Google sign-in on the phone."""
    if not settings.GOOGLE_CLIENT_IDS:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Google sign-in is not configured",
        )
    try:
        return await service.google_login(request.id_token)
    except AuthError as e:
        raise _unauthorized(e)


@router.post(
    "/refresh",
    response_model=TokenResponse,
    dependencies=[Depends(limit_by_ip("refresh", limit=30, window_seconds=60))],
)
async def refresh(
    request: RefreshTokenRequest,
    service: AuthService = Depends(get_auth_service),
):
    try:
        return await service.refresh(request.refresh_token)
    except AuthError as e:
        raise _unauthorized(e)


@router.post(
    "/logout",
    status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[Depends(limit_by_ip("logout", limit=30, window_seconds=60))],
)
async def logout(
    request: LogoutRequest,
    service: AuthService = Depends(get_auth_service),
):
    await service.logout(request.refresh_token, device_token=request.device_token)


@router.post("/logout-all", status_code=status.HTTP_204_NO_CONTENT)
async def logout_all(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Sign out on every phone: all sessions end, pushes stop, the live
    connection closes. Access tokens already issued expire on their own soon."""
    await db.execute(
        update(RefreshToken).where(RefreshToken.user_id == current_user.id).values(is_revoked=True)
    )
    await db.execute(delete(DeviceToken).where(DeviceToken.user_id == current_user.id))
    await db.commit()
    await manager.close(str(current_user.id), reason="signed out everywhere")
