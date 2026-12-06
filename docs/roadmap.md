# PingMe Roadmap

PingMe is an app-to-app calling and messaging app. The core use case: a person whose phone has **no SIM card, only Wi-Fi**, can call and message you, and you can call and message them, as long as both have PingMe installed.

**Budget rule for V1: zero spend.** Everything in V1 runs on free tiers or on our own server. Anything that needs paid storage or paid accounts moves to V2.

_Last updated: 5 Dec 2026 (groups, QR / nearby add, call screen changes, TURN fallback)_

---

## Current status (branch `develop`)

| Area | Status |
|---|---|
| Auth, refresh tokens, Google sign-in | Done |
| Real-time chat over WebSocket: ticks, typing, reply, delete, online / last seen | Done |
| Voice and video calls (WebRTC), ring when the app is closed (FCM) | Done |
| Call screen: proximity screen-off, leave without hanging up | Done |
| TURN relay: ExpressTURN first, Metered as backup | Done |
| Group chats up to 10, with admins (Phase 12) | Done: messages, photos, PDFs |
| Add people by QR code or Add nearby (Phase 12) | Done |
| App UI: chats, profile, settings, privacy, blocking, green theme | Done |
| Identity keys, signed messages, security codes (Phase 10A) | Done |
| Server | Live on our own Moto G34 (Termux + Tailscale Funnel), since 4 Dec 2026 |
| Nightly encrypted backups (Phase 7) | Done: phone, PC and Google Drive |
| End-to-end message encryption | Next |
| Offline mode: chat and calls on the same Wi-Fi / hotspot (Phase 10B) | Done |
| Photos and PDFs (Phase 11) | Done |
| Nearby mode (Phase 10C to F) | C built, needs a two-phone test; D to F planned |
| Group calls | Later (needs an SFU) |

---

## Phase 0: Fix the foundation

Goal: anyone can clone the repo and run it.

- [x] Finish and commit Sprint 7.3 (in-call controls, `call_timer.dart`)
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
- [x] Merge `develop` into `main`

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
- [x] Video calls (camera track, toggle, front/back switch); send `{"video": true}` in the call invite
- [ ] Low-data mode (Opus at lower bitrate)

Infrastructure:
- [x] Pick a TURN provider: ExpressTURN free first (1,000 GB a month, port 3478, no card), Metered (500 MB a month, ports 80/443) as the backup for networks that block 3478. Cloudflare TURN needs a card, so it's out
- [x] Video drops to 300 kbps while a call goes through a relay, so the free allowances last longer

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
- [x] Online / last seen (with a privacy toggle)

## Phase 5: App UI

- [x] Server: Google sign-in (`POST /auth/google`), accounts linked by verified email, `PATCH /users/me` for username
- [x] App: "Continue with Google" login screen; tokens in Android secure storage; session restored on restart; sign out revokes the session
- [x] App: secure `/ws` with the access token; call people by username (`GET /users/lookup`)
- [x] Developer email/password login in debug builds only (emulators without a Google account)
- [ ] **Add contact by QR code** (scan the other person's QR) and by username search
- [x] Chat list (last message, time, unread badge, newest first) and chat screen (bubbles, ticks, typing, older messages on scroll)
- [x] Start a chat by username
- [ ] Contact list (chats start from a username today)
- [x] Call screens: outgoing, incoming, in-call, ended (with the reason); call from a chat
- [x] Call history screen with call back
- [x] Profile and settings (name, avatar initials, privacy, notifications)
- [x] Block user
- [ ] Report user
- [x] Dark / light theme

## Phase 6: Security layer (end-to-end encryption)

- [ ] Calls: already encrypted by WebRTC (DTLS-SRTP). Add a **safety number / verify screen** so users can confirm no one is in the middle
- [ ] Messages: end-to-end encryption with the Signal protocol (`libsignal` or a Dart port). Server stores only ciphertext
- [x] Device keys stored in Android Keystore (`flutter_secure_storage`): identity keys, Phase 10A
- [x] Tokens stored in secure storage, not shared preferences
- [ ] App lock (PIN / fingerprint) optional
- [ ] Certificate pinning for the API
- [ ] Release builds: R8/minify on, no debug logs, `usesCleartextTraffic=false`
- [ ] Dependency scanning (Dependabot, free) and a security scan before each release

## Phase 7: Backups (free)

How it works and how to restore: [docs/backups.md](backups.md).

**Server backups**
- [x] Nightly `pg_dump` via cron
- [x] Encrypt each dump with `age` before it leaves the server
- [x] Upload with `rclone` to a free destination: Google Drive (15 GB, no card needed)
- [x] Keep a second copy on a home machine (3-2-1 rule: 3 copies, 2 places, 1 off-site)
- [x] Retention: 7 daily, 4 weekly, 3 monthly
- [x] **Restore test** into a throwaway database. An untested backup does not count. Runs every night as part of the backup, and the PC checks the newest copy decrypts
- [x] Back up config too: `.env`, coturn config, nginx config (encrypted)

**User chat backups (no cost to us)**
- [ ] Encrypted chat backup to the user's **own Google Drive** (app data folder), protected by a user passphrase, like WhatsApp
- [ ] Restore on a new phone after login + passphrase

## Phase 8: Deployment on our own PC (free, no credit card)

> **Update 4 Dec 2026:** the server moved from the PC to a spare Moto G34 running Termux, reached through Tailscale Funnel (`https://<device>.<tailnet>.ts.net`). The PC items below are kept for reference.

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
- [x] Each device creates a key pair (Ed25519 for signing; X25519 comes with end-to-end encryption), private key in Android Keystore
- [x] Public keys exchanged and pinned while online; safety number screen to verify a contact
- [x] Every message signed, so a phone can trust a sender without the server

**B. Same Wi-Fi / hotspot mode** (one phone's hotspot is enough, no router needed)
- [x] Discover PingMe phones on the local network with mDNS / NSD (`bonsoir`). The announcement carries a daily-changing tag, not the user id
- [x] Small local WebSocket server inside the app. Contacts only: handshake signed with the identity keys, then every frame encrypted (X25519 + XSalsa20-Poly1305) and numbered against replay
- [x] Local messages, delivered / read ticks, typing. Starts by itself when the server can't be reached; switch in settings
- [x] Local calls: WebRTC already works on a LAN, only signalling moves to the local socket. The phone does the server's jobs (call id, caller name, busy, 45 s missed call); no STUN/TURN servers

**C. Nearby mode, messages** (Bluetooth / BLE / Wi-Fi Direct, about 10–100 m)
- [x] Google Nearby Connections (`nearby_connections` plugin, Android only, uses Play Services), P2P_CLUSTER
- [x] Phones announce a daily tag, never the user id; only pinned contacts can connect, and the same signed, encrypted handshake as the Wi-Fi link proves who is on the other end
- [x] Messages, ticks, typing over the same frames as the Wi-Fi link; a contact on both gets the Wi-Fi link. Text only (32 KB per payload); photos and PDFs wait for the server
- [x] Starts with the Wi-Fi link (server unreachable, app open). Android's permission dialog only appears on a tap (banner or settings), never by itself
- [ ] Two-phone test (Moto G34 + Poco F1)

**D. Nearby mode, calls**
- [ ] Upgrade the link to Wi-Fi Direct and run WebRTC over it

**E. Sync back to the server**
- [x] Upload messages sent locally once the server is reachable; `client_id` prevents duplicates (the receiving phone matches the server's copy to its Wi-Fi copy)
- [ ] Merge order from two phones that were apart; per-conversation hash chain so missing or changed messages are noticed

**F. Mesh relay (optional, V2)**
- [ ] Messages hop through other PingMe phones to reach someone out of range

Notes:
- Testing C and D needs two real phones (Moto G34 + Poco F1); the emulator has no Bluetooth or Nearby
- **No blockchain.** It needs many nodes online (the opposite of offline), costs fees or tokens, is slow, public and permanent (breaks "delete for everyone"). We borrow the useful parts without the chain: signed messages (A), hash chains and merge logic (E)

## Phase 11: Photos and PDFs (48-hour media)

No S3 or Lambda needed: files live on our own server's disk and expire after 48 hours. No video.

**Backend**
- [x] `media_files` table (uploader, conversation, kind, size, sha256, expires_at, removed_at) + migration
- [x] `POST /media` streamed upload to disk, named by id; real file type checked from the bytes (JPEG, PNG, WebP, PDF); 16 MB limit; 30 uploads per 10 minutes per user
- [ ] Daily quota per user (e.g. 200 MB)
- [x] `GET /media/{id}` only for the two people in that chat; 410 once the file is gone
- [x] Cleanup every 15 minutes deletes expired files (the row stays so the chat can say so), and stray files with no row; media is on disk, so DB backups stay small
- [x] Delete for everyone also deletes the file
- [x] Tests (13)

**App**
- [x] Pick a photo (`image_picker`, gallery or camera) or a PDF (`file_selector`)
- [x] Photos resized on the phone (2048 px, quality 82); GPS and other EXIF removed, only the rotation kept
- [x] Upload, then send; queued in the outbox when offline; refused files show the reason with tap to retry
- [x] The signature covers the file's SHA-256 (`pingme-msg-v2`); the receiving phone checks the downloaded bytes against it
- [x] Photo and PDF bubbles, caption optional; chat list and reply previews say "Photo" or the PDF name
- [x] Files download when the bubble is shown and are kept on the phone after the server copy expires
- [ ] Download only on Wi-Fi / PDFs on tap (both download straight away for now)
- [x] Full-screen photo viewer (pinch to zoom); PDFs open in the phone's PDF app
- [ ] Save to gallery
- [x] "No longer on the server" state if it was never downloaded

Notes:
- Size estimate: ~100 photos + 20 PDFs a day is about 70 MB/day, so under ~150 MB on disk with 48-hour expiry. The phone or PC server is plenty
- The real limits are home upload speed and the Tailscale Funnel relay; fine for photos and PDFs, video would strain it
- After Phase 10 A / Phase 6: files encrypted on the phone before upload, key inside the message, so the server only stores ciphertext
- Later: send photos and PDFs over the offline routes too

---

## Phase 12: Contacts, calls and groups

**Call screen**
- [x] Proximity sensor turns the screen off during voice calls (not video)
- [x] Leave the call screen without hanging up; a bar on top of the app returns to the call

**Add people without typing**
- [x] My QR code in the You tab (`pingme://u/<username>?k=<key>`); scanning checks the identity key, so a fake code is refused
- [x] "Scan QR code" and "Add nearby" in the New chat sheet. Add nearby uses Nearby Connections discovery only; no NFC (Android Beam is gone since Android 10)

**Group chats (max 10 people)**
- [x] `conversation_members` with roles; every access check goes through one membership service
- [x] Creator is admin and can make others admin; admins add, remove and rename; anyone can leave
- [x] Messages, photos and PDFs in groups; sender names above bubbles; read ticks turn blue when every member has read
- [x] `chat.group_updated` live events; older apps keep working (groups only listed with `include_groups=true`)
- [ ] Group calls (needs an SFU such as LiveKit, see V2)

**Delete chats and groups**
- [x] `DELETE /conversations/{id}`: delete a chat for me. 1:1 hides everything up to now for me only (`conversation_clears`; a new message brings the chat back with just the new messages; `chat.cleared` to my other phones). For a group it means leaving
- [x] `DELETE /groups/{id}`: admins delete a group, its messages and files for everyone (`chat.group_deleted`, then `chat.group_updated` for older apps)

---

## V2 (needs funding or more storage)

- Voice notes and video sharing. Photos and PDFs are planned in Phase 11 on our own server; video would need more storage and bandwidth (Cloudflare R2 / S3)
- iOS app (Apple Developer account, PushKit, CallKit)
- Desktop and web clients (Flutter already supports them)
- Group calls (needs an SFU like LiveKit). Group chats are done in Phase 12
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
11. Phase 12: call screen changes, QR / nearby add, group chats (done 4 Dec 2026)
12. Next: end-to-end encryption (Phase 6), nearby calls (10D), sync merge (10E)
