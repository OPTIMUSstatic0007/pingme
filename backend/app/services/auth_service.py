from app.core.security import hash_password
from app.models.user import User
from app.repositories.user_repository import UserRepository
from app.schemas.auth import RegisterRequest
from app.core.security import (
    create_access_token,
    create_refresh_token,
    verify_password,
)
from app.schemas.auth import LoginRequest, TokenResponse

class AuthService:
    

    def __init__(self, repository: UserRepository):
        self.repository = repository

    async def register(self, request: RegisterRequest) -> User:

        if await self.repository.get_by_email(request.email):
            raise ValueError("Email already registered")

        if await self.repository.get_by_username(request.username):
            raise ValueError("Username already taken")

        user = User(
            email=request.email,
            username=request.username,
            password_hash=hash_password(request.password),
        )

        return await self.repository.create(user)

    async def login(
        self,
        request: LoginRequest,
    ) -> TokenResponse:

        user = await self.repository.get_by_email(request.email)

        if user is None:
            raise ValueError("Invalid email or password")

        if not verify_password(
            request.password,
            user.password_hash,
        ):
            raise ValueError("Invalid email or password")

        access_token = create_access_token(str(user.id))
        refresh_token = create_refresh_token(str(user.id))

        return TokenResponse(
            access_token=access_token,
            refresh_token=refresh_token,
        )