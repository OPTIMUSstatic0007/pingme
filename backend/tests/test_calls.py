"""Phase 2: call tracking, history, busy/offline/timeout and ICE servers."""

import base64
import hashlib
import hmac
import json
from contextlib import contextmanager
from uuid import uuid4

import httpx
import psycopg
import pytest

from app.core.config import settings
from tests.conftest import requires_db, sync_db_url
from tests.helpers import new_user

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]


@contextmanager
def online(client, *users):
    """Connect each user to /ws; yields their sockets in the same order."""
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


def send(ws, to: dict, type_: str, payload: dict | None = None):
    ws.send_json({"to": to["id"], "type": type_, "payload": payload or {}})


def history(client, user: dict) -> list[dict]:
    response = client.get("/calls/history", headers=user["headers"])
    assert response.status_code == 200
    return response.json()


# --- ICE servers ------------------------------------------------------------


def test_ice_servers_need_login(client):
    assert client.get("/calls/ice-servers").status_code == 401


def test_ice_servers_default_to_stun_only(client):
    user = new_user(client)
    body = client.get("/calls/ice-servers", headers=user["headers"]).json()
    assert body["has_turn"] is False
    assert body["ice_servers"] == [{"urls": settings.STUN_URLS, "username": None, "credential": None}]


def test_ice_servers_short_lived_turn_credentials(client, monkeypatch):
    monkeypatch.setattr(settings, "TURN_URLS", ["turn:turn.example.com:3478"])
    monkeypatch.setattr(settings, "TURN_SECRET", "coturn-shared-secret")
    user = new_user(client)

    body = client.get("/calls/ice-servers", headers=user["headers"]).json()
    turn = body["ice_servers"][1]
    expiry, user_id = turn["username"].split(":")
    expected = base64.b64encode(
        hmac.new(b"coturn-shared-secret", turn["username"].encode(), hashlib.sha1).digest()
    ).decode()

    assert body["has_turn"] is True
    assert user_id == user["id"]
    assert int(expiry) > 0
    assert turn["credential"] == expected


def test_ice_servers_static_turn_login(client, monkeypatch):
    monkeypatch.setattr(settings, "TURN_URLS", ["turn:relay.example.com:80"])
    monkeypatch.setattr(settings, "TURN_USERNAME", "free-user")
    monkeypatch.setattr(settings, "TURN_PASSWORD", "free-pass")
    user = new_user(client)

    turn = client.get("/calls/ice-servers", headers=user["headers"]).json()["ice_servers"][1]
    assert (turn["username"], turn["credential"]) == ("free-user", "free-pass")


def _fake_cloudflare(monkeypatch, handler):
    """Point the Cloudflare TURN client at a fake server."""
    from app.services import ice_service

    real = httpx.AsyncClient
    monkeypatch.setattr(
        ice_service.httpx, "AsyncClient", lambda **kw: real(transport=httpx.MockTransport(handler), **kw)
    )
    monkeypatch.setattr(settings, "CLOUDFLARE_TURN_KEY_ID", "key-123")
    monkeypatch.setattr(settings, "CLOUDFLARE_TURN_KEY_SECRET", "key-secret")
    ice_service.cloudflare_turn.reset()


CLOUDFLARE_REPLY = {
    "iceServers": [
        {"urls": ["stun:stun.cloudflare.com:3478"]},
        {
            "urls": ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:443?transport=tcp"],
            "username": "cf-user",
            "credential": "cf-pass",
        },
    ]
}


def test_cloudflare_turn_goes_first_and_the_capped_relay_is_backup(client, monkeypatch):
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request)
        return httpx.Response(201, json=CLOUDFLARE_REPLY)

    _fake_cloudflare(monkeypatch, handler)
    monkeypatch.setattr(settings, "TURN_URLS", ["turn:relay.example.com:80"])
    monkeypatch.setattr(settings, "TURN_USERNAME", "free-user")
    monkeypatch.setattr(settings, "TURN_PASSWORD", "free-pass")
    user = new_user(client)

    servers = client.get("/calls/ice-servers", headers=user["headers"]).json()["ice_servers"]
    assert [s["username"] for s in servers] == [None, "cf-user", "free-user"]
    assert servers[1]["urls"][0] == "turn:turn.cloudflare.com:3478?transport=udp"

    request = calls[0]
    assert request.url.path == "/v1/turn/keys/key-123/credentials/generate-ice-servers"
    assert request.headers["authorization"] == "Bearer key-secret"
    assert json.loads(request.content)["ttl"] == settings.TURN_CREDENTIAL_TTL_SECONDS

    # Cached: the next call doesn't ask Cloudflare again.
    client.get("/calls/ice-servers", headers=user["headers"])
    assert len(calls) == 1


def test_calls_still_work_when_cloudflare_is_down(client, monkeypatch):
    _fake_cloudflare(monkeypatch, lambda request: httpx.Response(503))
    monkeypatch.setattr(settings, "TURN_URLS", ["turn:relay.example.com:80"])
    monkeypatch.setattr(settings, "TURN_USERNAME", "free-user")
    monkeypatch.setattr(settings, "TURN_PASSWORD", "free-pass")
    user = new_user(client)

    response = client.get("/calls/ice-servers", headers=user["headers"])
    assert response.status_code == 200
    assert [s["username"] for s in response.json()["ice_servers"]] == [None, "free-user"]


# --- call flows -------------------------------------------------------------


def test_answered_call_is_relayed_and_recorded(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice, bob) as (ws_a, ws_b):
        send(ws_a, bob, "call")
        invite = ws_b.receive_json()
        assert invite["type"] == "call" and invite["from"] == alice["id"]
        assert "call_id" in invite["payload"]
        assert invite["payload"]["caller_name"] == alice["username"]

        send(ws_b, alice, "accept")
        assert ws_a.receive_json()["type"] == "accept"

        send(ws_a, bob, "offer", {"sdp": "v=0", "type": "offer"})
        assert ws_b.receive_json()["type"] == "offer"
        send(ws_b, alice, "answer", {"sdp": "v=0", "type": "answer"})
        assert ws_a.receive_json()["type"] == "answer"
        send(ws_a, bob, "ice-candidate", {"candidate": "c"})
        assert ws_b.receive_json()["type"] == "ice-candidate"
        send(ws_a, bob, "video-state", {"on": True})
        relayed = ws_b.receive_json()
        assert relayed["type"] == "video-state" and relayed["payload"] == {"on": True}

        send(ws_a, bob, "hangup")
        assert ws_b.receive_json()["type"] == "hangup"

    [outgoing] = history(client, alice)
    assert outgoing["direction"] == "outgoing"
    assert outgoing["status"] == "ended"
    assert outgoing["other_username"] == bob["username"]
    assert outgoing["duration_seconds"] is not None
    assert outgoing["id"] == invite["payload"]["call_id"]

    [incoming] = history(client, bob)
    assert incoming["direction"] == "incoming" and incoming["missed"] is False


def test_media_messages_need_an_active_call(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice, bob) as (ws_a, ws_b):
        send(ws_a, bob, "offer", {"sdp": "spam", "type": "offer"})
        send(ws_a, bob, "ice-candidate", {"candidate": "spam"})
        send(ws_a, bob, "video-state", {"on": True})
        send(ws_a, bob, "call")
        # The offer, candidate and video-state were dropped; the first thing Bob sees is the call.
        assert ws_b.receive_json()["type"] == "call"


def test_rejected_call(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice, bob) as (ws_a, ws_b):
        send(ws_a, bob, "call")
        ws_b.receive_json()
        send(ws_b, alice, "reject")
        assert ws_a.receive_json()["type"] == "reject"

    assert history(client, alice)[0]["status"] == "rejected"


def test_cancelled_call_shows_as_missed_for_callee(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice, bob) as (ws_a, ws_b):
        send(ws_a, bob, "call")
        ws_b.receive_json()
        send(ws_a, bob, "cancel")
        assert ws_b.receive_json()["type"] == "cancel"

    [call] = history(client, bob)
    assert call["status"] == "cancelled" and call["missed"] is True


def test_second_caller_gets_busy(client):
    alice, bob, carol = new_user(client), new_user(client), new_user(client)
    with online(client, alice, bob, carol) as (ws_a, ws_b, ws_c):
        send(ws_a, bob, "call")
        ws_b.receive_json()

        send(ws_c, bob, "call")
        busy = ws_c.receive_json()
        assert busy == {
            "from": bob["id"],
            "type": "reject",
            "payload": {"reason": "busy", "call_id": busy["payload"]["call_id"]},
        }

        send(ws_a, bob, "cancel")
        ws_b.receive_json()

    assert history(client, carol)[0]["status"] == "busy"
    assert any(c["missed"] and c["other_user_id"] == carol["id"] for c in history(client, bob))


def test_calling_someone_offline(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice) as (ws_a,):
        send(ws_a, bob, "call")
        notice = ws_a.receive_json()
    assert notice["type"] == "reject" and notice["payload"]["reason"] == "unavailable"
    assert history(client, bob)[0]["missed"] is True


def test_unanswered_call_times_out(client, monkeypatch):
    monkeypatch.setattr(settings, "CALL_RING_TIMEOUT_SECONDS", 1)
    alice, bob = new_user(client), new_user(client)
    with online(client, alice, bob) as (ws_a, ws_b):
        send(ws_a, bob, "call")
        ws_b.receive_json()
        caller_notice = ws_a.receive_json()
        callee_notice = ws_b.receive_json()

    assert caller_notice["type"] == "reject" and caller_notice["payload"]["reason"] == "no-answer"
    assert callee_notice["type"] == "cancel" and callee_notice["payload"]["reason"] == "no-answer"
    [call] = history(client, alice)
    assert call["status"] == "missed" and call["end_reason"] == "no-answer"


def test_peer_dropping_mid_call_hangs_up_the_other_side(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice) as (ws_a,):
        with online(client, bob) as (ws_b,):
            send(ws_a, bob, "call")
            ws_b.receive_json()
            send(ws_b, alice, "accept")
            ws_a.receive_json()
        # Bob's connection closed while the call was active.
        notice = ws_a.receive_json()

    assert notice["type"] == "hangup" and notice["payload"]["reason"] == "disconnected"
    [call] = history(client, alice)
    assert call["status"] == "ended" and call["end_reason"] == "disconnected"


def test_third_party_cannot_accept_someone_elses_call(client):
    alice, bob, eve = new_user(client), new_user(client), new_user(client)
    with online(client, alice, bob, eve) as (ws_a, ws_b, ws_e):
        send(ws_a, bob, "call")
        ws_b.receive_json()
        send(ws_e, alice, "accept")  # dropped
        send(ws_b, alice, "accept")
        accepted = ws_a.receive_json()
        assert accepted["from"] == bob["id"]
        send(ws_a, bob, "hangup")
        ws_b.receive_json()


def test_history_paging(client):
    alice, bob = new_user(client), new_user(client)
    with online(client, alice) as (ws_a,):
        for _ in range(3):
            send(ws_a, bob, "call")
            ws_a.receive_json()

    first_page = client.get("/calls/history?limit=2", headers=alice["headers"]).json()
    assert len(first_page) == 2
    rest = client.get(
        "/calls/history", params={"before": first_page[-1]["started_at"]}, headers=alice["headers"]
    ).json()
    assert len(rest) == 1


def test_calls_left_open_are_closed_on_startup(client):
    from app.websocket.call_tracker import close_calls_left_open

    alice, bob = new_user(client), new_user(client)
    call_id = str(uuid4())
    with psycopg.connect(sync_db_url()) as db:
        db.execute(
            "INSERT INTO calls (id, caller_id, callee_id, status, is_video, started_at)"
            " VALUES (%s, %s, %s, 'active', false, now())",
            (call_id, alice["id"], bob["id"]),
        )

    client.portal.call(close_calls_left_open)

    with psycopg.connect(sync_db_url()) as db:
        status, reason = db.execute(
            "SELECT status, end_reason FROM calls WHERE id = %s", (call_id,)
        ).fetchone()
    assert (status, reason) == ("failed", "server-restart")
