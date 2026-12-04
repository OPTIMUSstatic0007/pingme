from pathlib import Path

from pydantic import field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# backend/.env, resolved from this file so the server starts from any folder.
ENV_FILE = Path(__file__).resolve().parents[2] / ".env"

PLACEHOLDER_SECRETS = {"replace-with-a-long-random-string", "changeme", "secret"}


class Settings(BaseSettings):
    APP_NAME: str = "PingMe"
    APP_VERSION: str = "0.1.0"

    DATABASE_URL: str

    SECRET_KEY: str
    ALGORITHM: str = "HS256"

    ACCESS_TOKEN_EXPIRE_MINUTES: int = 15
    REFRESH_TOKEN_EXPIRE_DAYS: int = 30

    LOG_LEVEL: str = "INFO"

    # Browser origins allowed to call the API (JSON list). The mobile app does
    # not need CORS, so this stays empty unless a web client is added.
    CORS_ORIGINS: list[str] = []

    # Read the client IP from CF-Connecting-IP / X-Forwarded-For. Turn on only
    # when the API is reachable solely through Cloudflare Tunnel or a proxy,
    # otherwise clients could fake their IP to dodge rate limits.
    TRUST_PROXY_HEADERS: bool = False

    RATE_LIMIT_ENABLED: bool = True

    # Development only: keeps the old unauthenticated /ws/{user_id} route so the
    # call test screen works before the app has a login screen. Never enable
    # this on a server reachable from the internet.
    ALLOW_INSECURE_DEV_WS: bool = False

    WS_MAX_MESSAGE_BYTES: int = 64 * 1024

    # Photos and PDFs sent in chats. Files are kept on disk (not in the
    # database, so backups stay small) and deleted after MEDIA_RETENTION_HOURS;
    # by then both phones have their own copy. Empty MEDIA_DIR = backend/media.
    MEDIA_DIR: str = ""
    MEDIA_RETENTION_HOURS: int = 48
    MEDIA_MAX_BYTES: int = 16 * 1024 * 1024

    # Calls
    # Unanswered calls become "missed" after this many seconds.
    CALL_RING_TIMEOUT_SECONDS: int = 45

    # ICE servers handed to the app by GET /calls/ice-servers (JSON lists).
    STUN_URLS: list[str] = ["stun:stun.l.google.com:19302"]
    TURN_URLS: list[str] = []
    # Option 1, own coturn (use-auth-secret): the same secret as coturn's
    # static-auth-secret. The backend then hands out short-lived credentials.
    TURN_SECRET: str = ""
    # Option 2, hosted free TURN (Metered, ExpressTURN): their static login.
    TURN_USERNAME: str = ""
    TURN_PASSWORD: str = ""
    TURN_CREDENTIAL_TTL_SECONDS: int = 12 * 60 * 60
    # Primary TURN with a big free allowance (ExpressTURN free: 1,000 GB a
    # month, port 3478). Listed first, so phones use it and the TURN above
    # (Metered, 500 MB a month but on ports 80/443) is the backup for
    # networks that block 3478.
    TURN_PRIMARY_URLS: list[str] = []
    TURN_PRIMARY_USERNAME: str = ""
    TURN_PRIMARY_PASSWORD: str = ""

    # Push notifications (Firebase Cloud Messaging). Path to the Firebase
    # service-account JSON. Keep that file outside the repo. Empty = push off.
    FIREBASE_CREDENTIALS_FILE: str = ""

    # Google sign-in: OAuth client IDs whose ID tokens we accept (JSON list).
    # Use the "Web client" ID from google-services.json (client_type 3); the
    # app passes it as serverClientId. Empty = Google sign-in off.
    GOOGLE_CLIENT_IDS: list[str] = []

    model_config = SettingsConfigDict(
        env_file=ENV_FILE,
        extra="ignore",
    )

    @field_validator("SECRET_KEY")
    @classmethod
    def secret_key_is_strong(cls, value: str) -> str:
        if value.strip().lower() in PLACEHOLDER_SECRETS or len(value) < 32:
            raise ValueError(
                "SECRET_KEY must be a random string of at least 32 characters. "
                'Generate one with: python -c "import secrets; print(secrets.token_urlsafe(64))"'
            )
        return value


settings = Settings()
