from uuid import uuid4

import pytest

from tests.conftest import requires_db

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]

PASSWORD = "correct-horse-battery"


def register_and_login(client) -> tuple[dict, dict]:
    tag = uuid4().hex[:10]
    email = f"user_{tag}@example.com"
    user = client.post(
        "/auth/register",
        json={"email": email, "username": f"user_{tag}", "password": PASSWORD},
    )
    assert user.status_code == 201, user.text

    tokens = client.post("/auth/login", json={"email": email, "password": PASSWORD})
    assert tokens.status_code == 200, tokens.text
    headers = {"Authorization": f"Bearer {tokens.json()['access_token']}"}
    return user.json(), headers


def test_health_reports_database(client):
    assert client.get("/health").json() == {"status": "healthy", "database": "connected"}


def test_register_rejects_duplicate_email(client):
    user, _ = register_and_login(client)
    again = client.post(
        "/auth/register",
        json={"email": user["email"], "username": f"x_{uuid4().hex[:8]}", "password": PASSWORD},
    )
    assert again.status_code == 400


def test_login_rejects_wrong_password(client):
    user, _ = register_and_login(client)
    response = client.post("/auth/login", json={"email": user["email"], "password": "wrong-pass"})
    assert response.status_code == 401


def test_me_returns_current_user(client):
    user, headers = register_and_login(client)
    me = client.get("/users/me", headers=headers)
    assert me.status_code == 200
    assert me.json()["id"] == user["id"]


def test_conversation_and_messages_flow(client):
    alice, alice_headers = register_and_login(client)
    bob, bob_headers = register_and_login(client)
    _, eve_headers = register_and_login(client)

    created = client.post("/conversations/", json={"user_id": bob["id"]}, headers=alice_headers)
    assert created.status_code == 201
    conversation_id = created.json()["id"]

    # Creating it again from the other side returns the same conversation.
    again = client.post("/conversations/", json={"user_id": alice["id"]}, headers=bob_headers)
    assert again.json()["id"] == conversation_id

    sent = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "hi bob"},
        headers=alice_headers,
    )
    assert sent.status_code == 201

    messages = client.get(f"/messages/{conversation_id}", headers=bob_headers).json()
    assert [m["content"] for m in messages] == ["hi bob"]

    # A user outside the conversation cannot read it.
    assert client.get(f"/messages/{conversation_id}", headers=eve_headers).status_code == 403
    assert client.get(f"/conversations/{conversation_id}", headers=eve_headers).status_code == 403


def test_cannot_start_conversation_with_yourself(client):
    user, headers = register_and_login(client)
    response = client.post("/conversations/", json={"user_id": user["id"]}, headers=headers)
    assert response.status_code == 400
