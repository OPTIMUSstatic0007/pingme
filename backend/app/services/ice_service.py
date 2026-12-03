import base64
import hashlib
import hmac
import time

from app.core.config import settings


def turn_rest_credentials(user_id: str, secret: str, ttl_seconds: int) -> tuple[str, str]:
    """Short-lived TURN login in the coturn use-auth-secret format.

    username = "<expiry unix time>:<user id>"
    password = base64(HMAC-SHA1(secret, username))
    """
    username = f"{int(time.time()) + ttl_seconds}:{user_id}"
    digest = hmac.new(secret.encode(), username.encode(), hashlib.sha1).digest()
    return username, base64.b64encode(digest).decode()


def build_ice_servers(user_id: str) -> dict:
    """ICE server list for RTCPeerConnection, plus how long it stays valid."""
    servers: list[dict] = []

    if settings.STUN_URLS:
        servers.append({"urls": settings.STUN_URLS})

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
        "ttl_seconds": settings.TURN_CREDENTIAL_TTL_SECONDS,
        "has_turn": any("username" in server for server in servers),
    }
