"""Phase 11: photos and PDFs in chats, kept on the server for 48 hours."""

import hashlib
from datetime import timedelta

import psycopg
import pytest
from tests.conftest import requires_db, sync_db_url
from tests.helpers import new_user
from tests.test_chat import chat_between, history, online

pytestmark = [requires_db, pytest.mark.usefixtures("migrated_db")]

JPEG = b"\xff\xd8\xff\xe0" + b"photo-bytes" * 100
PDF = b"%PDF-1.7\n" + b"pdf-bytes" * 100


def upload(client, user, conversation_id, data, name=None):
    params = {"conversation_id": conversation_id}
    if name:
        params["name"] = name
    return client.post("/media/", params=params, content=data, headers=user["headers"])


def pair(client):
    alice, bob = new_user(client), new_user(client)
    return alice, bob, chat_between(client, alice, bob)


def send_with_media(client, user, conversation_id, media_id, content="", client_id=None):
    body = {"conversation_id": conversation_id, "content": content, "media_id": media_id}
    if client_id:
        body["client_id"] = client_id
    return client.post("/messages/", json=body, headers=user["headers"])


def test_photo_upload_send_and_download(client):
    alice, bob, chat = pair(client)
    r = upload(client, alice, chat, JPEG)
    assert r.status_code == 201, r.text
    media = r.json()
    assert media["kind"] == "image"
    assert media["content_type"] == "image/jpeg"
    assert media["size"] == len(JPEG)
    assert media["sha256"] == hashlib.sha256(JPEG).hexdigest()
    assert media["available"] is True

    r = send_with_media(client, alice, chat, media["id"])  # no caption needed
    assert r.status_code == 201, r.text
    assert r.json()["media"]["id"] == media["id"]
    assert r.json()["content"] == ""

    [message] = history(client, bob, chat)
    assert message["media"]["sha256"] == media["sha256"]

    r = client.get(f"/media/{media['id']}", headers=bob["headers"])
    assert r.status_code == 200
    assert r.content == JPEG
    assert r.headers["content-type"] == "image/jpeg"


def test_pdf_keeps_a_safe_name_and_caption(client):
    alice, bob, chat = pair(client)
    r = upload(client, alice, chat, PDF, name="../../etc/Rent agreement.pdf")
    media = r.json()
    assert media["kind"] == "pdf"
    assert media["name"] == "Rent agreement.pdf"
    r = send_with_media(client, alice, chat, media["id"], content="Signed copy")
    assert r.json()["content"] == "Signed copy"
    r = client.get(f"/media/{media['id']}", headers=bob["headers"])
    assert r.content == PDF
    assert "Rent%20agreement.pdf" in r.headers["content-disposition"]


def test_only_photos_and_pdfs_are_accepted(client):
    alice, _, chat = pair(client)
    r = upload(client, alice, chat, b"MZ\x90\x00 not a photo")
    assert r.status_code == 415


def test_files_over_the_limit_are_refused(client, monkeypatch):
    from app.core.config import settings

    monkeypatch.setattr(settings, "MEDIA_MAX_BYTES", 1000)
    alice, _, chat = pair(client)
    r = upload(client, alice, chat, JPEG * 2)
    assert r.status_code == 413


def test_outsiders_can_neither_upload_nor_download(client):
    alice, _, chat = pair(client)
    carol = new_user(client)
    assert upload(client, carol, chat, JPEG).status_code == 404
    media = upload(client, alice, chat, JPEG).json()
    assert client.get(f"/media/{media['id']}", headers=carol["headers"]).status_code == 404


def test_a_file_can_only_be_sent_once_and_only_in_its_chat(client):
    alice, bob, chat = pair(client)
    carol = new_user(client)
    other_chat = chat_between(client, alice, carol)
    media = upload(client, alice, chat, JPEG).json()
    assert send_with_media(client, alice, other_chat, media["id"]).status_code == 422
    assert send_with_media(client, bob, chat, media["id"]).status_code == 422  # not his upload
    assert send_with_media(client, alice, chat, media["id"]).status_code == 201
    assert send_with_media(client, alice, chat, media["id"]).status_code == 422


def test_a_message_needs_text_or_a_file(client):
    alice, _, chat = pair(client)
    r = client.post(
        "/messages/", json={"conversation_id": chat, "content": "  "}, headers=alice["headers"]
    )
    assert r.status_code == 422


def expire(media_id):
    with psycopg.connect(sync_db_url()) as db:
        db.execute(
            "UPDATE media_files SET expires_at = now() - interval '1 minute' WHERE id = %s",
            (media_id,),
        )


def test_files_are_deleted_after_their_time(client):
    from app.services.media_service import media_dir, purge_expired

    alice, bob, chat = pair(client)
    media = upload(client, alice, chat, JPEG).json()
    send_with_media(client, alice, chat, media["id"])
    expire(media["id"])

    assert client.get(f"/media/{media['id']}", headers=bob["headers"]).status_code == 410
    client.portal.call(purge_expired)
    assert not (media_dir() / media["id"]).exists()
    [message] = history(client, bob, chat)
    assert message["media"]["available"] is False  # the chat can say so


def test_an_expired_upload_cannot_be_sent(client):
    alice, _, chat = pair(client)
    media = upload(client, alice, chat, JPEG).json()
    expire(media["id"])
    assert send_with_media(client, alice, chat, media["id"]).status_code == 422


def test_delete_for_everyone_removes_the_file(client):
    from app.services.media_service import media_dir

    alice, bob, chat = pair(client)
    media = upload(client, alice, chat, JPEG).json()
    message = send_with_media(client, alice, chat, media["id"]).json()
    r = client.delete(
        f"/messages/{message['id']}", params={"for_everyone": "true"}, headers=alice["headers"]
    )
    assert r.status_code == 204, r.text
    assert not (media_dir() / media["id"]).exists()
    assert client.get(f"/media/{media['id']}", headers=bob["headers"]).status_code == 410
    [message] = history(client, bob, chat)
    assert message["media"] is None


def test_websocket_send_with_media_reaches_the_other_phone(client):
    alice, bob, chat = pair(client)
    media = upload(client, alice, chat, JPEG).json()
    with online(client, alice, bob) as (ws_a, ws_b):
        ws_a.send_json(
            {
                "type": "chat.send",
                "payload": {"conversation_id": chat, "client_id": "m1", "media_id": media["id"]},
            }
        )
        event = ws_b.receive_json()
        assert event["type"] == "chat.message"
        assert event["payload"]["message"]["media"]["kind"] == "image"


def test_reply_to_a_photo_says_it_was_a_photo(client):
    alice, bob, chat = pair(client)
    media = upload(client, alice, chat, JPEG).json()
    photo = send_with_media(client, alice, chat, media["id"]).json()
    r = client.post(
        "/messages/",
        json={"conversation_id": chat, "content": "Nice", "reply_to_id": photo["id"]},
        headers=bob["headers"],
    )
    assert r.json()["reply_to"]["media_kind"] == "image"


def test_files_with_no_database_row_are_cleaned_up(client):
    import os
    import time

    from app.services.media_service import media_dir, purge_expired

    stray = media_dir() / "not-a-known-file.part"
    stray.write_bytes(b"x")
    old = time.time() - timedelta(hours=2).total_seconds()
    os.utime(stray, (old, old))
    client.portal.call(purge_expired)
    assert not stray.exists()
