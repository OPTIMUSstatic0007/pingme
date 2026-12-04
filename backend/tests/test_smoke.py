import pytest
from starlette.websockets import WebSocketDisconnect

from app.websocket.events import CLOSE_UNAUTHORIZED


def test_root(client):
    response = client.get("/")
    assert response.status_code == 200
    assert "PingMe" in response.json()["message"]


def test_openapi_lists_core_routes(client):
    paths = client.get("/openapi.json").json()["paths"]
    for route in (
        "/auth/register",
        "/auth/login",
        "/auth/refresh",
        "/auth/logout",
        "/users/me",
        "/conversations/",
        "/messages/",
    ):
        assert route in paths


def test_protected_route_requires_token(client):
    assert client.get("/users/me").status_code == 401


def test_garbage_bearer_token_is_rejected(client):
    response = client.get("/users/me", headers={"Authorization": "Bearer not-a-jwt"})
    assert response.status_code == 401


def test_websocket_rejects_missing_auth(client):
    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "offer", "to": "x", "payload": {}})
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_json()
    assert closed.value.code == CLOSE_UNAUTHORIZED


def test_websocket_rejects_bad_token_frame(client):
    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "auth", "token": "garbage"})
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_json()
    assert closed.value.code == CLOSE_UNAUTHORIZED


def test_websocket_rejects_bad_token_header(client):
    with pytest.raises(WebSocketDisconnect) as closed:
        with client.websocket_connect("/ws", headers={"Authorization": "Bearer garbage"}):
            pass
    assert closed.value.code == CLOSE_UNAUTHORIZED


def test_insecure_dev_route_is_off_by_default(client):
    with pytest.raises(Exception):
        with client.websocket_connect("/ws/alice"):
            pass


def test_weak_secret_key_is_refused():
    from pydantic import ValidationError

    from app.core.config import Settings

    for weak in ("short", "replace-with-a-long-random-string"):
        with pytest.raises(ValidationError):
            Settings(SECRET_KEY=weak, DATABASE_URL="postgresql+psycopg://u:p@h/d")
