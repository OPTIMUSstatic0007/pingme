"""Phase 3: device tokens, push for offline calls and messages."""

import asyncio
import time
from contextlib import contextmanager
from uuid import UUID, uuid4

import httpx
import psycopg
import pytest

from app.core.config import settings
from app.services import push_service
from tests.conftest import requires_db, sync_db_url
from tests.helpers import new_user

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


class FakePush:
    enabled = True

    def __init__(self):
        self.sent: list[tuple[str, dict, dict | None]] = []
        self.accepted = 1  # how many phones "accept" each push

    async def send_to_user(self, user_id, data, *, notification=None, ttl_seconds=3600,
                           collapse_key=None):
        self.sent.append((str(user_id), data, notification))
        return self.accepted

    def of_type(self, type_: str) -> list[tuple[str, dict, dict | None]]:
        return [s for s in self.sent if s[1].get("type") == type_]


@pytest.fixture
def fake_push():
    fake = FakePush()
    push_service.set_push_sender(fake)
    yield fake
    push_service.set_push_sender(None)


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


def register_device(client, user, token=None) -> str:
    token = token or f"fcm-{uuid4().hex}"
    response = client.post("/devices/", json={"token": token}, headers=user["headers"])
    assert response.status_code == 204
    return token


def owner_of(token: str) -> str | None:
    with psycopg.connect(sync_db_url()) as db:
        row = db.execute("SELECT user_id FROM device_tokens WHERE token = %s", (token,)).fetchone()
    return str(row[0]) if row else None


def wait_for(predicate, timeout=3.0):
    end = time.time() + timeout
    while time.time() < end:
        if predicate():
            return True
        time.sleep(0.05)
    return False


# --- device tokens ----------------------------------------------------------


def test_devices_need_login(client):
    assert client.post("/devices/", json={"token": "x"}).status_code == 401


def test_register_move_and_remove_device(client):
    alice, bob = new_user(client), new_user(client)
    token = register_device(client, alice)
    assert owner_of(token) == alice["id"]

    # Same phone, now logged in as Bob: the token moves.
    register_device(client, bob, token)
    assert owner_of(token) == bob["id"]

    # Alice cannot remove a token that is no longer hers.
    client.request("DELETE", "/devices/", json={"token": token}, headers=alice["headers"])
    assert owner_of(token) == bob["id"]

    client.request("DELETE", "/devices/", json={"token": token}, headers=bob["headers"])
    assert owner_of(token) is None


def test_logout_removes_this_phones_token(client):
    alice = new_user(client)
    token = register_device(client, alice)
    response = client.post(
        "/auth/logout", json={"refresh_token": alice["refresh_token"], "device_token": token}
    )
    assert response.status_code == 204
    assert owner_of(token) is None


# --- calls ------------------------------------------------------------------


def test_offline_callee_is_woken_by_push_and_gets_the_call_on_connect(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    register_device(client, bob)

    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        assert wait_for(lambda: fake_push.of_type("incoming_call"))
        [(to, data, _)] = fake_push.of_type("incoming_call")
        assert to == bob["id"]
        assert data["caller_id"] == alice["id"]
        assert data["caller_name"] == alice["username"]

        # Bob's app wakes up and connects: the waiting call is handed over.
        with online(client, bob) as (ws_b,):
            invite = ws_b.receive_json()
            assert invite["type"] == "call" and invite["from"] == alice["id"]
            assert invite["payload"]["call_id"] == data["call_id"]
            assert invite["payload"]["caller_name"] == alice["username"]

            ws_b.send_json({"to": alice["id"], "type": "accept", "payload": {}})
            assert ws_a.receive_json()["type"] == "accept"
            ws_a.send_json({"to": bob["id"], "type": "hangup", "payload": {}})
            ws_b.receive_json()


def test_offline_callee_without_a_phone_is_unavailable(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        notice = ws_a.receive_json()
    assert notice["payload"]["reason"] == "unavailable"
    assert fake_push.sent == []


def test_failed_push_tells_the_caller_right_away(client, fake_push):
    fake_push.accepted = 0  # every token turned out dead
    alice, bob = new_user(client), new_user(client)
    register_device(client, bob)
    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        notice = ws_a.receive_json()
    assert notice["type"] == "reject" and notice["payload"]["reason"] == "unavailable"


def test_cancel_stops_the_pushed_ringing(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    register_device(client, bob)
    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        assert wait_for(lambda: fake_push.of_type("incoming_call"))
        ws_a.send_json({"to": bob["id"], "type": "cancel", "payload": {}})
        assert wait_for(lambda: fake_push.of_type("call_ended"))

    [(_, data, _)] = fake_push.of_type("call_ended")
    assert data["outcome"] == "cancelled"


def test_unanswered_pushed_call_becomes_missed(client, fake_push, monkeypatch):
    monkeypatch.setattr(settings, "CALL_RING_TIMEOUT_SECONDS", 1)
    alice, bob = new_user(client), new_user(client)
    register_device(client, bob)
    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        notice = ws_a.receive_json()

    assert notice["payload"]["reason"] == "no-answer"
    assert wait_for(lambda: fake_push.of_type("call_ended"))
    assert fake_push.of_type("call_ended")[0][1]["outcome"] == "missed"


# --- messages ---------------------------------------------------------------


def _chat(client, a, b) -> str:
    return client.post("/conversations/", json={"user_id": b["id"]}, headers=a["headers"]).json()["id"]


def test_message_to_offline_user_is_pushed_without_its_text(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    conversation_id = _chat(client, alice, bob)
    client.post(
        "/messages/",
        json={"conversation_id": conversation_id, "content": "secret plans"},
        headers=alice["headers"],
    )
    assert wait_for(lambda: fake_push.of_type("new_message"))
    [(to, data, notification)] = fake_push.of_type("new_message")
    assert to == bob["id"] and data["conversation_id"] == conversation_id
    assert "secret plans" not in str(data) + str(notification)
    assert alice["username"] in notification["body"]


def test_message_to_online_user_is_not_pushed(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    conversation_id = _chat(client, alice, bob)
    with online(client, bob):
        client.post(
            "/messages/",
            json={"conversation_id": conversation_id, "content": "hi"},
            headers=alice["headers"],
        )
        time.sleep(0.3)
    assert fake_push.of_type("new_message") == []


# --- FCM sender -------------------------------------------------------------


def _fcm_sender(handler) -> push_service.FcmPushSender:
    sender = object.__new__(push_service.FcmPushSender)
    sender.project_id = "test-project"
    sender._client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
    sender._token_lock = asyncio.Lock()

    async def fake_access_token():
        return "test-access-token"

    sender._access_token = fake_access_token
    return sender


def test_fcm_sender_deletes_dead_tokens_and_keeps_good_ones(client):
    alice = new_user(client)
    good, gone, bad, flaky = (register_device(client, alice) for _ in range(4))
    seen = []

    def handler(request: httpx.Request) -> httpx.Response:
        body = request.read().decode()
        seen.append(request.headers["authorization"])
        if good in body:
            return httpx.Response(200, json={"name": "projects/x/messages/1"})
        if gone in body:
            return httpx.Response(404, json={"error": {"status": "NOT_FOUND"}})
        if bad in body:
            return httpx.Response(
                400,
                json={"error": {"status": "INVALID_ARGUMENT",
                                "message": "The registration token is not a valid FCM registration token"}},
            )
        return httpx.Response(503, json={"error": {"status": "UNAVAILABLE"}})

    sender = _fcm_sender(handler)
    accepted = client.portal.call(
        lambda: sender.send_to_user(UUID(alice["id"]), {"type": "test"})
    )

    assert accepted == 1
    assert set(seen) == {"Bearer test-access-token"}
    assert owner_of(good) == alice["id"]
    assert owner_of(flaky) == alice["id"]  # temporary error: keep it
    assert owner_of(gone) is None and owner_of(bad) is None


def test_decline_from_the_lock_screen_tells_the_caller(client, fake_push):
    alice, bob = new_user(client), new_user(client)
    register_device(client, bob)
    with online(client, alice) as (ws_a,):
        ws_a.send_json({"to": bob["id"], "type": "call", "payload": {}})
        assert wait_for(lambda: fake_push.of_type("incoming_call"))
        call_id = fake_push.of_type("incoming_call")[0][1]["call_id"]

        # Someone else cannot decline Bob's call.
        assert client.post(f"/calls/{call_id}/decline", headers=alice["headers"]).status_code == 404

        assert client.post(f"/calls/{call_id}/decline", headers=bob["headers"]).status_code == 204
        notice = ws_a.receive_json()

    assert notice["type"] == "reject" and notice["payload"]["reason"] == "declined"
    [call] = client.get("/calls/history", headers=bob["headers"]).json()
    assert call["status"] == "rejected" and call["end_reason"] == "declined"
    # Declining again: nothing is ringing any more.
    assert client.post(f"/calls/{call_id}/decline", headers=bob["headers"]).status_code == 404

