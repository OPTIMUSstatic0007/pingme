"""Stage 3: replies, delete for me / for everyone, online and last seen."""

from datetime import timedelta

import pytest
from tests.conftest import requires_db
from tests.helpers import new_user
from tests.test_chat import chat_between, history, online

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


def say(client, user, conversation_id, text, reply_to_id=None):
    body = {"conversation_id": conversation_id, "content": text}
    if reply_to_id:
        body["reply_to_id"] = reply_to_id
    r = client.post("/messages/", json=body, headers=user["headers"])
    assert r.status_code == 201, r.text
    return r.json()


def delete(client, user, message_id, for_everyone):
    return client.delete(
        f"/messages/{message_id}",
        params={"for_everyone": str(for_everyone).lower()},
        headers=user["headers"],
    )


# --- replies -----------------------------------------------------------------


def test_reply_over_ws_carries_a_preview_of_the_quoted_message(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    original = say(client, bob, conversation_id, "lunch at 1?")

    with online(client, alice, bob) as (ws_a, ws_b):
        ws_a.send_json(
            {
                "type": "chat.send",
                "payload": {
                    "conversation_id": conversation_id,
                    "client_id": "r1",
                    "content": "yes!",
                    "reply_to_id": original["id"],
                },
            }
        )
        assert ws_a.receive_json()["type"] == "chat.message"  # bob's, pending for alice
        sent = ws_a.receive_json()
        assert sent["type"] == "chat.sent"
        quoted = sent["payload"]["message"]["reply_to"]
        assert quoted["id"] == original["id"]
        assert quoted["content"] == "lunch at 1?"
        assert quoted["sender_id"] == bob["id"]
        assert quoted["deleted_at"] is None

        incoming = ws_b.receive_json()
        assert incoming["type"] == "chat.message"
        assert incoming["payload"]["message"]["reply_to"]["id"] == original["id"]

    rows = history(client, bob, conversation_id)
    assert rows[-1]["reply_to"]["content"] == "lunch at 1?"
    assert rows[0]["reply_to"] is None


def test_long_quotes_are_shortened(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    original = say(client, bob, conversation_id, "x" * 1000)
    reply = say(client, alice, conversation_id, "ok", reply_to_id=original["id"])
    assert len(reply["reply_to"]["content"]) == 200


def test_cannot_reply_to_a_message_from_another_chat(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    with_bob = chat_between(client, alice, bob)
    with_carol = chat_between(client, alice, carol)
    secret = say(client, carol, with_carol, "just between us")

    r = client.post(
        "/messages/",
        json={"conversation_id": with_bob, "content": "hm", "reply_to_id": secret["id"]},
        headers=alice["headers"],
    )
    assert r.status_code == 422

    with online(client, alice) as (ws_a,):
        ws_a.send_json(
            {
                "type": "chat.send",
                "payload": {
                    "conversation_id": with_bob,
                    "client_id": "x1",
                    "content": "hm",
                    "reply_to_id": secret["id"],
                },
            }
        )
        assert ws_a.receive_json()["type"] == "chat.message"  # carol's, pending
        error = ws_a.receive_json()
        assert error["type"] == "chat.error" and error["payload"]["client_id"] == "x1"


# --- delete for everyone -------------------------------------------------------


def test_delete_for_everyone_reaches_the_other_phone_live(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    original = say(client, alice, conversation_id, "oops wrong chat")
    reply = say(client, bob, conversation_id, "what?", reply_to_id=original["id"])

    with online(client, alice, bob) as (ws_a, ws_b):
        ws_a.receive_json()  # bob's reply, pending for alice
        ws_b.receive_json()  # alice's message, pending for bob
        assert delete(client, alice, original["id"], True).status_code == 204
        event = ws_b.receive_json()
        assert event["type"] == "chat.deleted"
        assert event["payload"]["message_id"] == original["id"]
        assert event["payload"]["conversation_id"] == conversation_id
        assert event["payload"]["deleted_at"]

    rows = {m["id"]: m for m in history(client, bob, conversation_id)}
    assert rows[original["id"]]["content"] == ""
    assert rows[original["id"]]["deleted_at"]
    # The reply still points at it, now marked deleted with no text.
    quoted = rows[reply["id"]]["reply_to"]
    assert quoted["id"] == original["id"] and quoted["content"] == "" and quoted["deleted_at"]

    # Deleting again is fine; the chat list shows it as deleted, and it is not unread.
    assert delete(client, alice, original["id"], True).status_code == 204


def test_offline_phone_hears_about_the_deletion_when_it_reconnects(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)

    with online(client, bob) as (ws_b,):
        message = say(client, alice, conversation_id, "delete me")
        assert ws_b.receive_json()["type"] == "chat.message"
        ws_b.send_json({"type": "chat.delivered", "payload": {"message_ids": [message["id"]]}})
        # The ack has no reply; a bad frame's error proves it was handled first.
        ws_b.send_json({"type": "chat.nope", "payload": {}})
        assert ws_b.receive_json()["type"] == "chat.error"
    assert history(client, alice, conversation_id)[0]["delivered_at"]

    assert delete(client, alice, message["id"], True).status_code == 204

    with online(client, bob) as (ws_b,):
        event = ws_b.receive_json()
        assert event["type"] == "chat.deleted" and event["payload"]["message_id"] == message["id"]

    # Told once only.
    with online(client, bob) as (ws_b,):
        ws_b.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation_id, "typing": True}})
        ws_b.send_json({"type": "chat.nope", "payload": {}})
        assert ws_b.receive_json()["type"] == "chat.error"


def test_only_the_sender_can_delete_for_everyone(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    message = say(client, alice, conversation_id, "mine")
    r = delete(client, bob, message["id"], True)
    assert r.status_code == 403
    assert history(client, alice, conversation_id)[0]["content"] == "mine"


def test_delete_for_everyone_has_a_time_limit(client, monkeypatch):
    from app.services import chat_service

    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    message = say(client, alice, conversation_id, "old news")

    monkeypatch.setattr(chat_service, "DELETE_FOR_EVERYONE_WINDOW", timedelta(seconds=-1))
    r = delete(client, alice, message["id"], True)
    assert r.status_code == 403 and "Too late" in r.json()["detail"]
    # Delete for me still works.
    assert delete(client, alice, message["id"], False).status_code == 204


def test_outsiders_cannot_delete(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    message = say(client, alice, conversation_id, "private")
    assert delete(client, eve, message["id"], False).status_code == 404
    assert delete(client, eve, message["id"], True).status_code == 404
    assert delete(client, alice, "00000000-0000-0000-0000-000000000000", True).status_code == 404


# --- delete for me -------------------------------------------------------------


def test_delete_for_me_hides_it_only_for_me(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    first = say(client, bob, conversation_id, "first")
    last = say(client, bob, conversation_id, "embarrassing")

    assert delete(client, alice, last["id"], False).status_code == 204
    assert delete(client, alice, last["id"], False).status_code == 204  # twice is fine

    assert [m["id"] for m in history(client, alice, conversation_id)] == [first["id"]]
    assert len(history(client, bob, conversation_id)) == 2

    [row] = client.get("/conversations/", headers=alice["headers"]).json()
    assert row["last_message"]["id"] == first["id"]
    assert row["unread_count"] == 1  # the hidden one no longer counts
    [row] = client.get("/conversations/", headers=bob["headers"]).json()
    assert row["last_message"]["id"] == last["id"]


# --- online / last seen ---------------------------------------------------------


def presence(client, viewer, target):
    r = client.get(f"/users/{target['id']}/presence", headers=viewer["headers"])
    assert r.status_code == 200, r.text
    return r.json()


def watch(ws, user):
    ws.send_json({"type": "chat.watch", "payload": {"user_id": user["id"]}})
    event = ws.receive_json()
    assert event["type"] == "chat.presence"
    return event["payload"]


def test_presence_online_then_last_seen(client):
    alice, bob = new_user(client), new_user(client)
    chat_between(client, alice, bob)
    assert presence(client, alice, bob) == {"user_id": bob["id"], "online": False, "last_seen_at": None}

    with online(client, alice) as (ws_a,):
        assert watch(ws_a, bob)["online"] is False

        with online(client, bob):
            change = ws_a.receive_json()
            assert change["type"] == "chat.presence"
            assert change["payload"]["online"] is True
            assert change["payload"]["last_seen_at"] is None
            assert presence(client, alice, bob)["online"] is True

        change = ws_a.receive_json()
        assert change["payload"]["online"] is False
        assert change["payload"]["last_seen_at"]

    assert presence(client, alice, bob)["last_seen_at"]


def test_unwatch_stops_updates(client):
    alice, bob = new_user(client), new_user(client)
    chat_between(client, alice, bob)
    with online(client, alice) as (ws_a,):
        watch(ws_a, bob)
        ws_a.send_json({"type": "chat.unwatch", "payload": {"user_id": bob["id"]}})
        with online(client, bob):
            pass
        # The next frame alice gets is the error for this bad frame, not presence.
        ws_a.send_json({"type": "chat.nope", "payload": {}})
        assert ws_a.receive_json()["type"] == "chat.error"


@pytest.mark.parametrize("who_hides", ["target", "viewer"])
def test_hiding_last_seen_works_both_ways(client, who_hides):
    alice, bob = new_user(client), new_user(client)
    chat_between(client, alice, bob)
    hider = bob if who_hides == "target" else alice
    r = client.patch("/users/me", json={"show_last_seen": False}, headers=hider["headers"])
    assert r.status_code == 200 and r.json()["show_last_seen"] is False

    with online(client, bob):
        assert presence(client, alice, bob) == {
            "user_id": bob["id"],
            "online": False,
            "last_seen_at": None,
        }
        with online(client, alice) as (ws_a,):
            assert watch(ws_a, bob) == {"user_id": bob["id"], "online": False, "last_seen_at": None}


def test_blocked_people_see_no_presence(client):
    alice, bob = new_user(client), new_user(client)
    chat_between(client, alice, bob)
    assert client.put(f"/users/{alice['id']}/block", headers=bob["headers"]).status_code == 204
    with online(client, bob):
        assert presence(client, alice, bob)["online"] is False


def test_presence_of_unknown_user_is_404(client):
    alice = new_user(client)
    r = client.get("/users/00000000-0000-0000-0000-000000000000/presence", headers=alice["headers"])
    assert r.status_code == 404


def test_last_seen_setting_defaults_on(client):
    alice = new_user(client)
    assert client.get("/users/me", headers=alice["headers"]).json()["show_last_seen"] is True
