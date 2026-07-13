from pydantic import ValidationError
from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from app.websocket.connection_manager import manager
from app.schemas.signaling import SignalingMessage

router = APIRouter(
    tags=["Websocket"],
)


@router.websocket("/ws/{user_id}")
async def websocket_endpoint(websocket: WebSocket, user_id: str):
    await manager.connect(user_id, websocket)
    try:
        while True:
            data = await websocket.receive_json()
            try:
                signaling_msg = SignalingMessage(**data)
                recipient_id = signaling_msg.to
                
                if recipient_id and recipient_id in manager.active_connections:
                    await manager.active_connections[recipient_id].send_json({
                        "from": user_id,
                        "type": signaling_msg.type,
                        "payload": signaling_msg.payload,
                    })
            except ValidationError:
                pass
    except WebSocketDisconnect:
        manager.disconnect(user_id)
