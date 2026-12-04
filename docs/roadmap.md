# PingMe Roadmap

PingMe is an app-to-app calling and messaging app. The core use case: a person whose phone has **no SIM card, only Wi-Fi**, can call and message you, and you can call and message them, as long as both have PingMe installed.

**Budget rule for V1: zero spend.** Everything in V1 runs on free tiers or on our own server. Anything that needs paid storage or paid accounts moves to V2.

_Last updated: 3 Dec 2026 (live through Cloudflare Tunnel)_

---

## Current status (branch `develop`)

| Area | Status |
|---|---|
| Auth: register, login, `GET /users/me` | Done |
| Refresh tokens stored (hashed) | Half done: no `/auth/refresh`, no logout |
| Conversations (1-to-1): create, list, get | Done (REST) |
| Messages: send, list, mark read | Done (REST only, not real-time) |
| WebSocket signaling relay `/ws/{user_id}` | Done, **no authentication** |
| WebRTC mic, PeerConnection, offer/answer | Done |
| ICE candidate exchange, P2P audio | Done (`feature/ice-candidates`) |
| Call invitation: call / accept / reject / cancel | Done (`feature/call-lifecycle`) |
| Hangup, cleanup, audio routing | Done (`feature/sprint-7.2-call-cleanup`) |
| In-call controls, call timer (Sprint 7.3) | In progress, uncommitted |
| App UI (login, chats, contacts) | Not started (test screens only) |
| Push notifications / ring when app closed | Not started |
| README, docker-compose, CI, tests | Done (Phase 0) |

`main` is behind `develop`. Merge `develop` into `main` once Phase 0 is merged.

---

## Phase 0: Fix the foundation

Goal: anyone can clone the repo and run it.

- [ ] Finish and commit Sprint 7.3 (in-call controls, `call_timer.dart`)
- [x] Add `PyJWT` and `websockets` to `requirements.txt`; drop unused `python-jose`, `loguru`, `redis`, `python-multipart`
- [x] `requirements.txt` saved as UTF-8 with direct dependencies only; duplicate root file removed
- [x] Remove Windows-only pins (`win32_setctime`)
- [x] Rename `_init_.py` files to `__init__.py` and add missing package files
- [x] Load `.env` by absolute path so the server starts from any folder
- [x] `run.py` uses the selector event loop (async psycopg fails on the default Windows loop)
- [x] Write `README.md`, `backend/README.md`, `.env.example`
- [x] `docker-compose.yml` (Postgres + backend) and `backend/Dockerfile`
- [x] Debug scripts moved to `backend/scripts/`; `mobile/android/build/` untracked
- [x] Backend logging (`core/logging.py`) instead of `print()`
- [ ] Flutter logging instead of `print()` (111 analyzer infos, mostly `avoid_print`)
- [x] Fix the broken Flutter `widget_test.dart`
- [x] Backend tests (pytest: smoke + API flow) and ruff lint
- [x] CI on GitHub Actions: backend lint + tests on Postgres, `flutter analyze` + `flutter test`, Docker build
- [ ] Merge `develop` into `main`

## Phase 1: Security baseline

Goal: no one can pretend to be another user, read others' data, or crash the server.

- [x] **WebSocket auth**: `/ws` takes the access token (header or first frame); the user ID comes from the token, never the URL
- [x] Old `/ws/{user_id}` kept only behind `ALLOW_INSECURE_DEV_WS` (off by default) until the app has login
- [x] Mobile app switches to `/ws` with a token
- [x] `mark_message_read`: only the recipient can mark a message read
- [x] Unique constraint on the conversation pair (smaller UUID first); existing duplicates merged
- [x] `POST /auth/refresh` with **refresh token rotation** and reuse detection (token families)
- [x] `POST /auth/logout` (revokes the session; push token removal comes with Phase 3)
- [x] `type` claim in JWTs (`access` / `refresh`) plus `jti`
- [x] Use `REFRESH_TOKEN_EXPIRE_DAYS` from config
- [x] Reject `is_active = false` users at login, refresh and token check
- [x] Message `content` limits (1 to 4000 chars), 64 KB WebSocket frame limit
- [x] Bad JSON on the socket is ignored instead of killing the connection
- [x] Rate limiting (in-memory): register, login, refresh, logout, message send, new conversations, WebSocket messages
- [x] Login lockout: 5 failures per email + IP in 15 minutes
- [x] Timezone-aware timestamps everywhere (`timestamptz`)
- [x] Fix overlapping SQLAlchemy relationships
- [x] CORS locked to `CORS_ORIGINS` (empty by default)
- [x] `SECRET_KEY` must be 32+ random characters
- [ ] Production runs only on HTTPS / WSS (comes with Cloudflare Tunnel, Phase 8)
- [x] Security tests for each item above (39 backend tests)

## Phase 2: Finish calling

Server side (done):
- [x] `GET /calls/ice-servers`: STUN + TURN, with short-lived TURN credentials (coturn `use-auth-secret`) or a hosted service's login; nothing hardcoded in the app
- [x] Server tracks each call: ring, accept, reject, cancel, hangup
- [x] Call timeout: no answer in 45 s becomes a missed call; both sides are told
- [x] Busy handling: a second caller gets `reject` with reason `busy`
- [x] Offline callee: caller gets `reject` with reason `unavailable` (Phase 3 push will ring the phone instead)
- [x] Peer drops mid-call: the other side gets `hangup` with reason `disconnected`
- [x] Offer/answer/ICE only relayed between two people in the same call (blocks spam)
- [x] Call history table + `GET /calls/history` (missed, incoming, outgoing, duration, paging)
- [x] Calls left open by a restart are closed as `failed`
- [x] Database connections time out after 10 s instead of hanging

App side (after Sprint 7.3 is committed, it touches the same files):
- [x] Sprint 7.3 complete: mute, speaker, timer, end call
- [x] Fetch `/calls/ice-servers` before each call instead of the hardcoded STUN list
- [x] Show the server's reasons (busy, no answer, offline, declined) to the user
- [ ] ICE restart when Wi-Fi switches or drops mid-call
- [ ] Video calls (camera track, toggle, front/back switch); send `{"video": true}` in the call invite
- [ ] Low-data mode (Opus at lower bitrate)

Infrastructure:
- [ ] Pick a TURN provider: free hosted tier (Metered / ExpressTURN) now, since Cloudflare Tunnel can't carry TURN's UDP

## Phase 3: Always reachable (the core feature)

Goal: his phone rings even when the app is closed and the screen is locked.

Server side (done):
- [x] Firebase project `pingme-19e19` (free Spark plan); app ID `io.github.optimusstatic0007.pingme`
- [x] `device_tokens` table + `POST/DELETE /devices/`; tokens move when another account logs in on the same phone; logout removes the phone's token
- [x] High-priority FCM push `incoming_call` when the callee has no open connection; the waiting call is handed over when their app connects
- [x] `call_ended` push (cancelled / missed) so the phone stops ringing
- [x] `new_message` push for offline users, without the message text
- [x] Dead tokens deleted automatically; caller told `unavailable` at once if no phone accepts the push
- [x] Verified against the real Firebase project

App side (done):
- [x] `firebase_core` + `firebase_messaging`; token registered with `/devices/` after sign-in and on refresh; removed on sign-out
- [x] `flutter_callkit_incoming`: Android's full-screen incoming-call screen, also when the app is killed
- [x] Accept opens the app, which connects and accepts the waiting call
- [x] Decline from the lock screen reaches the caller at once (`POST /calls/{id}/decline`), also when the app is killed
- [x] `call_ended` stops the ringing and leaves a missed-call notice
- [x] Message notifications ("New message from …", no text)
- [x] Verified with real Firebase pushes on the Pixel_8 emulator
- [ ] Handle Android battery optimisation (prompt the user to exempt PingMe)
- [ ] Release build: register the release signing SHA-1 in Firebase

iOS is **V2**: it needs Apple PushKit/CallKit and an Apple Developer account ($99/year).

## Phase 4: Real-time chat

Server side (done):
- [x] Chat events over the same WebSocket (`chat.send`, `chat.message`, `chat.delivered`, `chat.read`, `chat.typing`)
- [x] Server saves first, then delivers; offline users get messages on reconnect (plus a push)
- [x] Client-generated message IDs so retries never create duplicates (DB unique constraint)
- [x] Ticks: sent, delivered, read (`delivered_at`, `read_at`)
- [x] Typing indicator
- [x] Message pagination (cursor `before=<message id>`) + index on `(conversation_id, created_at)`
- [x] Chat list with the other person, last message and unread count, newest activity first

App side:
- [x] Offline queue on the phone (messages typed without Wi-Fi send when it returns; same client_id so no duplicates)
- [x] Auto reconnect with backoff (1 s to 30 s); "Waiting for Wi-Fi" banner with the number of waiting messages
- [x] Chats saved on the phone (JSON file per account, latest 200 messages per chat, written atomically) so they open instantly and offline; the outbox survives an app restart; deleted on sign-out
- [x] App opens offline with the saved profile instead of the login screen

Later:
- [ ] Online / last seen (with a privacy toggle)

## Phase 5: App UI

- [x] Server: Google sign-in (`POST /auth/google`), accounts linked by verified email, `PATCH /users/me` for username
- [x] App: "Continue with Google" login screen; tokens in Android secure storage; session restored on restart; sign out revokes the session
- [x] App: secure `/ws` with the access token; call people by username (`GET /users/lookup`)
- [x] Developer email/password login in debug builds only (emulators without a Google account)
- [ ] **Add contact by QR code** (scan the other person's QR) and by username search
- [x] Chat list (last message, time, unread badge, newest first) and chat screen (bubbles, ticks, typing, older messages on scroll)
- [x] Start a chat by username
- [ ] Contact list
- [x] Call screens: outgoing, incoming, in-call, ended (with the reason); call from a chat
- [x] Call history screen with call back
- [ ] Profile and settings (name, avatar initials, privacy, notifications)
- [ ] Block and report user
- [ ] Dark / light theme

## Phase 6: Security layer (end-to-end encryption)

- [ ] Calls: already encrypted by WebRTC (DTLS-SRTP). Add a **safety number / verify screen** so users can confirm no one is in the middle
- [ ] Messages: end-to-end encryption with the Signal protocol (`libsignal` or a Dart port). Server stores only ciphertext
- [ ] Device keys stored in Android Keystore (`flutter_secure_storage`)
- [ ] Tokens stored in secure storage, not shared preferences
- [ ] App lock (PIN / fingerprint) optional
- [ ] Certificate pinning for the API
- [ ] Release builds: R8/minify on, no debug logs, `usesCleartextTraffic=false`
- [ ] Dependency scanning (Dependabot, free) and a security scan before each release

## Phase 7: Backups (free)

**Server backups**
- [ ] Nightly `pg_dump` via cron
- [ ] Encrypt each dump with `age` before it leaves the server
- [ ] Upload with `rclone` to a free destination: Google Drive (15 GB, no card needed)
- [ ] Keep a second copy on a home machine (3-2-1 rule: 3 copies, 2 places, 1 off-site)
- [ ] Retention: 7 daily, 4 weekly, 3 monthly
- [ ] **Monthly restore test** into a throwaway database. An untested backup does not count
- [ ] Back up config too: `.env`, coturn config, nginx config (encrypted)

**User chat backups (no cost to us)**
- [ ] Encrypted chat backup to the user's **own Google Drive** (app data folder), protected by a user passphrase, like WhatsApp
- [ ] Restore on a new phone after login + passphrase

## Phase 8: Deployment on our own PC (free, no credit card)

Chosen setup: the backend runs on our own PC, and Cloudflare Tunnel gives it a public HTTPS/WSS address. No card needed anywhere.

| Need | Free option |
|---|---|
| Backend + Postgres | Our PC, using `docker compose` (already in the repo) |
| Public HTTPS / WSS address | **Cloudflare Tunnel** (`cloudflared`), free account, no port forwarding, works behind CGNAT |
| Stable address | Quick tunnels (`trycloudflare.com`) change on every restart. A named tunnel needs a domain on Cloudflare, so buy a cheap domain when ready |
| TURN (call relay) | Free tier of **Metered Open Relay** or **ExpressTURN**. Cloudflare Tunnel does not carry UDP, so TURN cannot run through it |
| Push | Firebase Cloud Messaging |
| CI | GitHub Actions |
| Monitoring | Uptime Kuma (self-hosted) + server logs |
| Backups | rclone to Google Drive |

- [ ] Install `cloudflared` as a Windows service so the tunnel starts with the PC
- [ ] `docker compose` stack set to restart automatically (`restart: unless-stopped` is already set)
- [x] `backend/scripts/go_live.py`: live-mode server + quick tunnel + publish the address to Firebase Remote Config (`server_url`)
- [x] App finds the server through Remote Config (`wss://…trycloudflare.com`) and follows a new address while running
- [x] Verified end to end on the emulator over the public internet, including a tunnel restart
- [x] Tailscale Funnel as the default tunnel: permanent `https://<pc>.<tailnet>.ts.net` address, free, no domain; Cloudflare quick tunnel kept as `--tunnel cloudflare`
- [ ] Later, if PingMe goes public: its own domain + Cloudflare named tunnel (switch = one Remote Config change, no app update)
- [ ] Short-lived TURN credentials served by the backend, never hardcoded in the app
- [ ] Windows: stop the PC from sleeping, auto-login or run Docker at boot, Windows Update active hours set
- [ ] Note the limits: if the PC is off, asleep or loses power, PingMe is down
- [ ] Alembic migrations run on deploy (already in the Docker image)

Later options if we outgrow the PC: Azure for Students ($100/year credit with a college email, no card), or Oracle Cloud Always Free if a card becomes available.

## Phase 9: Creative features

- [ ] **Ping button**: one tap makes the other phone buzz with a special pattern ("call me when free")
- [ ] **Wi-Fi-only mode**: data usage per call, low-data calls, clear offline status
- [ ] **Local mode**: moved to Phase 10 (offline mode)
- [ ] **Walkie-talkie mode**: push-to-talk clips that auto-play
- [ ] **Scheduled calls / reminders**: "call me at 9 pm" on both phones
- [ ] **Simple mode** for kids or elders: big "Call <name>" buttons, auto-answer for trusted contacts

## Phase 10: Offline mode (no internet)

The app gets three ways to deliver a message and picks the best one available: **server** (internet), **same Wi-Fi / hotspot** (no internet), **nearby** (no network at all). Messages keep the same `client_id`, so anything sent locally is uploaded and de-duplicated when the server is reachable again. Each chat shows a small chip: "via internet", "via Wi-Fi" or "nearby".

**A. Identity keys (shared with Phase 6)**
- [ ] Each device creates a key pair (Ed25519 for signing, X25519 for encryption), private key in Android Keystore
- [ ] Public keys exchanged and pinned while online; safety number screen to verify a contact
- [ ] Every message signed, so a phone can trust a sender without the server

**B. Same Wi-Fi / hotspot mode** (one phone's hotspot is enough, no router needed)
- [ ] Discover PingMe phones on the local network with mDNS / NSD (`bonsoir` or `nsd`)
- [ ] Small local WebSocket server inside the app; same chat frames as the server
- [ ] Local messages, delivered / read ticks, typing
- [ ] Local calls: WebRTC already works on a LAN, only signalling moves to the local socket

**C. Nearby mode, messages** (Bluetooth / BLE / Wi-Fi Direct, about 10–100 m)
- [ ] Google Nearby Connections (`nearby_connections` plugin, Android only, uses Play Services)
- [ ] Only pinned contacts can connect; payloads signed and encrypted
- [ ] Messages, ticks, typing; queue while out of range

**D. Nearby mode, calls**
- [ ] Upgrade the link to Wi-Fi Direct and run WebRTC over it

**E. Sync back to the server**
- [ ] Upload messages sent locally once the server is reachable; `client_id` prevents duplicates
- [ ] Merge order from two phones that were apart; per-conversation hash chain so missing or changed messages are noticed

**F. Mesh relay (optional, V2)**
- [ ] Messages hop through other PingMe phones to reach someone out of range

Notes:
- Testing C and D needs two real phones (Moto G34 + Poco F1); the emulator has no Bluetooth or Nearby
- **No blockchain.** It needs many nodes online (the opposite of offline), costs fees or tokens, is slow, public and permanent (breaks "delete for everyone"). We borrow the useful parts without the chain: signed messages (A), hash chains and merge logic (E)

## Phase 11: Photos and PDFs (48-hour media)

No S3 or Lambda needed: files live on our own server's disk and expire after 48 hours. No video.

**Backend**
- [ ] `media` table (owner, conversation, mime, size, sha256, created_at, expires_at) + migration
- [ ] `POST /media` streamed upload to disk with random file names; real file type checked from the bytes; limits (photo after compression, PDF up to 10–15 MB); daily quota per user (e.g. 200 MB)
- [ ] `GET /media/{id}` only for members of that conversation; streamed, supports Range
- [ ] Hourly cleanup task deletes expired files and rows; media kept out of DB backups
- [ ] Tests

**App**
- [ ] Pick photo (`image_picker`) or PDF (`file_picker`)
- [ ] Photos resized on the phone (about 1600 px, 200–400 KB) with GPS / EXIF removed; never resized on the server
- [ ] Upload with progress and retry; queued in the outbox when offline
- [ ] Message carries the media id and a tiny preview; photo and file bubbles
- [ ] Photos auto-download on Wi-Fi, PDFs on tap; saved on the receiver's phone so they stay after the server copy expires
- [ ] Full-screen photo viewer; PDFs open in the system viewer; save to gallery
- [ ] "Media expired" state if it was never downloaded

Notes:
- Size estimate: ~100 photos + 20 PDFs a day is about 70 MB/day, so under ~150 MB on disk with 48-hour expiry. The phone or PC server is plenty
- The real limits are home upload speed and the Tailscale Funnel relay; fine for photos and PDFs, video would strain it
- After Phase 10 A / Phase 6: files encrypted on the phone before upload, key inside the message, so the server only stores ciphertext
- Later: send photos and PDFs over the offline routes too

---

## V2 (needs funding or more storage)

- Voice notes and video sharing. Photos and PDFs are planned in Phase 11 on our own server; video would need more storage and bandwidth (Cloudflare R2 / S3)
- iOS app (Apple Developer account, PushKit, CallKit)
- Desktop and web clients (Flutter already supports them)
- Group chats and group calls (needs an SFU like LiveKit)
- Live call captions and translation (Whisper)
- "PingMe Number": a real phone number that rings the app (Twilio / Plivo, paid)

---

## Order of work

1. Phase 0: foundation
2. Phase 1: security baseline
3. Phase 2: finish calling (TURN)
4. Phase 3: always reachable (push + incoming-call screen)
5. Phase 4: real-time chat
6. Phase 5: app UI
7. Phase 8: run on our PC behind Cloudflare Tunnel (can start in parallel after Phase 2)
8. Phase 6 and 7: E2EE and backups before inviting real users
9. Phase 9: creative features
10. Phase 10 A (identity keys), then Phase 11 (photos and PDFs), then Phase 10 B–E (same Wi-Fi, nearby, sync)
