# PingMe

App-to-app calling and messaging. Built so a phone with **no SIM card, only Wi-Fi**, can call and message you, and you can reach it back. When there is no internet at all, phones on the same Wi-Fi or hotspot, or simply near each other, can still chat.

- **Backend:** FastAPI, async SQLAlchemy, PostgreSQL, Alembic, JWT auth (argon2 passwords, Google sign-in)
- **Mobile:** Flutter (Android) with `flutter_webrtc` for peer-to-peer voice and video calls
- **Real time:** one WebSocket per phone carries chat, typing, presence and call signaling
- **Push:** Firebase Cloud Messaging rings the phone and shows message notices when the app is closed
- **Hosting:** runs on a spare Android phone (Termux) behind Tailscale Funnel, zero monthly cost

See [docs/roadmap.md](docs/roadmap.md) for status and plans.

## Features

**Chat**
- One-to-one chats and **groups of up to 10** with admins (add, remove, rename; anyone can leave)
- Sent / delivered / read ticks, "typing…", online and last seen
- Reply to a message, delete for me, delete for everyone (own messages, within 1 hour)
- **Photos and PDFs**, kept on the server for 48 hours and then deleted
- Chats are saved on the phone: the app opens offline and messages typed offline send later, even after the app was closed

**Calls**
- Voice and video calls (480p / 720p / 1080p), camera on/off mid-call
- Incoming calls ring with Android's full-screen call screen, also from the lock screen
- Proximity sensor turns the screen off during voice calls; leave the call screen without hanging up
- TURN relay fallback for networks where a direct connection fails (ExpressTURN first, Metered as backup)
- Call history

**People and privacy**
- Add people by username, by **QR code**, or with **Add nearby** (Bluetooth, no typing)
- Profile photo and about, read receipts on/off, photo visibility, last seen on/off
- Block users, sign out everywhere, delete account
- Per-phone Ed25519 identity keys: every message is signed, and you can compare security codes

**No internet**
- **Same Wi-Fi or hotspot:** phones find each other (mDNS) and chat and call directly, encrypted, with no server
- **Nearby:** chat over Bluetooth / Wi-Fi Direct with Google Nearby Connections
- Messages sent while offline match up with the server copy when the internet is back

## Repository layout

```
backend/   FastAPI app, Alembic migrations, tests, Dockerfile, go_live script
mobile/    Flutter app
deploy/    Scripts for the phone server (termux/) and the PC backup pull (pc/)
docs/      Roadmap, architecture, API, database, backups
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

Optional settings in `backend/.env`: `FIREBASE_CREDENTIALS_FILE` (push), `GOOGLE_CLIENT_IDS` (Google sign-in), `TURN_PRIMARY_*` and `TURN_*` (call relay), `MEDIA_DIR` (where photos and PDFs are stored). See [backend/README.md](backend/README.md).

## Quick start: mobile

```bash
cd mobile
flutter pub get
flutter run                                              # Android emulator: works as is
flutter run --dart-define=SIGNALING_HOST=192.168.1.42    # real phone on your Wi-Fi: your PC's IP
```

The emulator default is `10.0.2.2` (the PC, seen from the emulator). For a real phone, pass your PC's Wi-Fi IP (`ipconfig` shows it), or save it once in a config file: see [mobile/config/README.md](mobile/config/README.md).

Builds made **without** `SIGNALING_HOST` read the live server address from Firebase Remote Config (`server_url`) at startup and follow changes while running. That is how release builds find the server.

```bash
flutter build apk --release      # live build, uses Remote Config
```

The app opens on **Continue with Google**. Debug builds also show a developer email/password login, handy on emulators without a Google account.

Google sign-in, push and Remote Config need `mobile/android/app/google-services.json` (git-ignored; keep a copy outside the repo). Without it the app still runs, with push off. See [backend/README.md](backend/README.md#google-sign-in).

## Hosting

### On a spare Android phone (current setup)

The live server runs on an old phone in [Termux](https://termux.dev): PostgreSQL, the FastAPI server on `127.0.0.1:8100`, and Tailscale (under `proot`) with Funnel giving it a permanent public `https://<device>.<tailnet>.ts.net` address. The scripts are in [`deploy/termux/`](deploy/termux):

- `start.sh` starts everything and is safe to run again; cron reruns it every 5 minutes
- `boot-start-pingme.sh` is the Termux:Boot hook (set Termux and Termux:Boot to *Unrestricted* battery, or Android may skip it after a reboot)
- `backup.sh` runs the nightly backup
- `crontab.txt` holds the cron entries

Deploying new backend code: copy `backend/` to the phone, run `alembic upgrade head` in its venv, and restart the server.

### On a PC

```bash
python backend/scripts/go_live.py
```

Starts the server in live mode on port 8100 (dev-only routes off), switches on **Tailscale Funnel**, and publishes the address to Remote Config as `server_url`. Ctrl+C stops the server and switches Funnel off. `--tunnel cloudflare` uses a Cloudflare quick tunnel instead (no account, new address each time). The dev server (`run.py`, port 8000) is never put behind a tunnel.

Only one server should publish `server_url` at a time.

### Backups

Every night the server dumps the database, checks that the dump restores, encrypts it with [age](https://age-encryption.org) and keeps 7 daily, 4 weekly and 3 monthly copies. A PC task pulls them, and they are also uploaded to Google Drive. See [docs/backups.md](docs/backups.md).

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
