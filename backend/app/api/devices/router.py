from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.dependencies import get_current_user
from app.core.rate_limit import limit_by_user
from app.database.session import get_db
from app.models.user import User
from app.repositories.device_token_repository import DeviceTokenRepository
from app.schemas.device import DeviceRegister, DeviceUnregister

router = APIRouter(
    prefix="/devices",
    tags=["Devices"],
)


@router.post(
    "/",
    status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[Depends(limit_by_user("device_register", limit=20, window_seconds=60))],
)
async def register_device(
    request: DeviceRegister,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Save this phone's Firebase token. Call after login and whenever it changes."""
    await DeviceTokenRepository(db).upsert(current_user.id, request.token, request.platform)


@router.delete("/", status_code=status.HTTP_204_NO_CONTENT)
async def unregister_device(
    request: DeviceUnregister,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Stop pushes to this phone."""
    await DeviceTokenRepository(db).delete_for_user(current_user.id, request.token)
