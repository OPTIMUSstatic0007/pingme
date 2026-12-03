"""
Push notifications through Firebase Cloud Messaging (HTTP v1 API).

Push is off unless FIREBASE_CREDENTIALS_FILE points at the Firebase
service-account JSON. Tokens Firebase reports as dead are deleted.
"""

import asyncio
import json
import logging
from typing import Protocol
from uuid import UUID

import httpx

from app.core.config import settings
from app.database.session import AsyncSessionLocal
from app.repositories.device_token_repository import DeviceTokenRepository

logger = logging.getLogger(__name__)

FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"


class PushSender(Protocol):
    enabled: bool

    async def send_to_user(
        self,
        user_id: UUID,
        data: dict[str, str],
        *,
        notification: dict[str, str] | None = None,
        ttl_seconds: int = 3600,
        collapse_key: str | None = None,
    ) -> int:
        """Push to every phone of the user. Returns how many were accepted."""
        ...


class DisabledPushSender:
    enabled = False

    async def send_to_user(self, user_id, data, *, notification=None, ttl_seconds=3600,
                           collapse_key=None) -> int:
        logger.debug(f"push disabled, skipped {data.get('type')} for {user_id}")
        return 0


class FcmPushSender:
    enabled = True

    def __init__(self, credentials_file: str, client: httpx.AsyncClient | None = None):
        from google.oauth2 import service_account

        with open(credentials_file, encoding="utf-8") as f:
            info = json.load(f)
        self.project_id = info["project_id"]
        self._credentials = service_account.Credentials.from_service_account_info(
            info, scopes=[FCM_SCOPE]
        )
        self._client = client or httpx.AsyncClient(timeout=10)
        self._token_lock = asyncio.Lock()

    async def _access_token(self) -> str:
        async with self._token_lock:
            if not self._credentials.valid:
                from google.auth.transport.requests import Request

                # google-auth refreshes synchronously; keep it off the event loop.
                await asyncio.to_thread(self._credentials.refresh, Request())
            return self._credentials.token

    async def _send_one(self, token: str, message: dict) -> str:
        """Returns "ok", "dead" (delete the token) or "error"."""
        url = f"https://fcm.googleapis.com/v1/projects/{self.project_id}/messages:send"
        try:
            response = await self._client.post(
                url,
                headers={"Authorization": f"Bearer {await self._access_token()}"},
                json={"message": {**message, "token": token}},
            )
        except Exception as e:
            logger.warning(f"push request failed: {type(e).__name__}")
            return "error"

        if response.status_code == 200:
            return "ok"
        error = response.json().get("error", {}) if response.content else {}
        detail = (error.get("message") or "").lower()
        if response.status_code == 404 or (
            response.status_code == 400 and "registration token" in detail
        ):
            return "dead"
        logger.warning(f"push rejected: {response.status_code} {error.get('status')}")
        return "error"

    async def send_to_user(self, user_id, data, *, notification=None, ttl_seconds=3600,
                           collapse_key=None) -> int:
        async with AsyncSessionLocal() as db:
            tokens = list(await DeviceTokenRepository(db).tokens_for_user(user_id))
        if not tokens:
            return 0

        android: dict = {"priority": "HIGH", "ttl": f"{ttl_seconds}s"}
        if collapse_key:
            android["collapse_key"] = collapse_key
        message: dict = {"data": data, "android": android}
        if notification:
            message["notification"] = notification

        results = await asyncio.gather(*(self._send_one(t, message) for t in tokens))
        dead = [t for t, r in zip(tokens, results) if r == "dead"]
        if dead:
            async with AsyncSessionLocal() as db:
                await DeviceTokenRepository(db).delete_tokens(dead)
            logger.info(f"removed {len(dead)} dead push token(s) for {user_id}")
        return results.count("ok")


def _build_sender() -> PushSender:
    path = settings.FIREBASE_CREDENTIALS_FILE
    if not path:
        return DisabledPushSender()
    try:
        sender = FcmPushSender(path)
        logger.info(f"push enabled for Firebase project {sender.project_id}")
        return sender
    except Exception as e:
        logger.error(f"push disabled, could not load FIREBASE_CREDENTIALS_FILE: {e}")
        return DisabledPushSender()


_sender: PushSender | None = None


def get_push_sender() -> PushSender:
    global _sender
    if _sender is None:
        _sender = _build_sender()
    return _sender


def set_push_sender(sender: PushSender | None) -> None:
    """Swap the sender (tests). None rebuilds it from settings on next use."""
    global _sender
    _sender = sender


async def has_push_tokens(user_id: UUID) -> bool:
    async with AsyncSessionLocal() as db:
        return bool(await DeviceTokenRepository(db).tokens_for_user(user_id))
