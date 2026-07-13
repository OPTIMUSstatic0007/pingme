from datetime import UTC, datetime, timedelta

from app.core.security import hash_password
from app.models.user import User
from app.repositories.user_repository import UserRepository
from app.schemas.auth import RegisterRequest
from app.core.security import (
    create_access_token,
    create_refresh_token,
    verify_password,
    hash_refresh_token,
)
from app.schemas.auth import LoginRequest, TokenResponse
from app.models.refresh_token import RefreshToken
from app.repositories.refresh_token_repository import RefreshTokenRepository

class AuthService:

    def __init__(
        self,
        user_repository: UserRepository,
        refresh_repository: RefreshTokenRepository,
    ):
        self.user_repository = user_repository
        self.refresh_repository = refresh_repository

    async def register(self, request: RegisterRequest) -> User:

        if await self.user_repository.get_by_email(request.email):
            raise ValueError("Email already registered")

        if await self.user_repository.get_by_username(request.username):
            raise ValueError("Username already taken")

        user = User(
            email=request.email,
            username=request.username,
            password_hash=hash_password(request.password),
        )

        return await self.user_repository.create(user)

    async def login(
        self,
        request: LoginRequest,
    ) -> TokenResponse:

        user = await self.user_repository.get_by_email(request.email)

        if user is None:
            raise ValueError("Invalid email or password")

        if not verify_password(
            request.password,
            user.password_hash,
        ):
            raise ValueError("Invalid email or password")

        access_token = create_access_token(str(user.id))
        refresh_token = create_refresh_token(str(user.id))

        refresh = RefreshToken(
            user_id=user.id,
            token_hash=hash_refresh_token(refresh_token),
            expires_at=datetime.now(UTC)
            + timedelta(days=30),
        )

        await self.refresh_repository.create(refresh)

        return TokenResponse(
            access_token=access_token,
            refresh_token=refresh_token,
        )