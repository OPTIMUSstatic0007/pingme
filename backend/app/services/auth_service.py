from app.core.security import hash_password
from app.models.user import User
from app.repositories.user_repository import UserRepository
from app.schemas.auth import RegisterRequest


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