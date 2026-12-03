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
| GET | `/users/me` | yes | Current user |
| POST | `/conversations/` | yes | Start (or reuse) a 1-to-1 conversation |
| GET | `/conversations/` | yes | List my conversations |
| GET | `/conversations/{id}` | yes | One conversation (participants only) |
| POST | `/messages/` | yes | Send a message |
| GET | `/messages/{conversation_id}` | yes | Messages in a conversation |
| PATCH | `/messages/{id}/read` | yes | Mark read |
| WS | `/ws/{user_id}` | **not yet** | Signaling relay |

Auth is a bearer token from `/auth/login`. WebSocket authentication is planned in Phase 1 of the roadmap.

## Signaling messages

Client to server:

```json
{"to": "<user id>", "type": "offer", "payload": {"sdp": "...", "type": "offer"}}
```

Server to recipient:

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
