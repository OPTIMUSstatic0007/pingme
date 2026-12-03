"""Verify Google ID tokens from the app's "Continue with Google" button."""

import asyncio

from app.core.config import settings

GOOGLE_ISSUERS = {"accounts.google.com", "https://accounts.google.com"}


class GoogleTokenError(Exception):
    pass


def _verify_sync(token: str) -> dict:
    from google.auth.transport.requests import Request
    from google.oauth2 import id_token

    # Checks the signature against Google's public keys and the expiry.
    claims = id_token.verify_oauth2_token(token, Request(), audience=None)
    if claims.get("iss") not in GOOGLE_ISSUERS:
        raise GoogleTokenError("Wrong issuer")
    if claims.get("aud") not in settings.GOOGLE_CLIENT_IDS:
        raise GoogleTokenError("Token was not issued for PingMe")
    if not claims.get("email") or not claims.get("email_verified"):
        raise GoogleTokenError("Google account email is not verified")
    return claims


async def verify_google_id_token(token: str) -> dict:
    """Return the token's claims (sub, email, name, ...) or raise GoogleTokenError."""
    if not settings.GOOGLE_CLIENT_IDS:
        raise GoogleTokenError("Google sign-in is not configured")
    try:
        # google-auth fetches Google's keys over the network; keep it off the loop.
        return await asyncio.to_thread(_verify_sync, token)
    except GoogleTokenError:
        raise
    except Exception as e:
        raise GoogleTokenError(f"Invalid Google token ({type(e).__name__})")
