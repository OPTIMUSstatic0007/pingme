# App config files

Copy an example, edit it, then run with it:

```bash
cp config/phone.example.json config/phone.json
flutter run --dart-define-from-file=config/phone.json
```

`config/*.json` is git-ignored (only `*.example.json` is committed), so your local IP never ends up in the repo.

| Key | Default | Meaning |
|---|---|---|
| `SIGNALING_HOST` | `10.0.2.2` | Server host. `10.0.2.2` = the PC, seen from an Android emulator. On a real phone use the PC's Wi-Fi IP (`ipconfig` on Windows) |
| `SIGNALING_PORT` | `8000` | Server port |
| `SIGNALING_SCHEME` | `ws` | `wss` once the server is behind HTTPS (Cloudflare Tunnel) |

In Android Studio: Run > Edit Configurations > `main.dart` > Additional run args: `--dart-define-from-file=config/phone.json`.
