from typing import Dict

from fastapi import WebSocket


class ConnectionManager:
    def __init__(self):
        # active_connections = { user_id: websocket }
        self.active_connections: Dict[str, WebSocket] = {}

    async def connect(self, user_id: str, websocket: WebSocket):
        await websocket.accept()
        self.active_connections[user_id] = websocket

    def disconnect(self, user_id: str, websocket: WebSocket) -> bool:
        """Remove this exact connection without evicting a newer same-ID peer."""
        if self.active_connections.get(user_id) is websocket:
            del self.active_connections[user_id]
            return True
        return False

    async def send_personal_message(self, message: str, user_id: str):
        if user_id in self.active_connections:
            websocket = self.active_connections[user_id]
            await websocket.send_text(message)

    async def broadcast(self, message: str):
        for connection in self.active_connections.values():
            await connection.send_text(message)

manager = ConnectionManager()
