"""Blocks and read-receipt rules, shared by chat, calls and profiles."""

from uuid import UUID

from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.block import Block
from app.models.user import User


async def has_blocked(db: AsyncSession, blocker: UUID, blocked: UUID) -> bool:
    return await db.get(Block, (blocker, blocked)) is not None


async def blocked_either_way(db: AsyncSession, a: UUID, b: UUID) -> bool:
    found = await db.scalar(
        select(Block.blocker_id).where(
            or_(
                (Block.blocker_id == a) & (Block.blocked_id == b),
                (Block.blocker_id == b) & (Block.blocked_id == a),
            )
        )
    )
    return found is not None


async def receipts_between(db: AsyncSession, a: UUID, b: UUID) -> bool:
    """Read receipts show only when both people have them on."""
    rows = (await db.execute(select(User.read_receipts).where(User.id.in_([a, b])))).scalars().all()
    return len(rows) == 2 and all(rows)


def hide_read(message: dict) -> dict:
    """A message as its sender sees it when receipts are off: never "read"."""
    return {**message, "read_at": None, "is_read": False}
