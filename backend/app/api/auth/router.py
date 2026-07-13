from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.ext.asyncio import AsyncSession
from app.schemas.auth import LoginRequest, TokenResponse

from app.database.session import get_db
from app.repositories.user_repository import UserRepository
from app.repositories.refresh_token_repository import RefreshTokenRepository
from app.schemas.auth import MessageResponse, RegisterRequest
from app.schemas.user import UserResponse
from app.services.auth_service import AuthService

router = APIRouter(
    prefix="/auth",
    tags=["Authentication"],
)


@router.post(
    "/register",
    response_model=UserResponse,
    status_code=status.HTTP_201_CREATED,
)
async def register(
    request: RegisterRequest,
    db: AsyncSession = Depends(get_db),
):
    user_repository = UserRepository(db)
    refresh_repository = RefreshTokenRepository(db)

    service = AuthService(
        user_repository,
        refresh_repository,
    )

    try:
        user = await service.register(request)
        return user

    except ValueError as e:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=str(e),
        )


@router.post(
    "/login",
    response_model=TokenResponse,
)
async def login(
    request: LoginRequest,
    db: AsyncSession = Depends(get_db),
):
    user_repository = UserRepository(db)
    refresh_repository = RefreshTokenRepository(db)

    service = AuthService(
        user_repository,
        refresh_repository,
    )

    try:
        return await service.login(request)

    except ValueError as e:
        raise HTTPException(
            status_code=400,
            detail=str(e),
        )