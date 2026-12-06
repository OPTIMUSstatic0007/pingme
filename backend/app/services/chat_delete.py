"""'Delete chat' from a person's own list.

Direct chats: everything up to now is hidden for that person only (a row in
conversation_clears); a new message brings the chat back with just the new
messages. The other person keeps their copy.
"""

from uuid import UUID

from sqlalchemy.dialects.postgresql import insert

from app.core.time import utcnow
from app.database.session import AsyncSessionLocal
from app.models.conversation import Conversation, ConversationClear
from app.services.membership import is_member
from app.websocket.connection_manager import manager


class ChatDeleteError(Exception):
    def __init__(self, detail: str, status: int = 400):
        super().__init__(detail)
        self.detail = detail
        self.status = status


async def clear_chat(user: UUID, conversation_id: UUID) -> None:
    async with AsyncSessionLocal() as db:
        conversation = await db.get(Conversation, conversation_id)
        if conversation is None or not await is_member(db, conversation, user):
            raise ChatDeleteError("Conversation not found", status=404)
        now = utcnow()
        await db.execute(
            insert(ConversationClear)
            .values(user_id=user, conversation_id=conversation_id, cleared_at=now)
            .on_conflict_do_update(
                index_elements=["user_id", "conversation_id"], set_={"cleared_at": now}
            )
        )
        await db.commit()
    # My other phones drop it too.
    await manager.send_json(
        str(user),
        {
            "from": "server",
            "type": "chat.cleared",
            "payload": {"conversation_id": str(conversation_id)},
        },
    )
