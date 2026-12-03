"""
Put PingMe on the internet from this PC with a free Cloudflare quick tunnel.

    python backend/scripts/go_live.py

1. Starts the backend in live mode: only reachable through the tunnel
   (127.0.0.1), the dev-only /ws/{user_id} route off, rate limits using
   the real client IP from Cloudflare.
2. Starts `cloudflared tunnel --url ...` and reads the public address.
3. Waits until https://<address>/health answers.
4. Publishes the address to Firebase Remote Config as `server_url`, so the
   app finds it (open apps switch over by themselves).

Ctrl+C stops the server and the tunnel. A quick tunnel gets a new address
each time; the app follows it through Remote Config.

Options: --port 8000, --no-publish (just print the address).
"""

import argparse
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))

TUNNEL_URL = re.compile(r"https://[a-z0-9-]+\.trycloudflare\.com")
REGISTERED = re.compile(r"Registered tunnel connection", re.IGNORECASE)
WINDOWS_DEFAULT =r"C:\Program Files (x86)\cloudflared\cloudflared.exe"


def find_cloudflared() -> str:
    for candidate in (os.getenv("CLOUDFLARED"), shutil.which("cloudflared"), WINDOWS_DEFAULT):
        if candidate and Path(candidate).exists():
            return candidate
    sys.exit("cloudflared not found. Install it (winget install Cloudflare.cloudflared) "
             "or set CLOUDFLARED to its path.")


def wait_for(url: str, seconds: int) -> bool:
    end = time.time() + seconds
    while time.time() < end:
        try:
            with urllib.request.urlopen(url, timeout=5) as response:
                if response.status == 200:
                    return True
        except Exception:
            pass
        time.sleep(1)
    return False


class GoLiveError(Exception):
    """A step failed; main() stops whatever was started and explains."""


def port_is_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        try:
            probe.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def start_server(port: int) -> subprocess.Popen:
    if not port_is_free(port):
        raise GoLiveError(
            f"Port {port} is already in use, probably a PingMe server that is still running "
            f"(an earlier run or backend/run.py). Close it, or use --port with another number."
        )
    env = {
        **os.environ,
        "HOST": "127.0.0.1",
        "PORT": str(port),
        "RELOAD": "0",
        "ALLOW_INSECURE_DEV_WS": "false",  # never on the internet
        "TRUST_PROXY_HEADERS": "true",     # real client IPs from Cloudflare
    }
    server = subprocess.Popen([sys.executable, str(BACKEND / "run.py")], env=env)
    for _ in range(30):
        if server.poll() is not None:
            raise GoLiveError("The server stopped while starting (see its messages above).")
        if wait_for(f"http://127.0.0.1:{port}/health", 1):
            return server
    server.terminate()
    raise GoLiveError("The server did not start. Check backend/.env and that Postgres is running.")


class Tunnel:
    """One cloudflared quick tunnel and what it has printed."""

    def __init__(self, port: int):
        self.process = subprocess.Popen(
            [find_cloudflared(), "tunnel", "--no-autoupdate", "--url", f"http://127.0.0.1:{port}"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        self.url: str | None = None
        self.registered = threading.Event()
        self.lines: list[str] = []
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self) -> None:
        for line in self.process.stdout:
            self.lines = (self.lines + [line.rstrip()])[-15:]
            if self.url is None and (match := TUNNEL_URL.search(line)):
                self.url = match.group(0)
            if REGISTERED.search(line):
                self.registered.set()

    def wait_for_url(self, seconds: int) -> bool:
        end = time.time() + seconds
        while time.time() < end and self.process.poll() is None:
            if self.url:
                return True
            time.sleep(0.5)
        return self.url is not None

    def stop(self) -> None:
        if self.process.poll() is None:
            self.process.terminate()


def start_tunnel(port: int, attempts: int = 3) -> Tunnel:
    """Cloudflare's free quick-tunnel service is sometimes slow; retry."""
    for attempt in range(1, attempts + 1):
        tunnel = Tunnel(port)
        if tunnel.wait_for_url(60):
            return tunnel
        tunnel.stop()
        print(f"  No tunnel address yet (attempt {attempt} of {attempts}). cloudflared said:")
        for line in tunnel.lines[-6:]:
            print("    " + line)
        if attempt < attempts:
            time.sleep(10)
    raise GoLiveError(
        "Cloudflare did not give a tunnel address. Their free quick tunnels are sometimes "
        "busy; try again in a few minutes."
    )


def publish(url: str) -> None:
    from app.core.config import settings
    from app.services.remote_config import authorized_session, publish_parameter

    if not settings.FIREBASE_CREDENTIALS_FILE:
        print("FIREBASE_CREDENTIALS_FILE is not set: not publishing. "
              "Phones will not find the server.")
        return
    session, project = authorized_session(settings.FIREBASE_CREDENTIALS_FILE)
    version = publish_parameter(
        session, project, "server_url", url,
        "Public PingMe server address, set by backend/scripts/go_live.py",
    )
    print(f"Published to Firebase Remote Config ({project}, version {version}).")


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--port", type=int, default=8000)
    parser.add_argument("--no-publish", action="store_true", help="do not update Remote Config")
    args = parser.parse_args()

    server: subprocess.Popen | None = None
    tunnel: Tunnel | None = None
    try:
        print("Starting the server in live mode...")
        server = start_server(args.port)
        print("Opening the Cloudflare tunnel...")
        tunnel = start_tunnel(args.port)
        url = tunnel.url
        # Check only after Cloudflare has the tunnel: asking for a brand-new
        # name too early makes Windows cache "not found" for minutes.
        if not tunnel.registered.wait(60):
            raise GoLiveError("cloudflared did not connect to Cloudflare. Check the internet.")
        time.sleep(5)
        if wait_for(f"{url}/health", 90):
            print(f"\nPingMe is live at {url}\n")
        else:
            print(f"\nThe tunnel is connected but {url} did not answer from this PC "
                  "(often a stale DNS cache here). Publishing anyway.\n")
        if not args.no_publish:
            publish(url)
        print("Press Ctrl+C to stop.")
        while server.poll() is None and tunnel.process.poll() is None:
            time.sleep(1)
        print("The server or the tunnel stopped.")
    except GoLiveError as e:
        print(f"\n{e}")
        sys.exit(1)
    except KeyboardInterrupt:
        print("\nStopping...")
    finally:
        # Never leave a server or tunnel running behind.
        if tunnel is not None:
            tunnel.stop()
        if server is not None and server.poll() is None:
            server.terminate()

if __name__ == "__main__":
    main()
