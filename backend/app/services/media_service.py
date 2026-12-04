"""Photos and PDFs sent in chats.

Uploads go to MEDIA_DIR as files named by their id. A background task
deletes them after MEDIA_RETENTION_HOURS; the database row stays so the chat
can say the file is no longer on the server. Phones keep their own copy.
"""

import asyncio
import hashlib
import logging
import os
import re
from collections.abc import AsyncIterator
from datetime import timedelta
from pathlib import Path
from uuid import UUID, uuid4

from sqlalchemy import select

from app.core.config import settings
from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.conversation import Conversation
from app.models.media import MediaFile
from app.services.privacy import has_blocked

logger = logging.getLogger(__name__)

BACKEND_DIR = Path(__file__).resolve().parents[2]
PURGE_INTERVAL_SECONDS = 15 * 60
# A file on disk with no database row (its chat was deleted, or the upload
# failed half way) is removed once it is this old.
ORPHAN_GRACE = timedelta(hours=1)


class MediaError(Exception):
    def __init__(self, detail: str, status: int = 400):
        super().__init__(detail)
        self.detail = detail
        self.status = status


def media_dir() -> Path:
    path = Path(settings.MEDIA_DIR) if settings.MEDIA_DIR else BACKEND_DIR / "media"
    path.mkdir(parents=True, exist_ok=True)
    return path


def path_of(media: MediaFile) -> Path:
    return media_dir() / str(media.id)


def sniff(head: bytes) -> tuple[str, str] | None:
    """(kind, content type) from the first bytes, or None if not allowed."""
    if head.startswith(b"\xff\xd8\xff"):
        return "image", "image/jpeg"
    if head.startswith(bytes.fromhex("89504e470d0a1a0a")):
        return "image", "image/png"
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return "image", "image/webp"
    if head.startswith(b"%PDF-"):
        return "pdf", "application/pdf"
    return None


_UNSAFE = re.compile(r"[\x00-\x1f\x7f/\\]")


def clean_name(name: str | None) -> str | None:
    """A file name safe to show and to put in a header."""
    if not name:
        return None
    name = _UNSAFE.sub("_", os.path.basename(name.replace("\\", "/"))).strip()
    return name[:200] or None


async def conversation_of(db, conversation_id: UUID, user: UUID) -> Conversation:
    conversation = await db.get(Conversation, conversation_id)
    if conversation is None or user not in (
        conversation.participant_1_id,
        conversation.participant_2_id,
    ):
        raise MediaError("Conversation not found", status=404)
    return conversation


async def save_upload(
    db, user: UUID, conversation_id: UUID, chunks: AsyncIterator[bytes], name: str | None
) -> MediaFile:
    conversation = await conversation_of(db, conversation_id, user)
    other = (
        conversation.participant_2_id
        if conversation.participant_1_id == user
        else conversation.participant_1_id
    )
    if await has_blocked(db, user, other) or await has_blocked(db, other, user):
        raise MediaError("You can't send files in this chat", status=403)

    media_id = uuid4()
    part = media_dir() / f"{media_id}.part"
    digest, size, head = hashlib.sha256(), 0, b""
    try:
        with open(part, "wb") as out:
            async for chunk in chunks:
                size += len(chunk)
                if size > settings.MEDIA_MAX_BYTES:
                    mb = settings.MEDIA_MAX_BYTES // (1024 * 1024)
                    raise MediaError(f"File is larger than {mb} MB", status=413)
                if len(head) < 16:
                    head += chunk[: 16 - len(head)]
                digest.update(chunk)
                out.write(chunk)
        found = sniff(head)
        if found is None:
            raise MediaError("Send a photo (JPEG, PNG, WebP) or a PDF", status=415)
        kind, content_type = found
        now = utcnow()
        media = MediaFile(
            id=media_id,
            uploader_id=user,
            conversation_id=conversation_id,
            kind=kind,
            content_type=content_type,
            size=size,
            name=clean_name(name) if kind == "pdf" else None,
            sha256=digest.hexdigest(),
            created_at=now,
            expires_at=now + timedelta(hours=settings.MEDIA_RETENTION_HOURS),
        )
        os.replace(part, media_dir() / str(media_id))
    except BaseException:
        part.unlink(missing_ok=True)
        raise
    db.add(media)
    await db.commit()
    await db.refresh(media)
    return media


async def open_for(db, media_id: UUID, user: UUID) -> MediaFile:
    """The file, if [user] is in its chat and it is still on the server."""
    media = await db.get(MediaFile, media_id)
    if media is None:
        raise MediaError("File not found", status=404)
    await conversation_of(db, media.conversation_id, user)
    if not media.available or not path_of(media).exists():
        raise MediaError("This file is no longer on the server", status=410)
    return media


def remove_file(media: MediaFile) -> None:
    """Delete the bytes; the caller commits removed_at."""
    path_of(media).unlink(missing_ok=True)
    if media.removed_at is None:
        media.removed_at = utcnow()


async def purge_expired() -> int:
    """Delete files past their time, and files with no database row."""
    removed = 0
    async with AsyncSessionLocal() as db:
        expired = (
            await db.scalars(
                select(MediaFile).where(
                    MediaFile.removed_at.is_(None), MediaFile.expires_at <= utcnow()
                )
            )
        ).all()
        for media in expired:
            remove_file(media)
            removed += 1
        await db.commit()

        known = {str(i) for i in await db.scalars(select(MediaFile.id))}
    cutoff = (utcnow() - ORPHAN_GRACE).timestamp()
    for path in media_dir().iterdir():
        stem = path.name.removesuffix(".part")
        if stem in known and not path.name.endswith(".part"):
            continue
        try:
            if path.is_file() and path.stat().st_mtime < cutoff:
                path.unlink()
                removed += 1
        except OSError:
            pass
    return removed


async def purge_forever() -> None:
    while True:
        try:
            removed = await purge_expired()
            if removed:
                logger.info(f"media: removed {removed} old file(s)")
        except Exception:
            logger.exception("media purge failed")
        await asyncio.sleep(PURGE_INTERVAL_SECONDS)
