"""Group chats: up to MAX_GROUP_MEMBERS people.

The creator is an admin. Admins add and remove people, make others admin and
rename the group. Anyone can leave. If the last admin leaves, the member who
joined earliest becomes admin; when the last member leaves, the group is gone.

Every change sends "chat.group_updated" {conversation_id} on /ws to everyone
affected, so phones refresh the chat list. An admin can also delete the group
for everyone ("chat.group_deleted", then "chat.group_updated" for older apps).
"""

from datetime import timedelta
from uuid import UUID

from sqlalchemy import select

from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.conversation import MAX_GROUP_MEMBERS, Conversation, ConversationMember
from app.models.media import MediaFile
from app.models.user import User
from app.services import media_service
from app.services.membership import member_row, members
from app.services.privacy import has_blocked
from app.websocket.connection_manager import manager

MAX_TITLE = 60


class GroupError(Exception):
    def __init__(self, detail: str, status: int = 400):
        super().__init__(detail)
        self.detail = detail
        self.status = status


def clean_title(title: str | None) -> str:
    title = " ".join((title or "").split())
    if not title:
        raise GroupError("Give the group a name", status=422)
    if len(title) > MAX_TITLE:
        raise GroupError(f"Group names can be up to {MAX_TITLE} characters", status=422)
    return title


async def _addable(db, actor: UUID, user_ids: list[UUID]) -> list[UUID]:
    """The people that can be added: real, active, and not blocking the actor."""
    wanted = list(dict.fromkeys(u for u in user_ids if u != actor))
    users = {
        u.id: u
        for u in (await db.scalars(select(User).where(User.id.in_(wanted)))).all()
    }
    for user_id in wanted:
        user = users.get(user_id)
        if user is None or not user.is_active or await has_blocked(db, user_id, actor):
            raise GroupError("User not found", status=404)
    return wanted


async def _group_for(
    db, conversation_id: UUID, user: UUID
) -> tuple[Conversation, ConversationMember]:
    conversation = await db.get(Conversation, conversation_id)
    row = await member_row(db, conversation_id, user) if conversation else None
    if conversation is None or not conversation.is_group or row is None:
        raise GroupError("Group not found", status=404)
    return conversation, row


def _need_admin(row: ConversationMember) -> None:
    if row.role != "admin":
        raise GroupError("Only group admins can do that", status=403)


async def _notify(conversation_id: UUID, user_ids) -> None:
    event = {
        "from": "server",
        "type": "chat.group_updated",
        "payload": {"conversation_id": str(conversation_id)},
    }
    for user_id in set(user_ids):
        await manager.send_json(str(user_id), event)


async def create_group(creator: UUID, title: str, member_ids: list[UUID]) -> UUID:
    title = clean_title(title)
    async with AsyncSessionLocal() as db:
        others = await _addable(db, creator, member_ids)
        if not others:
            raise GroupError("Add at least one person", status=422)
        if len(others) + 1 > MAX_GROUP_MEMBERS:
            raise GroupError(f"A group can have up to {MAX_GROUP_MEMBERS} people", status=422)
        conversation = Conversation(kind="group", title=title, created_by_id=creator)
        db.add(conversation)
        await db.flush()
        now = utcnow()
        db.add(ConversationMember(
            conversation_id=conversation.id, user_id=creator, role="admin", joined_at=now
        ))
        # A microsecond apart, so "joined earliest" follows the order people
        # were added (used when the last admin leaves).
        for i, user_id in enumerate(others, start=1):
            db.add(ConversationMember(
                conversation_id=conversation.id,
                user_id=user_id,
                role="member",
                joined_at=now + timedelta(microseconds=i),
            ))
        await db.commit()
        group_id = conversation.id
    await _notify(group_id, [creator, *others])
    return group_id


async def group_detail(conversation_id: UUID, user: UUID) -> dict:
    async with AsyncSessionLocal() as db:
        conversation, _ = await _group_for(db, conversation_id, user)
        return {"conversation": conversation, "members": await members(db, conversation_id)}


async def rename(conversation_id: UUID, user: UUID, title: str) -> None:
    title = clean_title(title)
    async with AsyncSessionLocal() as db:
        conversation, row = await _group_for(db, conversation_id, user)
        _need_admin(row)
        conversation.title = title
        conversation.updated_at = utcnow()
        await db.commit()
        everyone = [m.user_id for m in await members(db, conversation_id)]
    await _notify(conversation_id, everyone)


async def add_members(conversation_id: UUID, user: UUID, user_ids: list[UUID]) -> None:
    async with AsyncSessionLocal() as db:
        conversation, row = await _group_for(db, conversation_id, user)
        _need_admin(row)
        current = {m.user_id for m in await members(db, conversation_id)}
        new = [u for u in await _addable(db, user, user_ids) if u not in current]
        if not new:
            return
        if len(current) + len(new) > MAX_GROUP_MEMBERS:
            raise GroupError(f"A group can have up to {MAX_GROUP_MEMBERS} people", status=422)
        now = utcnow()
        for i, user_id in enumerate(new):
            db.add(ConversationMember(
                conversation_id=conversation_id,
                user_id=user_id,
                role="member",
                joined_at=now + timedelta(microseconds=i),
            ))
        conversation.updated_at = now
        await db.commit()
    await _notify(conversation_id, current | set(new))


async def remove_member(conversation_id: UUID, user: UUID, target: UUID) -> None:
    """An admin removes someone, or anyone removes themselves (leave)."""
    async with AsyncSessionLocal() as db:
        conversation, row = await _group_for(db, conversation_id, user)
        if target != user:
            _need_admin(row)
        target_row = await member_row(db, conversation_id, target)
        if target_row is None:
            raise GroupError("Not in this group", status=404)
        everyone = [m.user_id for m in await members(db, conversation_id)]
        await db.delete(target_row)
        await db.flush()

        left = await members(db, conversation_id)
        if not left:
            await db.delete(conversation)  # messages go with it
        elif not any(m.role == "admin" for m in left):
            left[0].role = "admin"  # earliest to join
        if left:
            conversation.updated_at = utcnow()
        await db.commit()
    await _notify(conversation_id, everyone)


async def delete_group(conversation_id: UUID, user: UUID) -> None:
    """An admin deletes the group, its members and its messages for everyone."""
    async with AsyncSessionLocal() as db:
        conversation, row = await _group_for(db, conversation_id, user)
        _need_admin(row)
        everyone = [m.user_id for m in await members(db, conversation_id)]
        files = [
            media_service.path_of(media)
            for media in (
                await db.scalars(
                    select(MediaFile).where(MediaFile.conversation_id == conversation_id)
                )
            ).all()
        ]
        await db.delete(conversation)  # members, messages and file rows go with it
        await db.commit()
    # Only once the group is really gone, so a failed delete keeps its files.
    for path in files:
        path.unlink(missing_ok=True)
    event = {
        "from": "server",
        "type": "chat.group_deleted",
        "payload": {"conversation_id": str(conversation_id)},
    }
    for member in set(everyone):
        await manager.send_json(str(member), event)
    await _notify(conversation_id, everyone)


async def set_role(conversation_id: UUID, user: UUID, target: UUID, role: str) -> None:
    if role not in ("admin", "member"):
        raise GroupError("Role must be admin or member", status=422)
    async with AsyncSessionLocal() as db:
        _, row = await _group_for(db, conversation_id, user)
        _need_admin(row)
        target_row = await member_row(db, conversation_id, target)
        if target_row is None:
            raise GroupError("Not in this group", status=404)
        if role == "member" and target_row.role == "admin":
            admins = [m for m in await members(db, conversation_id) if m.role == "admin"]
            if len(admins) == 1:
                raise GroupError("A group needs at least one admin", status=422)
        target_row.role = role
        await db.commit()
        everyone = [m.user_id for m in await members(db, conversation_id)]
    await _notify(conversation_id, everyone)
