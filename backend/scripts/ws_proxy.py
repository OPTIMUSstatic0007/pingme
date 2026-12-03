"""
Debug proxy: logs every WebSocket frame between a client and the server.

Usage:
    python backend/scripts/ws_proxy.py

Point the app at ws://<host>:8001; frames are forwarded to localhost:8000.
Requires: pip install websockets
"""

import asyncio
import websockets

async def handle_client(client_ws):
    path = client_ws.request.path
    print(f"[PROXY] Client connected on {path}")
    server_ws = await websockets.connect(f"ws://localhost:8000{path}")
    print(f"[PROXY] Connected to server {path}")
    
    async def c2s():
        try:
            async for msg in client_ws:
                print(f"[PROXY] C->S ({len(msg)} bytes): {msg[:200]!r}...")
                await server_ws.send(msg)
        except Exception as e:
            print(f"[PROXY] C->S error: {e}")
        finally:
            await server_ws.close()

    async def s2c():
        try:
            async for msg in server_ws:
                print(f"[PROXY] S->C ({len(msg)} bytes): {msg[:200]!r}...")
                await client_ws.send(msg)
        except Exception as e:
            print(f"[PROXY] S->C error: {e}")
        finally:
            await client_ws.close()

    await asyncio.gather(c2s(), s2c())
    print(f"[PROXY] Connection closed for {path}")

async def main():
    server = await websockets.serve(handle_client, "0.0.0.0", 8001)
    print("[PROXY] Listening on ws://0.0.0.0:8001")
    await server.wait_closed()

asyncio.run(main())
