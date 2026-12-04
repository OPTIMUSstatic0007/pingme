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
    """ICE server list for RTCPeerConnection, plus how long it stays valid.

    Order matters: phones prefer TURN servers listed earlier, so the primary
    relay (big free allowance) goes first and the one with the small monthly
    cap is only used when the primary can't be reached.
    """
    servers: list[dict] = []

    if settings.STUN_URLS:
        servers.append({"urls": settings.STUN_URLS})

    primary_login = (settings.TURN_PRIMARY_USERNAME, settings.TURN_PRIMARY_PASSWORD)
    if settings.TURN_PRIMARY_URLS and all(primary_login):
        servers.append(
            {
                "urls": settings.TURN_PRIMARY_URLS,
                "username": primary_login[0],
                "credential": primary_login[1],
            }
        )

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
