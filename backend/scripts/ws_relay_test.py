"""
Minimal WebSocket test -- bypasses Flutter entirely.

Connects two Python WebSocket clients to the FastAPI server,
sends an SDP-shaped offer from client1 to client2, and checks
whether the message is relayed.

Usage:
    python backend/scripts/ws_relay_test.py

Requires: pip install websockets
The server must be running on localhost:8000.
"""

import asyncio
import json
import os
import websockets


FAKE_SDP = (
    "v=0\r\n"
    "o=- 1234567890 2 IN IP4 127.0.0.1\r\n"
    "s=-\r\n"
    "t=0 0\r\n"
    "a=group:BUNDLE audio\r\n"
    "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
    "c=IN IP4 0.0.0.0\r\n"
    "a=rtcp:9 IN IP4 0.0.0.0\r\n"
    "a=ice-ufrag:XXXX\r\n"
    "a=ice-pwd:YYYYYYYYYYYYYYYYYYYYYYYY\r\n"
    "a=fingerprint:sha-256 AA:BB:CC:DD\r\n"
    "a=setup:actpass\r\n"
    "a=mid:audio\r\n"
    "a=sendrecv\r\n"
    "a=rtpmap:111 opus/48000/2\r\n"
) * 10  # ~3000 bytes, similar to real SDP


async def main():
    base_url = os.environ.get("SIGNALING_WS_BASE", "ws://127.0.0.1:8000").rstrip("/")
    uri1 = f"{base_url}/ws/test_user1"
    uri2 = f"{base_url}/ws/test_user2"

    print("[TEST] Connecting client1 to %s..." % uri1)
    ws1 = await websockets.connect(uri1)
    print("[TEST] OK client1 connected")

    print("[TEST] Connecting client2 to %s..." % uri2)
    ws2 = await websockets.connect(uri2)
    print("[TEST] OK client2 connected")

    # Build the exact same message shape Flutter sends
    offer_msg = {
        "to": "test_user2",
        "type": "offer",
        "payload": {
            "sdp": FAKE_SDP,
            "type": "offer",
        },
    }

    encoded = json.dumps(offer_msg)
    print("[TEST] Sending offer from client1 (%d bytes)..." % len(encoded))
    await ws1.send(encoded)
    print("[TEST] OK Offer sent from client1")

    # Try to receive on client2 with a timeout
    print("[TEST] Waiting for message on client2...")
    try:
        response = await asyncio.wait_for(ws2.recv(), timeout=5.0)
        data = json.loads(response)
        print("[TEST] OK client2 received: type=%s, from=%s" % (data.get('type'), data.get('from')))
        print("[TEST] OK Payload size: %d bytes" % len(json.dumps(data.get('payload', {}))))
        print("")
        print("[TEST] ==============================")
        assert data == {
            "from": "test_user1",
            "type": "offer",
            "payload": offer_msg["payload"],
        }
        print("[TEST] PASS -- DIRECT FASTAPI/UVICORN RELAY WORKS")
        print("[TEST] ==============================")
        print("[TEST] This validates the backend path only; it does not test Android.")
    except asyncio.TimeoutError:
        print("[TEST] FAIL -- TIMEOUT, client2 received nothing after 5 seconds")
        print("")
        print("[TEST] ==============================")
        print("[TEST] FAIL -- DIRECT FASTAPI/UVICORN RELAY BROKEN")
        print("[TEST] ==============================")
        print("[TEST] The issue IS in the server.")

    await ws1.close()
    await ws2.close()
    print("[TEST] Done.")


if __name__ == "__main__":
    asyncio.run(main())
