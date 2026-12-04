"""Group chats: create, admins, members (max 10), messages, ticks, unread, leave."""

import time

import pytest

from tests.conftest import requires_db
from tests.helpers import new_user
from tests.test_chat import history, online, send

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


def make_group(client, admin, *others, title="Weekend"):
    response = client.post(
        "/groups/",
        json={"title": title, "member_ids": [u["id"] for u in others]},
        headers=admin["headers"],
    )
    assert response.status_code == 201, response.text
    return response.json()


def chat_list(client, user, groups=True):
    response = client.get(
        "/conversations/", params={"include_groups": groups}, headers=user["headers"]
    )
    assert response.status_code == 200
    return response.json()


def roles(group):
    return {m["user"]["id"]: m["role"] for m in group["members"]}


def test_creator_is_admin_and_everyone_sees_the_group(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    group = make_group(client, alice, bob, carol, title="  Trip   plans ")

    assert group["title"] == "Trip plans" and group["max_members"] == 10
    assert roles(group) == {alice["id"]: "admin", bob["id"]: "member", carol["id"]: "member"}
    for user in (alice, bob, carol):
        [row] = chat_list(client, user)
        assert row["kind"] == "group" and row["title"] == "Trip plans"
        assert row["member_count"] == 3 and row["other_user"] is None
    assert chat_list(client, bob)[0]["my_role"] == "member"
    # Older apps don't ask for groups and never see them.
    assert chat_list(client, bob, groups=False) == []


def test_ten_people_at_most(client):
    from app.core.rate_limit import limiter

    admin = new_user(client)
    people = []
    for _ in range(10):
        limiter.reset()  # sign-ups are rate limited
        people.append(new_user(client))
    too_many = client.post(
        "/groups/",
        json={"title": "Big", "member_ids": [u["id"] for u in people]},
        headers=admin["headers"],
    )
    assert too_many.status_code == 422

    group = make_group(client, admin, *people[:8])  # 9 people
    added = client.post(
        f"/groups/{group['id']}/members",
        json={"user_ids": [people[8]["id"]]},
        headers=admin["headers"],
    )
    assert added.status_code == 200 and len(added.json()["members"]) == 10
    full = client.post(
        f"/groups/{group['id']}/members",
        json={"user_ids": [people[9]["id"]]},
        headers=admin["headers"],
    )
    assert full.status_code == 422 and "10" in full.json()["detail"]


def test_only_admins_add_remove_rename_and_promote(client):
    alice, bob, carol, dave = (new_user(client) for _ in range(4))
    group = make_group(client, alice, bob, carol)
    gid = group["id"]

    for call in (
        lambda: client.patch(f"/groups/{gid}", json={"title": "x"}, headers=bob["headers"]),
        lambda: client.post(
            f"/groups/{gid}/members", json={"user_ids": [dave["id"]]}, headers=bob["headers"]
        ),
        lambda: client.delete(f"/groups/{gid}/members/{carol['id']}", headers=bob["headers"]),
        lambda: client.put(
            f"/groups/{gid}/members/{carol['id']}/role",
            json={"role": "admin"},
            headers=bob["headers"],
        ),
    ):
        assert call().status_code == 403

    promoted = client.put(
        f"/groups/{gid}/members/{bob['id']}/role", json={"role": "admin"}, headers=alice["headers"]
    )
    assert roles(promoted.json())[bob["id"]] == "admin"
    renamed = client.patch(f"/groups/{gid}", json={"title": "New name"}, headers=bob["headers"])
    assert renamed.json()["title"] == "New name"
    removed = client.delete(f"/groups/{gid}/members/{carol['id']}", headers=bob["headers"])
    assert removed.status_code == 204
    assert chat_list(client, carol) == []
    assert client.get(f"/groups/{gid}", headers=carol["headers"]).status_code == 404
    assert client.get(f"/messages/{gid}", headers=carol["headers"]).status_code in (403, 404)


def test_last_admin_leaving_hands_over_and_empty_group_is_deleted(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    demote_self = client.put(
        f"/groups/{gid}/members/{alice['id']}/role", json={"role": "member"},
        headers=alice["headers"],
    )
    assert demote_self.status_code == 422  # a group keeps an admin

    assert client.delete(f"/groups/{gid}/members/{alice['id']}", headers=alice["headers"]).status_code == 204
    group = client.get(f"/groups/{gid}", headers=bob["headers"]).json()
    assert roles(group) == {bob["id"]: "admin", carol["id"]: "member"}

    client.delete(f"/groups/{gid}/members/{bob['id']}", headers=bob["headers"])
    client.delete(f"/groups/{gid}/members/{carol['id']}", headers=carol["headers"])
    assert chat_list(client, carol) == []


def test_group_messages_reach_everyone_with_group_ticks(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    with online(client, alice, bob, carol) as (ws_a, ws_b, ws_c):
        send(ws_a, gid, "hi all")
        message = ws_a.receive_json()["payload"]["message"]
        for ws in (ws_b, ws_c):
            incoming = ws.receive_json()
            assert incoming["type"] == "chat.message" and incoming["from"] == alice["id"]
            assert incoming["payload"]["message"]["id"] == message["id"]

        ws_b.send_json({"type": "chat.typing", "payload": {"conversation_id": gid, "typing": True}})
        assert ws_a.receive_json()["type"] == "chat.typing"
        assert ws_c.receive_json()["type"] == "chat.typing"

        ws_b.send_json({"type": "chat.delivered", "payload": {"message_ids": [message["id"]]}})
        assert ws_a.receive_json()["type"] == "chat.delivered"

        read = {"type": "chat.read", "payload": {"conversation_id": gid, "up_to_message_id": message["id"]}}
        ws_b.send_json(read)
        # Only Bob read it: no blue ticks yet. Carol reads -> Alice is told.
        assert [r["read_at"] for r in history(client, alice, gid)] == [None]
        assert chat_list(client, carol)[0]["unread_count"] == 1
        assert chat_list(client, bob)[0]["unread_count"] == 0
        ws_c.send_json(read)
        told = ws_a.receive_json()
        assert told["type"] == "chat.read" and told["payload"]["up_to_message_id"] == message["id"]
    assert history(client, alice, gid)[0]["read_at"] is not None


def test_offline_member_gets_group_messages_on_reconnect(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob, carol)["id"]

    with online(client, alice) as (ws_a,):
        send(ws_a, gid, "while you were out")
        ws_a.receive_json()

    with online(client, carol) as (ws_c,):
        incoming = ws_c.receive_json()
        assert incoming["type"] == "chat.message"
        message = incoming["payload"]["message"]
        assert message["content"] == "while you were out"
        ws_c.send_json({"type": "chat.delivered", "payload": {"message_ids": [message["id"]]}})
        time.sleep(0.5)  # let the server store the ack before hanging up

    with online(client, carol) as (ws_c,):
        client.post(
            "/messages/", json={"conversation_id": gid, "content": "new"}, headers=alice["headers"]
        )
        # The first message was confirmed, so it isn't sent again.
        assert ws_c.receive_json()["payload"]["message"]["content"] == "new"


def test_new_members_see_messages_from_when_they_joined(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob)["id"]
    client.post("/messages/", json={"conversation_id": gid, "content": "before"}, headers=alice["headers"])
    client.post(f"/groups/{gid}/members", json={"user_ids": [carol["id"]]}, headers=alice["headers"])
    client.post("/messages/", json={"conversation_id": gid, "content": "after"}, headers=alice["headers"])

    assert [m["content"] for m in history(client, carol, gid)] == ["after"]
    assert [m["content"] for m in history(client, bob, gid)] == ["before", "after"]
    assert chat_list(client, carol)[0]["unread_count"] == 1


def test_outsiders_cannot_read_or_send(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    gid = make_group(client, alice, bob)["id"]
    assert client.get(f"/groups/{gid}", headers=eve["headers"]).status_code == 404
    sent = client.post("/messages/", json={"conversation_id": gid, "content": "hi"}, headers=eve["headers"])
    assert sent.status_code == 403


def test_direct_chats_still_work_alongside_groups(client):
    alice, bob = new_user(client), new_user(client)
    make_group(client, alice, bob)
    direct = client.post("/conversations/", json={"user_id": bob["id"]}, headers=alice["headers"])
    assert direct.status_code == 201 and direct.json()["kind"] == "direct"
    kinds = sorted(r["kind"] for r in chat_list(client, alice))
    assert kinds == ["direct", "group"]
