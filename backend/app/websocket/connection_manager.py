import logging
from typing import Dict

from fastapi import WebSocket

logger = logging.getLogger(__name__)


class ConnectionManager:
    def __init__(self):
        # active_connections = { user_id: websocket }
        self.active_connections: Dict[str, WebSocket] = {}

    async def connect(self, user_id: str, websocket: WebSocket, *, accept: bool = True):
        if accept:
            await websocket.accept()
        self.active_connections[user_id] = websocket

    def disconnect(self, user_id: str, websocket: WebSocket) -> bool:
        """Remove this exact connection without evicting a newer same-ID peer."""
        if self.active_connections.get(user_id) is websocket:
            del self.active_connections[user_id]
            return True
        return False

    def is_online(self, user_id: str) -> bool:
        return user_id in self.active_connections

    async def send_json(self, user_id: str, message: dict) -> bool:
        """Send to the user's live connection. False if offline or the send failed."""
        websocket = self.active_connections.get(user_id)
        if websocket is None:
            return False
        try:
            await websocket.send_json(message)
            return True
        except Exception:
            logger.exception(f"failed to send {message.get('type')} to {user_id!r}")
            return False

    async def send_personal_message(self, message: str, user_id: str):
        if user_id in self.active_connections:
            websocket = self.active_connections[user_id]
            await websocket.send_text(message)


manager = ConnectionManager()
