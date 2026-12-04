"""Phase 1 security checks. Need TEST_DATABASE_URL."""

from datetime import timedelta
from uuid import uuid4

import jwt
import psycopg
import pytest
from starlette.websockets import WebSocketDisconnect

from app.core.config import settings
from app.core.time import utcnow
from app.websocket.events import CLOSE_MESSAGE_TOO_BIG, CLOSE_UNAUTHORIZED
from tests.conftest import requires_db, sync_db_url

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]

PASSWORD = "correct-horse-battery"


def new_user(client) -> dict:
    """Register + log in. Returns user fields plus tokens and auth headers."""
    tag = uuid4().hex[:10]
    email = f"sec_{tag}@example.com"
    user = client.post(
        "/auth/register",
        json={"email": email, "username": f"sec_{tag}", "password": PASSWORD},
    )
    assert user.status_code == 201, user.text
    tokens = client.post("/auth/login", json={"email": email, "password": PASSWORD}).json()
    return {
        **user.json(),
        **tokens,
        "headers": {"Authorization": f"Bearer {tokens['access_token']}"},
    }


def start_chat(client, a: dict, b: dict) -> str:
    response = client.post("/conversations/", json={"user_id": b["id"]}, headers=a["headers"])
    assert response.status_code == 201
    return response.json()["id"]


# --- tokens -----------------------------------------------------------------


def test_refresh_token_cannot_be_used_as_access_token(client):
    user = new_user(client)
    headers = {"Authorization": f"Bearer {user['refresh_token']}"}
    assert client.get("/users/me", headers=headers).status_code == 401


def test_access_token_cannot_be_used_to_refresh(client):
    user = new_user(client)
    response = client.post("/auth/refresh", json={"refresh_token": user["access_token"]})
    assert response.status_code == 401


def test_expired_access_token_is_rejected(client):
    user = new_user(client)
    expired = jwt.encode(
        {"sub": user["id"], "type": "access", "exp": utcnow() - timedelta(minutes=1)},
        settings.SECRET_KEY,
        algorithm=settings.ALGORITHM,
    )
    response = client.get("/users/me", headers={"Authorization": f"Bearer {expired}"})
    assert response.status_code == 401
    assert response.json()["detail"] == "Token expired"


def test_token_signed_with_another_key_is_rejected(client):
    user = new_user(client)
    forged = jwt.encode(
        {"sub": user["id"], "type": "access", "exp": utcnow() + timedelta(minutes=5)},
        "attacker-key-attacker-key-attacker-key",
        algorithm="HS256",
    )
    response = client.get("/users/me", headers={"Authorization": f"Bearer {forged}"})
    assert response.status_code == 401


def test_two_logins_get_different_refresh_tokens(client):
    user = new_user(client)
    again = client.post("/auth/login", json={"email": user["email"], "password": PASSWORD})
    assert again.status_code == 200
    assert again.json()["refresh_token"] != user["refresh_token"]


def test_refresh_rotates_tokens(client):
    user = new_user(client)
    response = client.post("/auth/refresh", json={"refresh_token": user["refresh_token"]})
    assert response.status_code == 200
    fresh = response.json()
    assert fresh["refresh_token"] != user["refresh_token"]
    me = client.get("/users/me", headers={"Authorization": f"Bearer {fresh['access_token']}"})
    assert me.json()["id"] == user["id"]


def test_reused_refresh_token_revokes_the_whole_session(client):
    user = new_user(client)
    first = client.post("/auth/refresh", json={"refresh_token": user["refresh_token"]}).json()

    # The old token comes back (as if stolen): rejected...
    reuse = client.post("/auth/refresh", json={"refresh_token": user["refresh_token"]})
    assert reuse.status_code == 401

    # ...and the newer token from the same login stops working too.
    after = client.post("/auth/refresh", json={"refresh_token": first["refresh_token"]})
    assert after.status_code == 401


def test_logout_ends_the_session(client):
    user = new_user(client)
    assert client.post("/auth/logout", json={"refresh_token": user["refresh_token"]}).status_code == 204
    response = client.post("/auth/refresh", json={"refresh_token": user["refresh_token"]})
    assert response.status_code == 401


def test_logout_with_unknown_token_reveals_nothing(client):
    assert client.post("/auth/logout", json={"refresh_token": "nope"}).status_code == 204


def test_disabled_account_is_locked_out(client):
    user = new_user(client)
    with psycopg.connect(sync_db_url()) as db:
        db.execute("UPDATE users SET is_active = false WHERE id = %s", (user["id"],))

    assert client.get("/users/me", headers=user["headers"]).status_code == 401
    login = client.post("/auth/login", json={"email": user["email"], "password": PASSWORD})
    assert login.status_code == 401
    refresh = client.post("/auth/refresh", json={"refresh_token": user["refresh_token"]})
    assert refresh.status_code == 401


def test_login_email_is_case_insensitive(client):
    user = new_user(client)
    response = client.post("/auth/login", json={"email": user["email"].upper(), "password": PASSWORD})
    assert response.status_code == 200


# --- rate limits ------------------------------------------------------------


def test_login_lockout_after_repeated_failures(client):
    user = new_user(client)
    for _ in range(5):
        bad = client.post("/auth/login", json={"email": user["email"], "password": "wrong-pass"})
        assert bad.status_code == 401

    # Locked now, even with the right password.
    locked = client.post("/auth/login", json={"email": user["email"], "password": PASSWORD})
    assert locked.status_code == 429
    assert int(locked.headers["Retry-After"]) > 0


def test_register_is_rate_limited(client):
    statuses = []
    for _ in range(11):
        tag = uuid4().hex[:10]
        statuses.append(
            client.post(
                "/auth/register",
                json={"email": f"rl_{tag}@example.com", "username": f"rl_{tag}", "password": PASSWORD},
            ).status_code
        )
    assert statuses[:10] == [201] * 10
    assert statuses[10] == 429


# --- input limits -----------------------------------------------------------


def test_message_content_limits(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = start_chat(client, alice, bob)

    for content in ("", "   ", "x" * 4001):
        response = client.post(
            "/messages/",
            json={"conversation_id": conversation_id, "content": content},
            headers=alice["headers"],
        )
        assert response.status_code == 422, content[:10]

    ok = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "x" * 4000},
        headers=alice["headers"],
    )
    assert ok.status_code == 201


def test_username_must_be_simple(client):
    response = client.post(
        "/auth/register",
        json={"email": f"u_{uuid4().hex[:8]}@example.com", "username": "<script>", "password": PASSWORD},
    )
    assert response.status_code == 422


# --- conversations ----------------------------------------------------------


def test_conversation_with_unknown_user_is_404(client):
    alice = new_user(client)
    response = client.post("/conversations/", json={"user_id": str(uuid4())}, headers=alice["headers"])
    assert response.status_code == 404


def test_conversation_participants_are_stored_in_order(client):
    alice, bob = new_user(client), new_user(client)
    conversation = client.post(
        "/conversations/", json={"user_id": bob["id"]}, headers=alice["headers"]
    ).json()
    assert conversation["participant_1_id"] < conversation["participant_2_id"]


def test_database_blocks_duplicate_conversations(client):
    alice, bob = new_user(client), new_user(client)
    start_chat(client, alice, bob)
    first, second = sorted([alice["id"], bob["id"]])
    with psycopg.connect(sync_db_url()) as db:
        with pytest.raises(psycopg.errors.UniqueViolation):
            db.execute(
                "INSERT INTO conversations VALUES (%s, %s, %s, now(), now())",
                (str(uuid4()), first, second),
            )


# --- read receipts ----------------------------------------------------------


def test_only_the_recipient_can_mark_a_message_read(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    conversation_id = start_chat(client, alice, bob)
    message = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "hello"},
        headers=alice["headers"],
    ).json()
    url = f"/messages/{message['id']}/read"

    assert client.patch(url, headers=eve["headers"]).status_code == 404
    assert client.patch(url, headers=alice["headers"]).status_code == 403
    assert client.patch(url, headers=bob["headers"]).status_code == 204

    messages = client.get(f"/messages/{conversation_id}", headers=bob["headers"]).json()
    assert messages[0]["is_read"] is True


# --- websocket --------------------------------------------------------------


def test_websocket_relay_with_header_auth(client):
    alice, bob = new_user(client), new_user(client)
    invite = {"to": bob["id"], "type": "call", "payload": {"video": False}}

    with client.websocket_connect("/ws", headers=alice["headers"]) as ws_alice:
        assert ws_alice.receive_json()["payload"]["user_id"] == alice["id"]
        with client.websocket_connect("/ws", headers=bob["headers"]) as ws_bob:
            ws_bob.receive_json()
            ws_alice.send_json(invite)
            relayed = ws_bob.receive_json()

    assert relayed["from"] == alice["id"] and relayed["type"] == "call"
    assert relayed["payload"]["video"] is False and "call_id" in relayed["payload"]


def test_websocket_auth_with_first_frame(client):
    alice = new_user(client)
    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "auth", "token": alice["access_token"]})
        hello = ws.receive_json()
    assert hello == {"from": "server", "type": "connected", "payload": {"user_id": alice["id"]}}


def test_websocket_sender_cannot_be_spoofed(client):
    """The relay always uses the authenticated ID as "from"."""
    alice, bob = new_user(client), new_user(client)
    with client.websocket_connect("/ws", headers=alice["headers"]) as ws_alice:
        ws_alice.receive_json()
        with client.websocket_connect("/ws", headers=bob["headers"]) as ws_bob:
            ws_bob.receive_json()
            ws_alice.send_json(
                {"to": bob["id"], "from": "someone-else", "type": "call", "payload": {}}
            )
            assert ws_bob.receive_json()["from"] == alice["id"]


def test_websocket_refresh_token_is_rejected(client):
    alice = new_user(client)
    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "auth", "token": alice["refresh_token"]})
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_json()
    assert closed.value.code == CLOSE_UNAUTHORIZED


def test_websocket_survives_bad_json_and_closes_on_huge_frames(client):
    alice, bob = new_user(client), new_user(client)
    with client.websocket_connect("/ws", headers=alice["headers"]) as ws_alice:
        ws_alice.receive_json()
        with client.websocket_connect("/ws", headers=bob["headers"]) as ws_bob:
            ws_bob.receive_json()

            # Bad JSON is ignored; the connection keeps working.
            ws_alice.send_text("{not json")
            ws_alice.send_json({"to": bob["id"], "type": "call", "payload": {}})
            assert ws_bob.receive_json()["type"] == "call"

            ws_alice.send_text("x" * (settings.WS_MAX_MESSAGE_BYTES + 1))
            with pytest.raises(WebSocketDisconnect) as closed:
                ws_alice.receive_json()
    assert closed.value.code == CLOSE_MESSAGE_TOO_BIG
