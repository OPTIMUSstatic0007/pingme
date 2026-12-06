"""Delete a chat for me, delete a group for me, and admins deleting a group for everyone."""

from uuid import uuid4

import pytest

from tests.conftest import requires_db
from tests.helpers import new_user
from tests.test_chat import chat_between, history, online
from tests.test_groups import chat_list, make_group, roles
from tests.test_media import JPEG, upload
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


# --- groups -------------------------------------------------------------------


def members_of(client, user, gid):
    response = client.get(f"/groups/{gid}", headers=user["headers"])
    assert response.status_code == 200, response.text
    return roles(response.json())


def test_delete_group_for_me_leaves(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    assert delete_chat(client, bob, gid).status_code == 204

    assert row_for(client, bob, gid) is None
    assert set(members_of(client, alice, gid)) == {alice["id"], carol["id"]}


def test_last_admin_deleting_for_me_hands_over_admin(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    assert delete_chat(client, alice, gid).status_code == 204

    assert members_of(client, bob, gid)[bob["id"]] == "admin"


def test_readded_member_sees_only_new_messages(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]
    delete_chat(client, bob, gid)
    say(client, alice, gid, "before")
    added = client.post(
        f"/groups/{gid}/members", json={"user_ids": [bob["id"]]}, headers=alice["headers"]
    )
    assert added.status_code == 200, added.text
    say(client, alice, gid, "after")

    assert contents(client, bob, gid) == ["after"]


def test_admin_deletes_group_for_everyone(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]
    say(client, bob, gid, "hi all")

    with online(client, bob) as (ws,):
        assert client.delete(f"/groups/{gid}", headers=alice["headers"]).status_code == 204
        events = [ws.receive_json(), ws.receive_json()]

    assert [e["type"] for e in events] == ["chat.group_deleted", "chat.group_updated"]
    assert all(e["payload"] == {"conversation_id": gid} for e in events)
    for user in (alice, bob, carol):
        assert client.get(f"/groups/{gid}", headers=user["headers"]).status_code == 404
        assert row_for(client, user, gid) is None


def test_member_cannot_delete_group_for_everyone(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    assert client.delete(f"/groups/{gid}", headers=bob["headers"]).status_code == 403
    assert len(members_of(client, alice, gid)) == 3


def test_group_delete_removes_media_files(client):
    from app.services.media_service import media_dir

    alice, bob = new_user(client), new_user(client)
    gid = make_group(client, alice, bob)["id"]
    uploaded = upload(client, alice, gid, JPEG)
    assert uploaded.status_code == 201, uploaded.text
    media = uploaded.json()
    assert (media_dir() / media["id"]).exists()

    assert client.delete(f"/groups/{gid}", headers=alice["headers"]).status_code == 204

    assert not (media_dir() / media["id"]).exists()


def test_starting_the_chat_again_brings_it_back_empty(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    say(client, bob, chat, "old")
    delete_chat(client, alice, chat)

    assert chat_between(client, alice, bob) == chat

    row = row_for(client, alice, chat)
    assert row is not None and row["last_message"] is None
    assert history(client, alice, chat) == []
