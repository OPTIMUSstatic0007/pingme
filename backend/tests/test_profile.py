from tests.conftest import requires_db
from tests.helpers import new_user

pytestmark = requires_db

JPEG = bytes.fromhex("ffd8ffe000104a464946") + b"\0" * 200
PNG = bytes.fromhex("89504e470d0a1a0a") + b"\0" * 200


def test_about_line_set_and_cleared(client):
    alice = new_user(client)
    r = client.patch("/users/me", json={"about": "  At work, text me  "}, headers=alice["headers"])
    assert r.status_code == 200 and r.json()["about"] == "At work, text me"

    r = client.patch("/users/me", json={"about": ""}, headers=alice["headers"])
    assert r.json()["about"] is None


def test_about_line_is_limited(client):
    alice = new_user(client)
    r = client.patch("/users/me", json={"about": "x" * 141}, headers=alice["headers"])
    assert r.status_code == 422


def test_photo_upload_fetch_and_remove(client):
    alice, bob = new_user(client), new_user(client)
    assert client.get("/users/me", headers=alice["headers"]).json()["avatar_url"] is None

    r = client.put("/users/me/avatar", content=JPEG, headers=alice["headers"])
    assert r.status_code == 200, r.text
    url = r.json()["avatar_url"]
    assert url.startswith(f"/users/{alice['id']}/avatar?v=")

    # Anyone signed in can see it; it is cacheable and never sniffed as HTML.
    photo = client.get(url, headers=bob["headers"])
    assert photo.status_code == 200
    assert photo.content == JPEG
    assert photo.headers["content-type"] == "image/jpeg"
    assert photo.headers["x-content-type-options"] == "nosniff"
    assert client.get(url).status_code == 401, "signed-in users only"

    # A new photo replaces the old one.
    client.put("/users/me/avatar", content=PNG, headers=alice["headers"])
    assert client.get(url, headers=bob["headers"]).headers["content-type"] == "image/png"

    r = client.delete("/users/me/avatar", headers=alice["headers"])
    assert r.json()["avatar_url"] is None
    assert client.get(url, headers=bob["headers"]).status_code == 404


def test_photo_must_be_an_image(client):
    alice = new_user(client)
    r = client.put("/users/me/avatar", content=b"<html><script>alert(1)</script>", headers=alice["headers"])
    assert r.status_code == 415


def test_photo_size_limit(client):
    alice = new_user(client)
    r = client.put("/users/me/avatar", content=JPEG + b"\0" * (600 * 1024), headers=alice["headers"])
    assert r.status_code == 413


def test_chat_list_shows_the_other_persons_photo_and_about(client):
    alice, bob = new_user(client), new_user(client)
    client.patch("/users/me", json={"about": "Available"}, headers=bob["headers"])
    client.put("/users/me/avatar", content=JPEG, headers=bob["headers"])
    client.post("/conversations/", json={"user_id": bob["id"]}, headers=alice["headers"])

    [row] = client.get("/conversations/", headers=alice["headers"]).json()
    other = row["other_user"]
    assert other["about"] == "Available"
    assert other["avatar_url"].startswith(f"/users/{bob['id']}/avatar")
    assert "email" not in other and "avatar_updated_at" not in other


def test_lookup_shows_photo_but_not_email(client):
    alice, bob = new_user(client), new_user(client)
    client.put("/users/me/avatar", content=JPEG, headers=bob["headers"])
    found = client.get("/users/lookup", params={"username": bob["username"]}, headers=alice["headers"]).json()
    assert found["avatar_url"] and "email" not in found
