import re
import secrets
from datetime import timedelta
from uuid import UUID, uuid4

from app.core.config import settings
from app.core.security import (
    REFRESH_TOKEN_TYPE,
    burn_password_check,
    create_access_token,
    create_refresh_token,
    decode_token,
    hash_password,
    hash_refresh_token,
    verify_password,
)
from app.core.time import utcnow
from app.models.refresh_token import RefreshToken
from app.models.user import User
from app.repositories.refresh_token_repository import RefreshTokenRepository
from app.repositories.user_repository import UserRepository
from app.schemas.auth import LoginRequest, RegisterRequest, TokenResponse
from app.services.google_auth import GoogleTokenError, verify_google_id_token


class AuthError(Exception):
    """Credentials or token rejected. Routers turn this into 401."""


class AuthService:

    def __init__(
        self,
        user_repository: UserRepository,
        refresh_repository: RefreshTokenRepository,
    ):
        self.user_repository = user_repository
        self.refresh_repository = refresh_repository

    async def register(self, request: RegisterRequest) -> User:
        email = request.email.lower()

        if await self.user_repository.get_by_email(email):
            raise ValueError("Email already registered")

        if await self.user_repository.get_by_username(request.username):
            raise ValueError("Username already taken")

        user = User(
            email=email,
            username=request.username,
            password_hash=hash_password(request.password),
        )

        return await self.user_repository.create(user)

    async def login(self, request: LoginRequest) -> TokenResponse:
        user = await self.user_repository.get_by_email(request.email)

        if user is None or user.password_hash is None:
            # Unknown email, or a Google-only account without a password.
            burn_password_check(request.password)
            raise AuthError("Invalid email or password")

        if not verify_password(request.password, user.password_hash):
            raise AuthError("Invalid email or password")

        if not user.is_active:
            raise AuthError("Account is disabled")

        tokens = self._issue_tokens(user.id, family_id=uuid4())
        await self.refresh_repository.commit()
        return tokens

    async def google_login(self, id_token: str) -> TokenResponse:
        """Sign in (or sign up) with a Google ID token from the app."""
        try:
            claims = await verify_google_id_token(id_token)
        except GoogleTokenError as e:
            raise AuthError(str(e))

        google_sub = claims["sub"]
        email = claims["email"].lower()
        is_new = False

        user = await self.user_repository.get_by_google_sub(google_sub)
        if user is None:
            user = await self.user_repository.get_by_email(email)
            if user is not None:
                # Same verified email as an existing account: link Google to it.
                user.google_sub = google_sub
                if not user.display_name and claims.get("name"):
                    user.display_name = claims["name"][:100]
                user.is_verified = True
                await self.user_repository.save(user)
            else:
                user = await self.user_repository.create(
                    User(
                        email=email,
                        username=await self._free_username(email),
                        google_sub=google_sub,
                        display_name=(claims.get("name") or "")[:100] or None,
                        password_hash=None,
                        is_verified=True,
                    )
                )
                is_new = True

        if not user.is_active:
            raise AuthError("Account is disabled")

        tokens = self._issue_tokens(user.id, family_id=uuid4())
        await self.refresh_repository.commit()
        tokens.is_new_user = is_new
        return tokens

    async def _free_username(self, email: str) -> str:
        """A valid, unused username based on the email, e.g. "aditya.k" or "aditya.k_4821"."""
        base = re.sub(r"[^A-Za-z0-9_.]", "", email.split("@")[0])[:40] or "user"
        if len(base) < 3:
            base = f"{base}user"
        candidate = base
        while await self.user_repository.get_by_username(candidate) is not None:
            candidate = f"{base}_{secrets.randbelow(10000):04d}"
        return candidate

    async def refresh(self, raw_refresh_token: str) -> TokenResponse:
        """Swap a refresh token for a new pair. Each refresh token works once."""
        try:
            payload = decode_token(raw_refresh_token, REFRESH_TOKEN_TYPE)
        except Exception:
            raise AuthError("Invalid refresh token")

        stored = await self.refresh_repository.get_by_hash(
            hash_refresh_token(raw_refresh_token), for_update=True
        )

        if stored is None or payload.get("sub") != str(stored.user_id):
            await self.refresh_repository.rollback()
            raise AuthError("Invalid refresh token")

        if stored.is_revoked:
            # A used or revoked token came back: assume it was stolen and end
            # every session from that login.
            await self.refresh_repository.revoke_family(stored.family_id)
            await self.refresh_repository.commit()
            raise AuthError("Refresh token already used. Please log in again.")

        if stored.expires_at <= utcnow():
            await self.refresh_repository.rollback()
            raise AuthError("Refresh token expired")

        user = await self.user_repository.get_by_id(stored.user_id)
        if user is None or not user.is_active:
            await self.refresh_repository.rollback()
            raise AuthError("Account is disabled")

        stored.is_revoked = True
        tokens = self._issue_tokens(user.id, family_id=stored.family_id)
        await self.refresh_repository.commit()
        return tokens

    async def logout(self, raw_refresh_token: str, device_token: str | None = None) -> None:
        """End the session this refresh token belongs to. Silent if unknown."""
        stored = await self.refresh_repository.get_by_hash(
            hash_refresh_token(raw_refresh_token)
        )
        if stored is not None:
            await self.refresh_repository.revoke_family(stored.family_id)
        await self.refresh_repository.commit()

        if stored is not None and device_token:
            from app.repositories.device_token_repository import DeviceTokenRepository

            await DeviceTokenRepository(self.refresh_repository.db).delete_for_user(
                stored.user_id, device_token
            )

    def _issue_tokens(self, user_id: UUID, family_id: UUID) -> TokenResponse:
        """Create an access + refresh pair and stage the refresh token."""
        access_token = create_access_token(str(user_id))
        refresh_token = create_refresh_token(str(user_id))

        self.refresh_repository.add(
            RefreshToken(
                user_id=user_id,
                family_id=family_id,
                token_hash=hash_refresh_token(refresh_token),
                expires_at=utcnow() + timedelta(days=settings.REFRESH_TOKEN_EXPIRE_DAYS),
            )
        )

        return TokenResponse(access_token=access_token, refresh_token=refresh_token)
