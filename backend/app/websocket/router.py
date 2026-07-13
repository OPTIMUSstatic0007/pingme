from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from app.websocket.connection_manager import manager

router = APIRouter(
    tags=["Websocket"],
)


@router.websocket("/ws/{user_id}")
async def websocket_endpoint(websocket: WebSocket, user_id: str):
    await manager.connect(user_id, websocket)
    try:
        while True:
            data = await websocket.receive_json()
            recipient_id = data.get("to")
            if recipient_id and recipient_id in manager.active_connections:
                await manager.active_connections[recipient_id].send_json({
                    "from": user_id,
                    "message": data.get("message", ""),
                })
    except WebSocketDisconnect:
        manager.disconnect(user_id)
