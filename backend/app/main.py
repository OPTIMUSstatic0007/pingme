from fastapi import Depends, FastAPI
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.auth.router import router as auth_router
from app.api.conversations.router import router as conversations_router
from app.api.messages.router import router as messages_router
from app.api.users.router import router as users_router
from app.core.config import settings
from app.core.logging import setup_logging
from app.database.session import get_db
from app.websocket.router import router as websocket_router

setup_logging()

app = FastAPI(
    title=f"{settings.APP_NAME} API",
    version=settings.APP_VERSION,
)
app.include_router(users_router)
app.include_router(auth_router)
app.include_router(conversations_router)
app.include_router(messages_router)
app.include_router(websocket_router)


@app.get("/")
async def root():
    return {"message": "Welcome to PingMe API"}


@app.get("/health")
async def health(
    db: AsyncSession = Depends(get_db),
):
    await db.execute(text("SELECT 1"))

    return {
        "status": "healthy",
        "database": "connected",
    }
