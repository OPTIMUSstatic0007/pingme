"""Phase 4: real-time chat over /ws, ticks, typing, offline delivery, paging, chat list."""

from contextlib import contextmanager
from uuid import uuid4

import pytest

from tests.conftest import requires_db
from tests.helpers import new_user

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


@contextmanager
def online(client, *users):
    contexts, sockets = [], []
    try:
        for user in users:
            ctx = client.websocket_connect("/ws", headers=user["headers"])
            ws = ctx.__enter__()
            assert ws.receive_json()["type"] == "connected"
            contexts.append(ctx)
            sockets.append(ws)
        yield sockets
    finally:
        for ctx in reversed(contexts):
            ctx.__exit__(None, None, None)


def chat_between(client, a, b) -> str:
    response = client.post("/conversations/", json={"user_id": b["id"]}, headers=a["headers"])
    return response.json()["id"]


def send(ws, conversation_id, content, client_id=None):
    client_id = client_id or uuid4().hex
    ws.send_json(
        {
            "type": "chat.send",
            "payload": {"conversation_id": conversation_id, "client_id": client_id, "content": content},
        }
    )
    return client_id


def history(client, user, conversation_id, **params):
    response = client.get(f"/messages/{conversation_id}", params=params, headers=user["headers"])
    assert response.status_code == 200
    return response.json()


# --- live delivery and ticks ------------------------------------------------


def test_live_message_with_sent_delivered_and_read_ticks(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)

    with online(client, alice, bob) as (ws_a, ws_b):
        client_id = send(ws_a, conversation_id, "hello bob")

        sent = ws_a.receive_json()  # one tick: saved on the server
        assert sent["type"] == "chat.sent"
        assert sent["payload"]["client_id"] == client_id
        message = sent["payload"]["message"]
        assert message["content"] == "hello bob" and message["delivered_at"] is None

        incoming = ws_b.receive_json()
        assert incoming["type"] == "chat.message" and incoming["from"] == alice["id"]
        assert incoming["payload"]["message"]["id"] == message["id"]

        ws_b.send_json({"type": "chat.delivered", "payload": {"message_ids": [message["id"]]}})
        delivered = ws_a.receive_json()  # two ticks
        assert delivered["type"] == "chat.delivered"
        assert delivered["payload"] == {"conversation_id": conversation_id, "message_ids": [message["id"]]}

        ws_b.send_json(
            {"type": "chat.read", "payload": {"conversation_id": conversation_id, "up_to_message_id": message["id"]}}
        )
        read = ws_a.receive_json()  # blue ticks
        assert read["type"] == "chat.read"
        assert read["payload"]["up_to_message_id"] == message["id"]

    [stored] = history(client, alice, conversation_id)
    assert stored["delivered_at"] and stored["read_at"] and stored["is_read"] is True


def test_resending_the_same_client_id_never_duplicates(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)

    with online(client, alice, bob) as (ws_a, ws_b):
        client_id = send(ws_a, conversation_id, "only once")
        first = ws_a.receive_json()["payload"]["message"]["id"]
        assert ws_b.receive_json()["type"] == "chat.message"

        send(ws_a, conversation_id, "only once", client_id=client_id)  # network retry
        assert ws_a.receive_json()["payload"]["message"]["id"] == first

        # Bob did not get it twice: the next thing he sees is the typing event.
        ws_a.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation_id, "typing": True}})
        assert ws_b.receive_json()["type"] == "chat.typing"

    assert len(history(client, alice, conversation_id)) == 1


def test_typing_indicator_is_relayed(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, alice, bob) as (ws_a, ws_b):
        ws_a.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation_id, "typing": True}})
        event = ws_b.receive_json()
    assert event == {
        "from": alice["id"],
        "type": "chat.typing",
        "payload": {"conversation_id": conversation_id, "typing": True},
    }


# --- offline delivery -------------------------------------------------------


def test_messages_sent_while_offline_arrive_on_reconnect(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)

    with online(client, alice) as (ws_a,):
        send(ws_a, conversation_id, "first")
        ws_a.receive_json()
        send(ws_a, conversation_id, "second")
        ws_a.receive_json()

        with online(client, bob) as (ws_b,):
            pending = [ws_b.receive_json(), ws_b.receive_json()]
            assert [p["payload"]["message"]["content"] for p in pending] == ["first", "second"]
            ids = [p["payload"]["message"]["id"] for p in pending]
            ws_b.send_json({"type": "chat.delivered", "payload": {"message_ids": ids}})
            assert ws_a.receive_json()["payload"]["message_ids"] == ids

        # Delivered messages are not sent again on the next connect.
        with online(client, bob) as (ws_b,):
            ws_a.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation_id, "typing": False}})
            assert ws_b.receive_json()["type"] == "chat.typing"


def test_rest_send_reaches_an_online_recipient_live(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, bob) as (ws_b,):
        response = client.post(
            "/messages/",
            json={"conversation_id": conversation_id, "content": "via REST", "client_id": "c-1"},
            headers=alice["headers"],
        )
        assert response.status_code == 201
        assert ws_b.receive_json()["payload"]["message"]["content"] == "via REST"

    again = client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "via REST", "client_id": "c-1"},
        headers=alice["headers"],
    )
    assert again.json()["id"] == response.json()["id"]


def test_rest_mark_read_tells_the_sender_live(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    message = client.post(
        "/messages/", json={"conversation_id": conversation_id, "content": "x"}, headers=alice["headers"]
    ).json()
    with online(client, alice) as (ws_a,):
        assert client.patch(f"/messages/{message['id']}/read", headers=bob["headers"]).status_code == 204
        assert ws_a.receive_json()["type"] == "chat.read"


# --- errors and limits ------------------------------------------------------


def test_outsiders_and_bad_frames_get_chat_errors(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, eve) as (ws_e,):
        client_id = send(ws_e, conversation_id, "sneaky")
        error = ws_e.receive_json()
        assert error["type"] == "chat.error"
        assert error["payload"] == {"detail": "Conversation not found", "client_id": client_id}

        send(ws_e, conversation_id, "   ")
        assert ws_e.receive_json()["type"] == "chat.error"

        ws_e.send_json({"type": "chat.send", "payload": {"conversation_id": conversation_id, "content": "x"}})
        assert "client_id" in ws_e.receive_json()["payload"]["detail"]

        ws_e.send_json({"type": "chat.nonsense", "payload": {}})
        assert ws_e.receive_json()["type"] == "chat.error"

        ws_e.send_json({"type": "chat.typing", "payload": {"conversation_id": conversation_id, "typing": True}})
        assert ws_e.receive_json()["payload"]["detail"] == "Conversation not found"

    assert history(client, alice, conversation_id) == []


def test_cannot_mark_someone_elses_messages_delivered(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    message = client.post(
        "/messages/", json={"conversation_id": conversation_id, "content": "x"}, headers=alice["headers"]
    ).json()
    with online(client, eve) as (ws_e,):
        ws_e.send_json({"type": "chat.delivered", "payload": {"message_ids": [message["id"]]}})
        ws_e.send_json({"type": "chat.typing", "payload": {"conversation_id": str(uuid4()), "typing": True}})
        ws_e.receive_json()  # the typing error proves the ack was processed first
    assert history(client, alice, conversation_id)[0]["delivered_at"] is None


def test_ws_send_shares_the_60_per_minute_limit(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    with online(client, alice) as (ws_a,):
        for i in range(60):
            send(ws_a, conversation_id, f"m{i}")
            assert ws_a.receive_json()["type"] == "chat.sent"
        send(ws_a, conversation_id, "one too many")
        error = ws_a.receive_json()
    assert error["type"] == "chat.error" and "Too many" in error["payload"]["detail"]


# --- history paging and chat list -------------------------------------------


def test_history_pages_newest_first_then_older(client):
    alice, bob = new_user(client), new_user(client)
    conversation_id = chat_between(client, alice, bob)
    for i in range(5):
        client.post(
            "/messages/", json={"conversation_id": conversation_id, "content": f"m{i}"}, headers=alice["headers"]
        )

    newest = history(client, bob, conversation_id, limit=2)
    assert [m["content"] for m in newest] == ["m3", "m4"]
    older = history(client, bob, conversation_id, limit=2, before=newest[0]["id"])
    assert [m["content"] for m in older] == ["m1", "m2"]
    oldest = history(client, bob, conversation_id, limit=2, before=older[0]["id"])
    assert [m["content"] for m in oldest] == ["m0"]


def test_chat_list_shows_other_person_last_message_and_unread(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    with_alice = chat_between(client, bob, alice)
    with_carol = chat_between(client, bob, carol)
    for text in ("hi", "are you there?"):
        client.post("/messages/", json={"conversation_id": with_alice, "content": text}, headers=alice["headers"])
    client.post("/messages/", json={"conversation_id": with_carol, "content": "yo"}, headers=carol["headers"])

    rows = client.get("/conversations/", headers=bob["headers"]).json()
    assert [r["id"] for r in rows] == [with_carol, with_alice]  # newest activity first
    alice_row = rows[1]
    assert alice_row["other_user"] == {"id": alice["id"], "username": alice["username"], "display_name": None, "about": None, "avatar_url": None, "identity_key": None}
    assert alice_row["last_message"]["content"] == "are you there?"
    assert alice_row["unread_count"] == 2
    assert "email" not in str(alice_row["other_user"])

    last_id = alice_row["last_message"]["id"]
    client.patch(f"/messages/{last_id}/read", headers=bob["headers"])
    rows = client.get("/conversations/", headers=bob["headers"]).json()
    assert next(r for r in rows if r["id"] == with_alice)["unread_count"] == 0
