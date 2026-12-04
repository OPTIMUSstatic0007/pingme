"""Google sign-in (POST /auth/google) and PATCH /users/me."""

from uuid import uuid4

import pytest

from app.core.config import settings
from app.services import auth_service
from app.services.google_auth import GoogleTokenError
from tests.conftest import requires_db
from tests.helpers import PASSWORD, new_user

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]

WEB_CLIENT_ID = "1234-web.apps.googleusercontent.com"


@pytest.fixture
def google(monkeypatch):
    """Fake Google: maps an ID token string to the claims it would carry."""
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_IDS", [WEB_CLIENT_ID])
    tokens: dict[str, dict] = {}

    async def fake_verify(token: str) -> dict:
        if token not in tokens:
            raise GoogleTokenError("Invalid Google token (ValueError)")
        return tokens[token]

    monkeypatch.setattr(auth_service, "verify_google_id_token", fake_verify)

    def issue(email: str | None = None, name: str = "Test Person", sub: str | None = None) -> str:
        token = f"google-id-token-{uuid4().hex}"
        tokens[token] = {
            "sub": sub or uuid4().hex,
            "email": email or f"g_{uuid4().hex[:8]}@gmail.com",
            "email_verified": True,
            "name": name,
        }
        return token

    return issue


def sign_in(client, id_token: str):
    return client.post("/auth/google", json={"id_token": id_token})


def me(client, tokens: dict) -> dict:
    return client.get(
        "/users/me", headers={"Authorization": f"Bearer {tokens['access_token']}"}
    ).json()


def test_google_sign_in_is_off_until_configured(client, monkeypatch):
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_IDS", [])
    assert sign_in(client, "anything").status_code == 503


def test_first_google_sign_in_creates_an_account(client, google):
    tag = uuid4().hex[:6]
    token = google(email=f"Aditya.Test{tag}@Gmail.com", name="Aditya Test")
    response = sign_in(client, token)
    assert response.status_code == 200
    tokens = response.json()
    assert tokens["is_new_user"] is True

    profile = me(client, tokens)
    assert profile["email"] == f"aditya.test{tag}@gmail.com"
    assert profile["username"] == f"aditya.test{tag}"
    assert profile["display_name"] == "Aditya Test"
    assert profile["is_verified"] is True


def test_second_google_sign_in_returns_the_same_account(client, google):
    sub = uuid4().hex
    first = sign_in(client, google(sub=sub)).json()
    second = sign_in(client, google(sub=sub)).json()
    assert second["is_new_user"] is False
    assert me(client, first)["id"] == me(client, second)["id"]


def test_google_links_to_an_existing_password_account(client, google):
    existing = new_user(client)
    tokens = sign_in(client, google(email=existing["email"])).json()
    assert tokens["is_new_user"] is False
    assert me(client, tokens)["id"] == existing["id"]

    # The password still works too.
    login = client.post("/auth/login", json={"email": existing["email"], "password": PASSWORD})
    assert login.status_code == 200


def test_invalid_google_token_is_rejected(client, google):
    assert sign_in(client, "forged-token").status_code == 401


def test_google_only_account_cannot_log_in_with_a_password(client, google):
    email = f"g_{uuid4().hex[:8]}@gmail.com"
    sign_in(client, google(email=email))
    response = client.post("/auth/login", json={"email": email, "password": "anything-at-all"})
    assert response.status_code == 401


def test_usernames_from_the_same_email_name_do_not_clash(client, google):
    name = f"same{uuid4().hex[:6]}"
    a = sign_in(client, google(email=f"{name}@gmail.com")).json()
    b = sign_in(client, google(email=f"{name}@outlook.com")).json()
    assert me(client, a)["username"] != me(client, b)["username"]


def test_disabled_google_account_is_refused(client, google):
    import psycopg

    from tests.conftest import sync_db_url

    sub = uuid4().hex
    tokens = sign_in(client, google(sub=sub)).json()
    with psycopg.connect(sync_db_url()) as db:
        db.execute("UPDATE users SET is_active = false WHERE id = %s", (me(client, tokens)["id"],))
    assert sign_in(client, google(sub=sub)).status_code == 401


def test_google_tokens_work_everywhere(client, google):
    """Google sign-in gives normal PingMe tokens: refresh and /ws work."""
    tokens = sign_in(client, google()).json()
    refreshed = client.post("/auth/refresh", json={"refresh_token": tokens["refresh_token"]})
    assert refreshed.status_code == 200
    headers = {"Authorization": f"Bearer {refreshed.json()['access_token']}"}
    with client.websocket_connect("/ws", headers=headers) as ws:
        assert ws.receive_json()["type"] == "connected"


# --- PATCH /users/me --------------------------------------------------------


def test_change_username_and_display_name(client):
    user = new_user(client)
    new_name = f"picked_{uuid4().hex[:6]}"
    response = client.patch(
        "/users/me", json={"username": new_name, "display_name": "Picked Name"}, headers=user["headers"]
    )
    assert response.status_code == 200
    assert response.json()["username"] == new_name
    assert response.json()["display_name"] == "Picked Name"


def test_username_must_be_free_and_valid(client):
    alice, bob = new_user(client), new_user(client)
    taken = client.patch("/users/me", json={"username": bob["username"]}, headers=alice["headers"])
    assert taken.status_code == 409
    invalid = client.patch("/users/me", json={"username": "no spaces!"}, headers=alice["headers"])
    assert invalid.status_code == 422


# --- GET /users/lookup ------------------------------------------------------


def test_lookup_by_username_hides_email(client):
    alice, bob = new_user(client), new_user(client)
    response = client.get("/users/lookup", params={"username": bob["username"]}, headers=alice["headers"])
    assert response.status_code == 200
    assert response.json() == {"id": bob["id"], "username": bob["username"], "display_name": None, "about": None, "avatar_url": None, "identity_key": None}


def test_lookup_unknown_username_and_needs_login(client):
    alice = new_user(client)
    missing = client.get("/users/lookup", params={"username": "nobody_here_x"}, headers=alice["headers"])
    assert missing.status_code == 404
    assert client.get("/users/lookup", params={"username": "anyone"}).status_code == 401

