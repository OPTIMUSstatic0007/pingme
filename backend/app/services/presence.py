"""Online / last seen.

"Online" means the user has a live /ws connection. Each time it opens or
closes we save last_seen_at.

A phone showing a chat asks to watch the other person:
    client  chat.watch    {user_id}    -> server replies chat.presence now,
                                          and again whenever it changes
    client  chat.unwatch  {user_id}
    server  chat.presence {user_id, online, last_seen_at}

Nobody sees anything when either person turned "Last seen & online" off,
or when either blocked the other.
"""

import logging
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.user import User
from app.services.privacy import blocked_either_way
from app.websocket.connection_manager import manager

logger = logging.getLogger(__name__)

# target user id -> ids of users whose open chat screen shows them
_watchers: dict[str, set[str]] = {}
MAX_WATCHED = 20  # per watcher; a phone shows one chat at a time


def _hidden(user_id: UUID) -> dict:
    return {"user_id": str(user_id), "online": False, "last_seen_at": None}


def _visible(user: User) -> dict:
    online = manager.is_online(str(user.id))
    return {
        "user_id": str(user.id),
        "online": online,
        "last_seen_at": None
        if online or user.last_seen_at is None
        else user.last_seen_at.isoformat(),
    }


async def presence_of(db: AsyncSession, viewer: User, target: User) -> dict:
    """What [viewer] may see about [target]."""
    if (
        not viewer.show_last_seen
        or not target.show_last_seen
        or await blocked_either_way(db, viewer.id, target.id)
    ):
        return _hidden(target.id)
    return _visible(target)


async def _tell(viewer_id: str, payload: dict) -> None:
    await manager.send_json(
        viewer_id, {"from": "server", "type": "chat.presence", "payload": payload}
    )


async def watch(viewer_id: UUID, target_id: UUID) -> None:
    viewer_key, target_key = str(viewer_id), str(target_id)
    watching = sum(viewer_key in w for w in _watchers.values())
    if watching >= MAX_WATCHED and viewer_key not in _watchers.get(target_key, set()):
        unwatch(viewer_id)  # a buggy client: start over rather than grow forever
    _watchers.setdefault(target_key, set()).add(viewer_key)

    async with AsyncSessionLocal() as db:
        viewer = await db.get(User, viewer_id)
        target = await db.get(User, target_id)
        if viewer is None or target is None:
            return
        payload = await presence_of(db, viewer, target)
    await _tell(viewer_key, payload)


def unwatch(viewer_id, target_id=None) -> None:
    """Stop watching one person, or everyone (target_id None, e.g. on disconnect)."""
    viewer_key = str(viewer_id)
    targets = [str(target_id)] if target_id is not None else list(_watchers)
    for target in targets:
        watchers = _watchers.get(target)
        if watchers is None:
            continue
        watchers.discard(viewer_key)
        if not watchers:
            del _watchers[target]


async def announce(user_id: str) -> None:
    """Save last seen and tell watchers the user's current state.

    Reads the live state at send time instead of taking "online" as an
    argument, so a quick disconnect + reconnect never ends up shown as offline.
    """
    try:
        uid = UUID(user_id)
    except ValueError:
        return  # dev route with a made-up id

    async with AsyncSessionLocal() as db:
        user = await db.get(User, uid)
        if user is None:
            return
        user.last_seen_at = utcnow()
        await db.commit()

        watchers = [w for w in _watchers.get(user_id, ()) if manager.is_online(w)]
        if not watchers:
            return
        sends = []
        for watcher_id in watchers:
            try:
                viewer = await db.get(User, UUID(watcher_id))
            except ValueError:
                continue
            if viewer is not None:
                sends.append((watcher_id, await presence_of(db, viewer, user)))

    for watcher_id, payload in sends:
        await _tell(watcher_id, payload)
