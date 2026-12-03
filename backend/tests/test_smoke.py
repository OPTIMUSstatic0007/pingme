def test_root(client):
    response = client.get("/")
    assert response.status_code == 200
    assert "PingMe" in response.json()["message"]


def test_openapi_lists_core_routes(client):
    paths = client.get("/openapi.json").json()["paths"]
    for route in ("/auth/register", "/auth/login", "/users/me", "/conversations/", "/messages/"):
        assert route in paths


def test_signaling_relay_between_two_users(client):
    offer = {"to": "bob", "type": "offer", "payload": {"sdp": "v=0", "type": "offer"}}

    with client.websocket_connect("/ws/alice") as alice:
        with client.websocket_connect("/ws/bob") as bob:
            alice.send_json(offer)
            relayed = bob.receive_json()

    assert relayed == {"from": "alice", "type": "offer", "payload": offer["payload"]}


def test_protected_route_requires_token(client):
    assert client.get("/users/me").status_code == 401
