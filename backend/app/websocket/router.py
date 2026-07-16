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
    print(
        f"[WS] connected user={user_id!r} client={websocket.client} "
        f"extensions={websocket.headers.get('sec-websocket-extensions')!r} "
        f"protocol={websocket.headers.get('sec-websocket-protocol')!r} "
        f"active={list(manager.active_connections.keys())}"
    )
    try:
        while True:
            event = await websocket.receive()
            event_type = event["type"]
            if event_type == "websocket.disconnect":
                print(
                    f"[WS] peer-close user={user_id!r} "
                    f"code={event.get('code')} reason={event.get('reason')!r}"
                )
                break

            text_data = event.get("text")
            if text_data is None:
                binary_data = event.get("bytes")
                print(
                    f"[WS] unsupported-frame user={user_id!r} "
                    f"type={event_type!r} binaryBytes="
                    f"{len(binary_data) if binary_data is not None else None}"
                )
                await websocket.close(code=1003, reason="text JSON required")
                break

            print(
                f"[WS] inbound-frame user={user_id!r} utf8Bytes="
                f"{len(text_data.encode('utf-8'))}"
            )
            data = json.loads(text_data)
            print(f"[WS] {user_id} sent: {data.get('type', '?')} -> {data.get('to', '?')}")
            try:
                signaling_msg = SignalingMessage(**data)
                recipient_id = signaling_msg.to

                if recipient_id in manager.active_connections:
                    relay = {
                        "from": user_id,
                        "type": signaling_msg.type,
                        "payload": signaling_msg.payload,
                    }
                    recipient = manager.active_connections[recipient_id]
                    print(
                        f"[WS] outbound-frame from={user_id!r} to={recipient_id!r} "
                        f"utf8Bytes={len(json.dumps(relay, separators=(',', ':')).encode('utf-8'))}"
                    )
                    await recipient.send_json(relay)
                    print(
                        f"[WS] relay-complete type={signaling_msg.type} "
                        f"from={user_id!r} to={recipient_id!r}"
                    )
                else:
                    print(f"[WS] Recipient '{recipient_id}' not connected. Active: {list(manager.active_connections.keys())}")
            except ValidationError as e:
                print(f"[WS] ValidationError from {user_id}: {e}")
            except Exception as e:
                print(f"[WS] Unexpected error processing message from {user_id}: {e}")
                traceback.print_exc()
    except WebSocketDisconnect as exc:
        print(
            f"[WS] websocket-disconnect exception user={user_id!r} "
            f"code={exc.code} reason={exc.reason!r}"
        )
    except Exception as e:
        print(f"[WS] {user_id} connection error: {e}")
        traceback.print_exc()
    finally:
        removed = manager.disconnect(user_id, websocket)
        print(
            f"[WS] cleanup user={user_id!r} removed={removed} "
            f"active={list(manager.active_connections.keys())}"
        )
