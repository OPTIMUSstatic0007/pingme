from typing import Sequence
from uuid import UUID

from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.time import utcnow
from app.models.device_token import DeviceToken


class DeviceTokenRepository:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def upsert(self, user_id: UUID, token: str, platform: str) -> DeviceToken:
        """Save a token for this user; moves it if another account had it."""
        result = await self.db.execute(select(DeviceToken).where(DeviceToken.token == token))
        device = result.scalar_one_or_none()
        if device is None:
            device = DeviceToken(user_id=user_id, token=token, platform=platform)
            self.db.add(device)
        else:
            device.user_id = user_id
            device.platform = platform
            device.last_seen_at = utcnow()
        await self.db.commit()
        return device

    async def tokens_for_user(self, user_id: UUID) -> Sequence[str]:
        result = await self.db.execute(
            select(DeviceToken.token).where(DeviceToken.user_id == user_id)
        )
        return result.scalars().all()

    async def delete_for_user(self, user_id: UUID, token: str) -> None:
        await self.db.execute(
            delete(DeviceToken).where(DeviceToken.user_id == user_id, DeviceToken.token == token)
        )
        await self.db.commit()

    async def delete_tokens(self, tokens: Sequence[str]) -> None:
        if tokens:
            await self.db.execute(delete(DeviceToken).where(DeviceToken.token.in_(tokens)))
            await self.db.commit()
