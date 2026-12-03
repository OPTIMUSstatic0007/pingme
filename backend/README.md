# PingMe backend

FastAPI service for auth, conversations, messages and WebRTC call signaling.

Setup and running: see the [root README](../README.md).

## Structure

```
app/
  api/            HTTP routers (auth, users, conversations, messages)
  core/           settings, security (JWT, hashing), dependencies, logging
  database/       SQLAlchemy base and async session
  models/         ORM models
  repositories/   database queries
  schemas/        Pydantic request/response models
  services/       business logic
  websocket/      /ws signaling relay and connection manager
alembic/          migrations
scripts/          debug tools (WebSocket proxy, relay test)
tests/            pytest suite
run.py            development server
```

## Endpoints

| Method | Path | Auth | Purpose |
|---|---|---|---|
| GET | `/` | no | Welcome message |
| GET | `/health` | no | API + database check |
| POST | `/auth/register` | no | Create account |
| POST | `/auth/login` | no | Get access + refresh tokens |
| POST | `/auth/google` | Google ID token | Sign in or sign up with Google (`{"id_token"}`); `is_new_user` is true the first time |
| POST | `/auth/refresh` | refresh token | Swap a refresh token for a new pair (each works once) |
| POST | `/auth/logout` | refresh token | End that session |
| GET | `/users/me` | yes | Current user |
| GET | `/users/lookup?username=` | yes | Find someone by exact username (id, username, display name; never email) |
| PATCH | `/users/me` | yes | Change `username` (409 if taken) or `display_name` |
| POST | `/conversations/` | yes | Start (or reuse) a 1-to-1 conversation |
| GET | `/conversations/` | yes | Chat list: newest activity first, with `other_user`, `last_message`, `unread_count` |
| GET | `/conversations/{id}` | yes | One conversation (participants only) |
| POST | `/messages/` | yes | Send a message (optional `client_id` makes retries safe). Prefer `chat.send` on `/ws` |
| GET | `/messages/{conversation_id}` | yes | Newest page (`limit`, default 50); older pages with `before=<message id>` |
| PATCH | `/messages/{id}/read` | yes | Mark read up to this message (recipient only); the sender is told live |
| GET | `/calls/ice-servers` | yes | STUN/TURN servers for `RTCPeerConnection` (fetch before each call) |
| POST | `/calls/{call_id}/decline` | yes | Decline a ringing call from the lock-screen call UI (no `/ws` needed); the caller gets `reject` with reason `declined` |
| GET | `/calls/history` | yes | My calls, newest first (`limit`, `before` for paging) |
| POST | `/devices/` | yes | Save this phone's Firebase push token (`{"token", "platform"}`) |
| DELETE | `/devices/` | yes | Stop pushes to this phone |
| WS | `/ws` | yes | Signaling relay |
| WS | `/ws/{user_id}` | **no** | Dev only, exists when `ALLOW_INSECURE_DEV_WS=true` |

Auth is a bearer token from `/auth/login`. Access tokens last `ACCESS_TOKEN_EXPIRE_MINUTES` (15). When one expires, call `/auth/refresh` with the refresh token and store the new pair. Reusing an old refresh token logs that session out everywhere.

## Google sign-in

The app's "Continue with Google" button gets an ID token from Google (with the Web client ID as `serverClientId`) and sends it to `POST /auth/google`. The server checks Google's signature, that the token was issued for one of `GOOGLE_CLIENT_IDS`, and that the email is verified. It then:

- signs in the account linked to that Google ID, or
- links Google to an existing account with the same email, or
- creates an account (username from the email, e.g. `aditya.k`, changeable with `PATCH /users/me`).

The response holds normal PingMe tokens, so refresh, logout and `/ws` work the same as with a password. Google-only accounts have no password, so `/auth/login` refuses them.

## Security limits

| What | Limit | Response |
|---|---|---|
| Register | 10 per 10 min per IP | 429 + `Retry-After` |
| Login | 20 per min per IP; 5 failures per email + IP locks for 15 min | 429 |
| Refresh / logout | 30 per min per IP | 429 |
| Send message | 60 per min per user | 429 |
| New conversation | 30 per min per user | 429 |
| WebSocket messages | 120 per 10 s per connection | close 1008 |
| WebSocket frame size | 64 KB | close 1009 |
| Message text | 1 to 4000 characters | 422 |

Limits are kept in memory, so they reset when the server restarts. Behind Cloudflare Tunnel, set `TRUST_PROXY_HEADERS=true` so limits use the real client IP.

## Signaling messages

Connect to `/ws` and authenticate in one of two ways:

- Header: `Authorization: Bearer <access token>` (the Flutter app can do this with `WebSocket.connect(url, headers: ...)`)
- First frame within 10 seconds: `{"type": "auth", "token": "<access token>"}`

The server answers `{"from": "server", "type": "connected", "payload": {"user_id": "<your id>"}}`. A missing or bad token closes the socket with code `4401`.

Client to server:

```json
{"to": "<user id>", "type": "offer", "payload": {"sdp": "...", "type": "offer"}}
```

Server to recipient (`from` is always the sender's authenticated ID):

```json
{"from": "<user id>", "type": "offer", "payload": {"sdp": "...", "type": "offer"}}
```

Types: `offer`, `answer`, `ice-candidate`, `call`, `accept`, `reject`, `cancel`, `hangup`, `call-start`, `call-end`.

## Real-time chat

Chat runs on the same `/ws` connection as calls (signed-in accounts only). Every message is saved first, then delivered.

Phone → server:

| Frame | Payload | Meaning |
|---|---|---|
| `chat.send` | `conversation_id`, `client_id` (made by the phone, 1-64 chars), `content` | Send. Re-sending the same `client_id` never creates a duplicate |
| `chat.delivered` | `message_ids` (up to 500) | "These messages are on my phone" |
| `chat.read` | `conversation_id`, `up_to_message_id` | "I have read everything up to here" |
| `chat.typing` | `conversation_id`, `typing` (true/false) | Typing indicator (not stored) |

Server → phone:

| Event | To | Payload | Tick |
|---|---|---|---|
| `chat.sent` | sender | `client_id`, `message` | one tick (saved) |
| `chat.message` | recipient (`from` = sender) | `message` | |
| `chat.delivered` | sender | `conversation_id`, `message_ids` | two ticks |
| `chat.read` | sender | `conversation_id`, `up_to_message_id`, `read_at` | read |
| `chat.typing` | recipient (`from` = typist) | `conversation_id`, `typing` | |
| `chat.error` | sender | `detail`, `client_id` if known | |

A message object has `id`, `conversation_id`, `sender_id`, `content`, `client_id`, `created_at`, `delivered_at`, `read_at`.

- If the recipient is offline, they get a `new_message` push (without the text). When their app connects, every message not yet marked delivered is sent to it as `chat.message`, oldest first. The app answers with `chat.delivered`, so nothing is sent twice.
- `chat.send` shares the 60 messages/minute limit with `POST /messages`.

## How the server follows a call

The server tracks every call (`app/websocket/call_tracker.py`) and writes it to the `calls` table.

1. Caller sends `call`. The callee receives it with `payload.call_id` and `payload.caller_name` added. Send `{"video": true}` in the payload for a video call.
2. Callee sends `accept` or `reject`; caller can `cancel` while it rings.
3. `offer`, `answer` and `ice-candidate` are **only relayed between two people in the same call**. Anything else is dropped. An ICE restart is just a new `offer` during the call.
4. Either side sends `hangup`.

The server sends these notices itself. They use the types the app already handles, with `from` set to the other person and a `reason`:

| Situation | Caller receives | Callee receives |
|---|---|---|
| Callee already in a call | `reject`, reason `busy` | nothing (shows as missed in history) |
| Callee offline | `reject`, reason `unavailable` | nothing (missed) |
| No answer in `CALL_RING_TIMEOUT_SECONDS` (45) | `reject`, reason `no-answer` | `cancel`, reason `no-answer` |
| Caller already in another call | `reject`, reason `already-in-call` | nothing |
| Other side's connection drops mid-call | `hangup`, reason `disconnected` | `hangup`, reason `disconnected` |

Call statuses in history: `ringing`, `active`, `ended`, `rejected`, `cancelled`, `missed`, `busy`, `unavailable`, `failed`. Incoming calls you never answered have `missed: true`. Live calls are kept in memory, so on restart the server marks calls still ringing or active as `failed`.

## Push notifications (Firebase)

Set `FIREBASE_CREDENTIALS_FILE` to the Firebase service-account JSON (kept outside the repo). Without it, push is off and offline callees are reported as `unavailable`.

The app registers its token with `POST /devices/` after login and whenever Firebase gives it a new one. It sends `device_token` with `/auth/logout` so the phone stops getting pushes. Tokens Firebase reports as dead are deleted automatically.

Pushes the server sends (all values are strings):

| `data.type` | When | Other fields | App should |
|---|---|---|---|
| `incoming_call` | Call to a user with no open connection | `call_id`, `caller_id`, `caller_name`, `is_video` | Show the full-screen incoming-call UI and connect to `/ws`; the server then delivers the waiting `call` message. Decline on that screen calls `POST /calls/{call_id}/decline` |
| `call_ended` | That call was cancelled or not answered before the app connected | `call_id`, `caller_id`, `outcome` (`cancelled` / `missed`) | Stop ringing; show a missed-call notification |
| `new_message` | Message to a user with no open connection | `conversation_id`, `message_id`, `sender_id` | Shows as a notification ("New message from ..."); the text is never sent through Google |

Call pushes are high priority with a time-to-live of `CALL_RING_TIMEOUT_SECONDS`. If no phone accepts the push, the caller gets `reject` with reason `unavailable` straight away.

## TURN (call relay)

`GET /calls/ice-servers` returns STUN by default. To add TURN, set `TURN_URLS` plus either:

- `TURN_SECRET`, the same value as coturn's `static-auth-secret`. The server then hands out credentials that expire after `TURN_CREDENTIAL_TTL_SECONDS` (12 h), so nothing permanent ships in the app.
- `TURN_USERNAME` / `TURN_PASSWORD` for a hosted free TURN service. Only logged-in users get them.

## Migrations

```bash
alembic revision --autogenerate -m "describe change"
alembic upgrade head
```

## Debug scripts

- `python scripts/ws_relay_test.py`: two Python clients test the relay against a running server
- `python scripts/ws_proxy.py`: logs every frame between the app (port 8001) and the server (port 8000)
