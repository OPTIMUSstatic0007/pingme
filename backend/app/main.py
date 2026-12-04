import asyncio
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.auth.router import router as auth_router
from app.api.calls.router import router as calls_router
from app.api.conversations.router import router as conversations_router
from app.api.groups.router import router as groups_router
from app.api.devices.router import router as devices_router
from app.api.media.router import router as media_router
from app.api.messages.router import router as messages_router
from app.api.users.router import router as users_router
from app.core.config import settings
from app.core.logging import setup_logging
from app.database.session import get_db
from app.services.media_service import purge_forever
from app.websocket.call_tracker import close_calls_left_open
from app.websocket.router import router as websocket_router

setup_logging()


@asynccontextmanager
async def lifespan(_: FastAPI):
    await close_calls_left_open()
    purge = asyncio.create_task(purge_forever())
    yield
    purge.cancel()


app = FastAPI(
    title=f"{settings.APP_NAME} API",
    version=settings.APP_VERSION,
    lifespan=lifespan,
)

if settings.CORS_ORIGINS:
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.CORS_ORIGINS,
        allow_methods=["GET", "POST", "PATCH", "DELETE"],
        allow_headers=["Authorization", "Content-Type"],
    )
app.include_router(users_router)
app.include_router(auth_router)
app.include_router(conversations_router)
app.include_router(groups_router)
app.include_router(messages_router)
app.include_router(calls_router)
app.include_router(devices_router)
app.include_router(media_router)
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
