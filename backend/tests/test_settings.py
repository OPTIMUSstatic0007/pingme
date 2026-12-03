"""Settings, blocking, read receipts, sign out everywhere, delete account."""

import pytest

from app.services import push_service
from tests.conftest import requires_db
from tests.helpers import PASSWORD, new_user
from tests.test_calls import online
from tests.test_calls import send as signal
from tests.test_push import FakePush, wait_for

pytestmark = requires_db

JPEG = bytes.fromhex("ffd8ffe000104a464946") + b"\0" * 200


@pytest.fixture
def fake_push():
    fake = FakePush()
    push_service.set_push_sender(fake)
    yield fake
    push_service.set_push_sender(None)


def chat(client, a, b) -> str:
    return client.post("/conversations/", json={"user_id": b["id"]}, headers=a["headers"]).json()["id"]


def say(client, user, conversation_id, text):
    return client.post(
        "/messages/", json={"conversation_id": conversation_id, "content": text}, headers=user["headers"]
    )


# --- settings ---------------------------------------------------------------


def test_settings_default_on_and_can_change(client):
    alice = new_user(client)
    me = client.get("/users/me", headers=alice["headers"]).json()
    assert me["read_receipts"] is True
    assert me["photo_visibility"] == "everyone"
    assert me["notify_messages"] is True

    r = client.patch(
        "/users/me",
        json={"read_receipts": False, "photo_visibility": "nobody", "notify_messages": False},
        headers=alice["headers"],
    )
    assert r.status_code == 200
    assert (r.json()["read_receipts"], r.json()["photo_visibility"], r.json()["notify_messages"]) == (
        False,
        "nobody",
        False,
    )
    assert client.patch(
        "/users/me", json={"photo_visibility": "friends"}, headers=alice["headers"]
    ).status_code == 422


def test_settings_are_private(client):
    alice, bob = new_user(client), new_user(client)
    chat(client, alice, bob)
    [row] = client.get("/conversations/", headers=bob["headers"]).json()
    assert "read_receipts" not in row["other_user"]
    assert "notify_messages" not in row["other_user"]
    assert "photo_visibility" not in row["other_user"]


def test_hidden_photo(client):
    alice, bob = new_user(client), new_user(client)
    url = client.put("/users/me/avatar", content=JPEG, headers=alice["headers"]).json()["avatar_url"]
    chat(client, alice, bob)
    client.patch("/users/me", json={"photo_visibility": "nobody"}, headers=alice["headers"])

    [row] = client.get("/conversations/", headers=bob["headers"]).json()
    assert row["other_user"]["avatar_url"] is None
    assert client.get(url, headers=bob["headers"]).status_code == 404
    # You still see your own photo.
    assert client.get("/users/me", headers=alice["headers"]).json()["avatar_url"] == url
    assert client.get(url, headers=alice["headers"]).status_code == 200


def test_message_notifications_off(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    conversation = chat(client, alice, bob)
    client.patch("/users/me", json={"notify_messages": False}, headers=bob["headers"])
    assert say(client, alice, conversation, "hello").status_code == 201
    assert fake_push.of_type("new_message") == []

    client.patch("/users/me", json={"notify_messages": True}, headers=bob["headers"])
    say(client, alice, conversation, "hello again")
    assert wait_for(lambda: fake_push.of_type("new_message"))


# --- read receipts ------------------------------------------------------------


def _read_state(client, sender, conversation):
    [message] = client.get(f"/messages/{conversation}", headers=sender["headers"]).json()
    return message["read_at"], message["is_read"]


def test_read_receipts_both_ways(client):
    alice, bob = new_user(client), new_user(client)
    conversation = chat(client, alice, bob)
    message_id = say(client, alice, conversation, "did you see this?").json()["id"]
    client.patch(f"/messages/{message_id}/read", headers=bob["headers"])

    read_at, is_read = _read_state(client, alice, conversation)
    assert read_at is not None and is_read

    # Bob turns receipts off: Alice no longer sees that he read it.
    client.patch("/users/me", json={"read_receipts": False}, headers=bob["headers"])
    assert _read_state(client, alice, conversation) == (None, False)
    [row] = client.get("/conversations/", headers=alice["headers"]).json()
    assert row["last_message"]["read_at"] is None

    # Bob on again, Alice off: she doesn't see his receipts either.
    client.patch("/users/me", json={"read_receipts": True}, headers=bob["headers"])
    client.patch("/users/me", json={"read_receipts": False}, headers=alice["headers"])
    assert _read_state(client, alice, conversation) == (None, False)


def test_no_live_read_event_when_receipts_off(client):
    alice, bob = new_user(client), new_user(client)
    conversation = chat(client, alice, bob)
    client.patch("/users/me", json={"read_receipts": False}, headers=bob["headers"])
    message_id = say(client, alice, conversation, "hi").json()["id"]
    with online(client, alice) as (ws_a,):
        client.patch(f"/messages/{message_id}/read", headers=bob["headers"])
        # The next thing Alice gets is her own typing echo test frame, not chat.read.
        ws_a.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation, "typing": True}})
        ws_a.send_json({"type": "chat.send", "payload": {"conversation_id": conversation, "client_id": "x1",
                                                          "content": "probe"}})
        assert ws_a.receive_json()["type"] == "chat.sent"


# --- blocking ---------------------------------------------------------------


def test_block_stops_messages_both_ways_and_unblock_restores(client):
    alice, bob = new_user(client), new_user(client)
    conversation = chat(client, alice, bob)

    assert client.put(f"/users/{bob['id']}/block", headers=alice["headers"]).status_code == 204
    blocked = client.get("/users/me/blocked", headers=alice["headers"]).json()
    assert [u["id"] for u in blocked] == [bob["id"]]

    from_bob = say(client, bob, conversation, "hey?")
    assert from_bob.status_code == 403 and from_bob.json()["detail"] == "Message not delivered"
    from_alice = say(client, alice, conversation, "hi")
    assert from_alice.status_code == 403 and "Unblock" in from_alice.json()["detail"]

    # Bob can no longer find Alice or start a chat with her.
    assert client.get("/users/lookup", params={"username": alice["username"]},
                      headers=bob["headers"]).status_code == 404
    assert client.post("/conversations/", json={"user_id": alice["id"]},
                       headers=bob["headers"]).status_code == 404

    assert client.delete(f"/users/{bob['id']}/block", headers=alice["headers"]).status_code == 204
    assert client.get("/users/me/blocked", headers=alice["headers"]).json() == []
    assert say(client, bob, conversation, "hey!").status_code == 201


def test_block_is_idempotent_and_not_yourself(client):
    alice, bob = new_user(client), new_user(client)
    assert client.put(f"/users/{bob['id']}/block", headers=alice["headers"]).status_code == 204
    assert client.put(f"/users/{bob['id']}/block", headers=alice["headers"]).status_code == 204
    assert len(client.get("/users/me/blocked", headers=alice["headers"]).json()) == 1
    assert client.put(f"/users/{alice['id']}/block", headers=alice["headers"]).status_code == 400


def test_blocked_caller_gets_unavailable(client):
    alice, bob = new_user(client), new_user(client)
    client.put(f"/users/{alice['id']}/block", headers=bob["headers"])
    with online(client, alice, bob) as (ws_a, ws_b):
        signal(ws_a, bob, "call")
        reply = ws_a.receive_json()
        assert reply["type"] == "reject" and reply["payload"]["reason"] == "unavailable"


# --- sign out everywhere ----------------------------------------------------


def test_sign_out_everywhere(client):
    alice = new_user(client)
    second_phone = client.post("/auth/login", json={"email": alice["email"], "password": PASSWORD}).json()
    client.post("/devices/", json={"token": "fcm-phone-1"}, headers=alice["headers"])

    assert client.post("/auth/logout-all", headers=alice["headers"]).status_code == 204

    for tokens in (alice, second_phone):
        r = client.post("/auth/refresh", json={"refresh_token": tokens["refresh_token"]})
        assert r.status_code == 401
    # Signing in again works.
    assert client.post("/auth/login", json={"email": alice["email"], "password": PASSWORD}).status_code == 200


# --- delete account ----------------------------------------------------------


def test_delete_account(client):
    alice, bob = new_user(client), new_user(client)
    conversation = chat(client, alice, bob)
    say(client, alice, conversation, "bye")

    wrong = client.request("DELETE", "/users/me", json={"confirm_username": "nope"}, headers=alice["headers"])
    assert wrong.status_code == 400

    r = client.request("DELETE", "/users/me", json={"confirm_username": alice["username"]},
                       headers=alice["headers"])
    assert r.status_code == 204

    assert client.get("/users/me", headers=alice["headers"]).status_code == 401
    assert client.post("/auth/login", json={"email": alice["email"], "password": PASSWORD}).status_code == 401
    assert client.get("/conversations/", headers=bob["headers"]).json() == []
    assert client.get("/users/lookup", params={"username": alice["username"]},
                      headers=bob["headers"]).status_code == 404
