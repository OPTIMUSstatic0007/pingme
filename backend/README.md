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
| POST | `/auth/refresh` | refresh token | Swap a refresh token for a new pair (each works once) |
| POST | `/auth/logout` | refresh token | End that session |
| GET | `/users/me` | yes | Current user |
| POST | `/conversations/` | yes | Start (or reuse) a 1-to-1 conversation |
| GET | `/conversations/` | yes | List my conversations |
| GET | `/conversations/{id}` | yes | One conversation (participants only) |
| POST | `/messages/` | yes | Send a message |
| GET | `/messages/{conversation_id}` | yes | Messages in a conversation |
| PATCH | `/messages/{id}/read` | yes | Mark read (recipient only) |
| WS | `/ws` | yes | Signaling relay |
| WS | `/ws/{user_id}` | **no** | Dev only, exists when `ALLOW_INSECURE_DEV_WS=true` |

Auth is a bearer token from `/auth/login`. Access tokens last `ACCESS_TOKEN_EXPIRE_MINUTES` (15). When one expires, call `/auth/refresh` with the refresh token and store the new pair. Reusing an old refresh token logs that session out everywhere.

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

## Migrations

```bash
alembic revision --autogenerate -m "describe change"
alembic upgrade head
```

## Debug scripts

- `python scripts/ws_relay_test.py`: two Python clients test the relay against a running server
- `python scripts/ws_proxy.py`: logs every frame between the app (port 8001) and the server (port 8000)
