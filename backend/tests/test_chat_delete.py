"""Delete a chat for me, delete a group for me, and admins deleting a group for everyone."""

from uuid import uuid4

import pytest

from tests.conftest import requires_db
from tests.helpers import new_user
from tests.test_chat import chat_between, history, online
from tests.test_groups import chat_list
from tests.test_stage3 import say

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


def delete_chat(client, user, conversation_id):
    return client.delete(f"/conversations/{conversation_id}", headers=user["headers"])


def contents(client, user, conversation_id):
    return [m["content"] for m in history(client, user, conversation_id)]


def row_for(client, user, conversation_id):
    rows = [r for r in chat_list(client, user) if r["id"] == conversation_id]
    return rows[0] if rows else None


# --- 1:1 chats ----------------------------------------------------------------


def test_clear_hides_my_copy_only(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    say(client, alice, chat, "one")
    say(client, bob, chat, "two")

    assert delete_chat(client, alice, chat).status_code == 204

    assert history(client, alice, chat) == []
    assert row_for(client, alice, chat) is None
    assert contents(client, bob, chat) == ["one", "two"]
    assert row_for(client, bob, chat) is not None


def test_new_message_brings_chat_back_with_only_new_messages(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    say(client, bob, chat, "old")
    delete_chat(client, alice, chat)

    say(client, bob, chat, "back")

    row = row_for(client, alice, chat)
    assert row is not None
    assert row["last_message"]["content"] == "back"
    assert row["unread_count"] == 1
    assert contents(client, alice, chat) == ["back"]


def test_clearing_twice_moves_the_marker(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    say(client, bob, chat, "first")
    assert delete_chat(client, alice, chat).status_code == 204
    say(client, bob, chat, "x")

    assert delete_chat(client, alice, chat).status_code == 204
    assert history(client, alice, chat) == []


def test_outsider_cannot_clear(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)

    assert delete_chat(client, carol, chat).status_code == 404
    assert delete_chat(client, carol, str(uuid4())).status_code == 404


def test_clear_tells_my_other_phones(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)

    with online(client, alice) as (ws,):
        assert delete_chat(client, alice, chat).status_code == 204
        event = ws.receive_json()
    assert event["type"] == "chat.cleared"
    assert event["payload"] == {"conversation_id": chat}
