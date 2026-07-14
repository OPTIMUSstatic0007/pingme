import json
import traceback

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
    print(f"[WS] {user_id} connected. Active: {list(manager.active_connections.keys())}")
    try:
        while True:
            text_data = await websocket.receive_text()
            data = json.loads(text_data)
            print(f"[WS] {user_id} sent: {data.get('type', '?')} -> {data.get('to', '?')}")
            try:
                signaling_msg = SignalingMessage(**data)
                recipient_id = signaling_msg.to

                if recipient_id in manager.active_connections:
                    await manager.active_connections[recipient_id].send_json({
                        "from": user_id,
                        "type": signaling_msg.type,
                        "payload": signaling_msg.payload,
                    })
                    print(f"[WS] Relayed {signaling_msg.type} from {user_id} -> {recipient_id}")
                else:
                    print(f"[WS] Recipient '{recipient_id}' not connected. Active: {list(manager.active_connections.keys())}")
            except ValidationError as e:
                print(f"[WS] ValidationError from {user_id}: {e}")
            except Exception as e:
                print(f"[WS] Unexpected error processing message from {user_id}: {e}")
                traceback.print_exc()
    except WebSocketDisconnect:
        manager.disconnect(user_id)
        print(f"[WS] {user_id} disconnected. Active: {list(manager.active_connections.keys())}")
    except Exception as e:
        manager.disconnect(user_id)
        print(f"[WS] {user_id} connection error: {e}")
        traceback.print_exc()
