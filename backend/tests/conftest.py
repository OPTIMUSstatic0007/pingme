"""
Test setup.

Smoke tests need no database. API tests run only when TEST_DATABASE_URL
points at an empty, disposable database, for example:

    TEST_DATABASE_URL=postgresql+psycopg://user:pass@localhost:5432/pingme_test

Never point it at your real development database.
"""

import asyncio
import os
import sys
import tempfile
from pathlib import Path

import pytest

BACKEND_DIR = Path(__file__).resolve().parents[1]

if sys.platform == "win32":
    # Async psycopg cannot use the default Windows Proactor loop.
    asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())

TEST_DATABASE_URL = os.getenv("TEST_DATABASE_URL")

# Environment variables override backend/.env, so tests never use the dev DB.
os.environ["DATABASE_URL"] = (
    TEST_DATABASE_URL or "postgresql+psycopg://unused:unused@localhost:1/unused"
)
os.environ["SECRET_KEY"] = "test-secret-key-only-for-pytest-0123456789abcdef"
os.environ["ALGORITHM"] = "HS256"
os.environ["RATE_LIMIT_ENABLED"] = "true"
os.environ["ALLOW_INSECURE_DEV_WS"] = "false"
# Never send real pushes from tests; tests that need push install a fake.
os.environ["FIREBASE_CREDENTIALS_FILE"] = ""
# Uploaded photos and PDFs go to a throwaway folder.
os.environ["MEDIA_DIR"] = tempfile.mkdtemp(prefix="pingme-media-")

requires_db = pytest.mark.skipif(
    TEST_DATABASE_URL is None,
    reason="set TEST_DATABASE_URL to run database tests",
)


@pytest.fixture(autouse=True)
def reset_rate_limits():
    from app.core.rate_limit import limiter, login_lockout

    limiter.reset()
    login_lockout.reset()
    yield


@pytest.fixture(autouse=True)
def reset_call_tracker(client):
    from app.websocket.router import call_tracker

    client.portal.call(call_tracker.reset)
    yield
    client.portal.call(call_tracker.reset)


def sync_db_url() -> str:
    """Plain psycopg URL for tests that poke the database directly."""
    return TEST_DATABASE_URL.replace("postgresql+psycopg://", "postgresql://")


@pytest.fixture(scope="session")
def migrated_db():
    """Apply Alembic migrations to the test database once per session."""
    from alembic import command
    from alembic.config import Config

    config = Config(str(BACKEND_DIR / "alembic.ini"))
    config.set_main_option("script_location", str(BACKEND_DIR / "alembic"))
    command.upgrade(config, "head")


@pytest.fixture(scope="session")
def client():
    from fastapi.testclient import TestClient

    from app.main import app

    with TestClient(app) as test_client:
        yield test_client
