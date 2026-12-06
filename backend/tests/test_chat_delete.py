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


# --- follow-ups: reply quotes, pending deletions, group delete internals -------


def reply(client, user, conversation_id, text, reply_to_id):
    return say(client, user, conversation_id, text, reply_to_id=reply_to_id)


def test_reply_to_a_cleared_message_hides_the_quote_for_me_only(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    old = say(client, bob, chat, "secret plan")
    delete_chat(client, alice, chat)

    with online(client, alice) as (ws,):
        reply(client, bob, chat, "remember this?", old["id"])
        live = ws.receive_json()

    assert live["type"] == "chat.message"
    quote = live["payload"]["message"]["reply_to"]
    assert quote["hidden"] is True and quote["content"] == ""
    [mine] = history(client, alice, chat)
    assert mine["reply_to"]["hidden"] is True and mine["reply_to"]["content"] == ""
    theirs = history(client, bob, chat)[-1]
    assert theirs["reply_to"]["content"] == "secret plan"
    assert theirs["reply_to"]["hidden"] is False


def test_reply_to_a_message_deleted_for_me_hides_the_quote(client):
    from tests.test_stage3 import delete

    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    old = say(client, bob, chat, "embarrassing")
    assert delete(client, alice, old["id"], for_everyone=False).status_code == 204

    reply(client, bob, chat, "lol", old["id"])

    [mine] = history(client, alice, chat)
    assert mine["reply_to"]["hidden"] is True and mine["reply_to"]["content"] == ""


def test_offline_delivery_also_hides_the_quote(client):
    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    old = say(client, bob, chat, "secret plan")
    with online(client, alice):
        delete_chat(client, alice, chat)
    reply(client, bob, chat, "remember this?", old["id"])  # alice is offline

    with online(client, alice) as (ws,):
        frame = ws.receive_json()
    assert frame["type"] == "chat.message"
    assert frame["payload"]["message"]["reply_to"]["hidden"] is True


def test_no_deletion_notices_for_messages_i_cleared(client, monkeypatch):
    from uuid import UUID

    import psycopg

    from app.services import chat_service
    from tests.conftest import sync_db_url
    from tests.test_stage3 import delete

    alice, bob = new_user(client), new_user(client)
    chat = chat_between(client, alice, bob)
    old = say(client, bob, chat, "old")
    delete_chat(client, alice, chat)
    new = say(client, bob, chat, "new")
    assert delete(client, bob, old["id"], for_everyone=True).status_code == 204
    assert delete(client, bob, new["id"], for_everyone=True).status_code == 204

    sent = []

    async def record(user_id, frame):
        sent.append(frame)
        return True

    monkeypatch.setattr(chat_service.manager, "send_json", record)
    client.portal.call(chat_service._deliver_pending_deletions, UUID(alice["id"]))

    assert [f["payload"]["message_id"] for f in sent if f["type"] == "chat.deleted"] == [new["id"]]
    with psycopg.connect(sync_db_url()) as db:
        (notified,) = db.execute(
            "SELECT deletion_notified FROM messages WHERE id = %s", (old["id"],)
        ).fetchone()
    assert notified is True  # not left pending to block later notices


def test_group_delete_lets_the_database_remove_messages(client):
    from sqlalchemy import event

    from app.database.session import engine

    alice, bob = new_user(client), new_user(client)
    gid = make_group(client, alice, bob)["id"]
    for i in range(3):
        say(client, bob, gid, f"m{i}")

    statements = []

    def capture(conn, cursor, statement, *args):
        statements.append(statement)

    event.listen(engine.sync_engine, "before_cursor_execute", capture)
    try:
        assert client.delete(f"/groups/{gid}", headers=alice["headers"]).status_code == 204
    finally:
        event.remove(engine.sync_engine, "before_cursor_execute", capture)

    loads = [s for s in statements if s.lstrip().upper().startswith("SELECT") and "FROM messages" in s]
    assert loads == []
    assert client.get(f"/messages/{gid}", headers=bob["headers"]).status_code in (403, 404)


def test_group_files_are_kept_if_the_delete_fails(client, monkeypatch):
    from app.services import group_service
    from app.services.media_service import media_dir

    alice, bob = new_user(client), new_user(client)
    gid = make_group(client, alice, bob)["id"]
    uploaded = upload(client, alice, gid, JPEG)
    assert uploaded.status_code == 201, uploaded.text
    media = uploaded.json()

    real_session = group_service.AsyncSessionLocal

    def failing_session():
        session = real_session()

        async def boom():
            raise RuntimeError("database went away")

        session.commit = boom
        return session

    monkeypatch.setattr(group_service, "AsyncSessionLocal", failing_session)
    with pytest.raises(RuntimeError):
        client.delete(f"/groups/{gid}", headers=alice["headers"])

    assert (media_dir() / media["id"]).exists()
