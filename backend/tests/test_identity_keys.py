"""Phase 10A: identity keys and message signatures.

The server only stores public keys and relays signatures; checking them is
the phones' job. These tests cover storing, sharing and relaying.
"""

import base64

import pytest
from tests.conftest import requires_db
from tests.helpers import new_user
from tests.test_chat import chat_between, history, online

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]

KEY_A = base64.b64encode(bytes(range(32))).decode()
KEY_B = base64.b64encode(bytes(range(1, 33))).decode()
SIGNATURE = base64.b64encode(bytes(range(64))).decode()


def set_key(client, user, key):
    return client.put("/users/me/identity-key", json={"public_key": key}, headers=user["headers"])


# --- publishing a key ----------------------------------------------------------


def test_new_user_has_no_identity_key(client):
    alice = new_user(client)
    assert client.get("/users/me", headers=alice["headers"]).json()["identity_key"] is None


def test_publish_and_replace_identity_key(client):
    alice = new_user(client)
    r = set_key(client, alice, KEY_A)
    assert r.status_code == 200, r.text
    assert r.json()["identity_key"] == KEY_A

    r = set_key(client, alice, KEY_B)  # new phone / reinstall
    assert r.json()["identity_key"] == KEY_B
    assert client.get("/users/me", headers=alice["headers"]).json()["identity_key"] == KEY_B


@pytest.mark.parametrize(
    "bad",
    [
        "not base64!!",
        base64.b64encode(bytes(31)).decode(),  # too short
        base64.b64encode(bytes(33)).decode(),  # too long
        "",
    ],
)
def test_rejects_keys_of_the_wrong_shape(client, bad):
    alice = new_user(client)
    assert set_key(client, alice, bad).status_code == 422


def test_publishing_a_key_needs_sign_in(client):
    assert client.put("/users/me/identity-key", json={"public_key": KEY_A}).status_code == 401


# --- others can see it -----------------------------------------------------------


def test_contacts_see_the_key_in_the_chat_list_and_lookup(client):
    alice, bob = new_user(client), new_user(client)
    set_key(client, bob, KEY_B)
    chat_between(client, alice, bob)

    chats = client.get("/conversations/", headers=alice["headers"]).json()
    assert chats[0]["other_user"]["identity_key"] == KEY_B

    found = client.get(
        "/users/lookup", params={"username": bob["username"]}, headers=alice["headers"]
    ).json()
    assert found["identity_key"] == KEY_B


# --- signatures on messages ------------------------------------------------------


def test_signature_is_stored_and_returned_over_rest(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    r = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "signed hi", "signature": SIGNATURE},
        headers=alice["headers"],
    )
    assert r.status_code == 201, r.text
    assert r.json()["signature"] == SIGNATURE
    assert history(client, bob, conversation_id)[-1]["signature"] == SIGNATURE


def test_unsigned_messages_still_work(client):
    """Phones on an older app version send no signature."""
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    r = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "old app"},
        headers=alice["headers"],
    )
    assert r.status_code == 201
    assert r.json()["signature"] is None


def test_rejects_a_badly_shaped_signature_over_rest(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    r = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "x", "signature": "abc"},
        headers=alice["headers"],
    )
    assert r.status_code == 422


def test_signature_is_relayed_over_ws(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, alice, bob) as (ws_a, ws_b):
        ws_a.send_json(
            {
                "type": "chat.send",
                "payload": {
                    "conversation_id": conversation_id,
                    "client_id": "s1",
                    "content": "signed over ws",
                    "signature": SIGNATURE,
                },
            }
        )
        sent = ws_a.receive_json()
        assert sent["type"] == "chat.sent"
        assert sent["payload"]["message"]["signature"] == SIGNATURE
        incoming = ws_b.receive_json()
        assert incoming["type"] == "chat.message"
        assert incoming["payload"]["message"]["signature"] == SIGNATURE


def test_bad_signature_over_ws_is_refused_with_chat_error(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, alice, bob) as (ws_a, _ws_b):
        ws_a.send_json(
            {
                "type": "chat.send",
                "payload": {
                    "conversation_id": conversation_id,
                    "client_id": "s2",
                    "content": "x",
                    "signature": "not-a-signature",
                },
            }
        )
        error = ws_a.receive_json()
        assert error["type"] == "chat.error"
        assert error["payload"]["client_id"] == "s2"
    assert history(client, bob, conversation_id) == []


def test_delete_for_everyone_removes_the_signature(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    sent = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "oops", "signature": SIGNATURE},
        headers=alice["headers"],
    ).json()
    r = client.delete(
        f"/messages/{sent['id']}", params={"for_everyone": "true"}, headers=alice["headers"]
    )
    assert r.status_code == 204
    row = history(client, bob, conversation_id)[-1]
    assert row["content"] == ""
    assert row["signature"] is None
