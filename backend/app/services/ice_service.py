import asyncio
import base64
import hashlib
import hmac
import logging
import time

import httpx

from app.core.config import settings

logger = logging.getLogger(__name__)

CLOUDFLARE_TURN_URL = "https://rtc.live.cloudflare.com/v1/turn/keys/{key_id}/credentials/generate-ice-servers"


def turn_rest_credentials(user_id: str, secret: str, ttl_seconds: int) -> tuple[str, str]:
    """Short-lived TURN login in the coturn use-auth-secret format.

    username = "<expiry unix time>:<user id>"
    password = base64(HMAC-SHA1(secret, username))
    """
    username = f"{int(time.time()) + ttl_seconds}:{user_id}"
    digest = hmac.new(secret.encode(), username.encode(), hashlib.sha1).digest()
    return username, base64.b64encode(digest).decode()


class CloudflareTurn:
    """Short-lived Cloudflare TURN logins, shared by everyone until half their
    lifetime has passed (one request to Cloudflare per few hours, not per call).
    On any error the call goes ahead with the other servers."""

    def __init__(self) -> None:
        self._servers: list[dict] = []
        self._expires = 0.0
        self._lock = asyncio.Lock()

    def reset(self) -> None:
        self._servers = []
        self._expires = 0.0

    async def servers(self) -> list[dict]:
        key_id, secret = settings.CLOUDFLARE_TURN_KEY_ID, settings.CLOUDFLARE_TURN_KEY_SECRET
        if not key_id or not secret:
            return []
        async with self._lock:
            if self._servers and time.monotonic() < self._expires:
                return self._servers
            ttl = settings.TURN_CREDENTIAL_TTL_SECONDS
            try:
                async with httpx.AsyncClient(timeout=5) as http:
                    response = await http.post(
                        CLOUDFLARE_TURN_URL.format(key_id=key_id),
                        headers={"Authorization": f"Bearer {secret}"},
                        json={"ttl": ttl},
                    )
                response.raise_for_status()
                servers = [
                    {"urls": s["urls"], "username": s["username"], "credential": s["credential"]}
                    for s in response.json()["iceServers"]
                    # TURN only; STUN is listed already.
                    if s.get("username") and s.get("credential")
                ]
            except Exception as e:  # noqa: BLE001 - never block a call on this
                logger.warning("Cloudflare TURN unavailable: %s", type(e).__name__)
                return self._servers if time.monotonic() < self._expires + ttl / 2 else []
            self._servers = servers
            self._expires = time.monotonic() + ttl / 2
            return servers


cloudflare_turn = CloudflareTurn()


async def build_ice_servers(user_id: str) -> dict:
    """ICE server list for RTCPeerConnection, plus how long it stays valid.

    Order matters: phones prefer TURN servers listed earlier, so Cloudflare
    (big free allowance) goes first and the hosted TURN with the small
    monthly cap is only used if Cloudflare can't be reached.
    """
    servers: list[dict] = []

    if settings.STUN_URLS:
        servers.append({"urls": settings.STUN_URLS})

    servers.extend(await cloudflare_turn.servers())

    if settings.TURN_URLS:
        if settings.TURN_SECRET:
            username, credential = turn_rest_credentials(
                user_id, settings.TURN_SECRET, settings.TURN_CREDENTIAL_TTL_SECONDS
            )
            servers.append(
                {"urls": settings.TURN_URLS, "username": username, "credential": credential}
            )
        elif settings.TURN_USERNAME and settings.TURN_PASSWORD:
            servers.append(
                {
                    "urls": settings.TURN_URLS,
                    "username": settings.TURN_USERNAME,
                    "credential": settings.TURN_PASSWORD,
                }
            )

    return {
        "ice_servers": servers,
        # Cached Cloudflare logins can be up to half their lifetime old.
        "ttl_seconds": settings.TURN_CREDENTIAL_TTL_SECONDS // 2,
        "has_turn": any("username" in server for server in servers),
    }
