# PingMe

App-to-app calling and messaging. Built so a phone with **no SIM card, only Wi-Fi**, can call and message you, and you can reach it back.

- **Backend:** FastAPI, async SQLAlchemy, PostgreSQL, Alembic, JWT auth (argon2 passwords)
- **Mobile:** Flutter with `flutter_webrtc` for peer-to-peer voice calls
- **Signaling:** WebSocket relay for call setup (offer, answer, ICE candidates, call invites)

> Work in progress. See [docs/roadmap.md](docs/roadmap.md) for status and plans.

## Repository layout

```
backend/   FastAPI app, Alembic migrations, tests, Dockerfile
mobile/    Flutter app
docs/      Roadmap and project docs
```

## Quick start: backend

You need Python 3.11+ and PostgreSQL, or just Docker.

### Option A: Docker (easiest)

```bash
cp backend/.env.example backend/.env      # set SECRET_KEY and POSTGRES_PASSWORD
docker compose --env-file backend/.env up --build
```

API on http://localhost:8000, interactive docs at http://localhost:8000/docs. Migrations run automatically.

### Option B: local Python + Postgres

```bash
cd backend
python -m venv .venv
.venv\Scripts\activate          # Windows  (macOS/Linux: source .venv/bin/activate)
pip install -r requirements-dev.txt
cp .env.example .env            # point DATABASE_URL at your Postgres, set SECRET_KEY
alembic upgrade head
python run.py
```

`run.py` listens on `0.0.0.0:8000` so phones on the same Wi-Fi can reach it.

**Windows note:** async psycopg does not work with the default Windows event loop. `run.py` handles this. If you start uvicorn yourself, add `--loop asyncio:SelectorEventLoop`.

## Quick start: mobile

```bash
cd mobile
flutter pub get
flutter run                                              # Android emulator: works as is
flutter run --dart-define=SIGNALING_HOST=192.168.1.42    # real phone: your PC's Wi-Fi IP
```

The server address is set at build time, so nothing in the code changes when your IP does. The emulator default is `10.0.2.2` (the PC, seen from the emulator). For a real phone, pass your PC's Wi-Fi IP (`ipconfig` shows it), or save it once in a config file: see [mobile/config/README.md](mobile/config/README.md).

The app opens on a login screen: **Continue with Google**. Debug builds also show a developer email/password login, handy on emulators without a Google account. After signing in you land on your **chats**: start one with "New chat" and a username. Messages show sent / delivered / read ticks and "typing…". Chats are saved on the phone, so the app opens and shows them even with no connection, and messages typed offline wait (clock icon) and send when the connection is back, even if the app was closed in between. Signing out deletes the saved chats. Tap 📞 in a chat to call; incoming calls open a full-screen call screen wherever you are (Accept / Decline, then mute, speaker, timer). Recent calls are under 📞 on the chat list. Chat and calls share one connection to the server.

**Push notifications:** when the app is closed, an incoming call rings with Android's full-screen call screen (Accept / Decline work from the lock screen), an unanswered or cancelled call leaves a missed-call notice, and new messages show "New message from …" (never the text). The phone registers its push token after sign-in and removes it on sign-out. Without `google-services.json` the app still runs, with push off.

Google sign-in and push need `mobile/android/app/google-services.json` (git-ignored; keep a copy outside the repo) and `GOOGLE_CLIENT_IDS` in `backend/.env`. See [backend/README.md](backend/README.md#google-sign-in).

## Going live (phones outside your Wi-Fi)

```bash
python backend/scripts/go_live.py
```

This starts the server in live mode on port 8100 (reachable only through the tunnel, dev-only routes off), switches on **Tailscale Funnel**, and publishes the permanent address `https://<pc>.<tailnet>.ts.net` to Firebase Remote Config as `server_url`. The app reads that address at startup and follows changes while running. Ctrl+C stops the server and switches Funnel off.

One-time setup: install Tailscale, sign in, and enable Funnel for the tailnet (`tailscale funnel 8100` prints the approval link). Needs `FIREBASE_CREDENTIALS_FILE` in `backend/.env`.

`--tunnel cloudflare` uses a Cloudflare quick tunnel instead (no account; new address each time, and Cloudflare sometimes refuses new tunnels).

The dev server (`backend/run.py`, port 8000) is never put behind a tunnel. Apps built with `--dart-define=SIGNALING_HOST=…` keep using that host instead (Wi-Fi-only testing).

The PC has to stay on and awake while people use PingMe. Calls between very different networks may later need a TURN relay (`TURN_URLS` in `backend/.env`).

## Tests

```bash
cd backend
ruff check .
pytest                     # smoke tests, no database needed
```

API tests need an empty, disposable database:

```bash
TEST_DATABASE_URL=postgresql+psycopg://user:pass@localhost:5432/pingme_test pytest
```

Never point `TEST_DATABASE_URL` at your real database.

Mobile: `cd mobile && flutter analyze && flutter test`

CI runs all of this on every push and pull request (`.github/workflows/ci.yml`).

## Branches

- `main`: stable
- `develop`: integration branch, feature branches merge here first
- `feature/*`, `fix/*`, `chore/*`: one change per branch, merged by pull request

## License

See [LICENSE](LICENSE).
