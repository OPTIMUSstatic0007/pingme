"""
Put PingMe on the internet from this PC.

    python backend/scripts/go_live.py                     # Tailscale Funnel (default)
    python backend/scripts/go_live.py --tunnel cloudflare # Cloudflare quick tunnel

1. Starts the backend in live mode on port 8100: only reachable through the
   tunnel (127.0.0.1), the dev-only /ws/{user_id} route off, rate limits
   using the real client IP. (The dev server, backend/run.py, uses 8000 and
   is never exposed, even if a tunnel is left on.)
2. Opens the tunnel:
   - Tailscale Funnel: a permanent https://<pc>.<tailnet>.ts.net address
     (needs Tailscale installed, signed in and Funnel enabled once)
   - Cloudflare quick tunnel: a new https://...trycloudflare.com address
     each time; no account, but Cloudflare sometimes refuses new tunnels
3. Waits until https://<address>/health answers.
4. Publishes the address to Firebase Remote Config as `server_url`, so the
   app finds it (open apps switch over by themselves).

Ctrl+C stops the server and closes the tunnel (Funnel is switched off).

Options: --tunnel tailscale|cloudflare, --port 8100, --no-publish.
"""

import argparse
import json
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
WINDOWS_DEFAULT = r"C:\Program Files (x86)\cloudflared\cloudflared.exe"
TAILSCALE_WINDOWS = r"C:\Program Files\Tailscale\tailscale.exe"
LIVE_PORT = 8100  # not 8000: the dev server must never be behind a tunnel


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

    def alive(self) -> bool:
        return self.process.poll() is None

    def stop(self) -> None:
        if self.process.poll() is None:
            self.process.terminate()


class Funnel:
    """Tailscale Funnel: https://<pc>.<tailnet>.ts.net -> 127.0.0.1:<port>."""

    def __init__(self, port: int):
        self.tailscale = self._find()
        self.port = port
        self.registered = threading.Event()
        self.url: str | None = None

    @staticmethod
    def _find() -> str:
        for candidate in (os.getenv("TAILSCALE"), shutil.which("tailscale"), TAILSCALE_WINDOWS):
            if candidate and Path(candidate).exists():
                return candidate
        raise GoLiveError("Tailscale not found. Install it from https://tailscale.com/download "
                          "or use --tunnel cloudflare.")

    def _run(self, *args: str, timeout: int = 40) -> subprocess.CompletedProcess:
        return subprocess.run(
            [self.tailscale, *args], capture_output=True, text=True, timeout=timeout,
            encoding="utf-8", errors="replace",
        )

    def start(self) -> "Funnel":
        status = self._run("status", "--json")
        if status.returncode != 0:
            raise GoLiveError("Tailscale is not running or not signed in. Open Tailscale and "
                              "sign in, then try again.")
        dns_name = json.loads(status.stdout).get("Self", {}).get("DNSName", "").rstrip(".")
        if not dns_name:
            raise GoLiveError("Tailscale did not report this PC's name. Is it signed in?")
        try:
            result = self._run("funnel", "--bg", str(self.port))
        except subprocess.TimeoutExpired:
            raise GoLiveError("Funnel is waiting for approval: run `tailscale funnel "
                              f"{self.port}` once and open the link it prints.")
        if result.returncode != 0 or "not enabled" in (result.stdout + result.stderr):
            raise GoLiveError("Tailscale Funnel could not start:\n" + result.stdout + result.stderr)
        self.url = f"https://{dns_name}"
        self.registered.set()
        return self

    def alive(self) -> bool:
        return True

    def stop(self) -> None:
        # Switch the public address off so nothing stays exposed.
        try:
            self._run("funnel", "--https=443", "off", timeout=20)
            print("Tailscale Funnel switched off.")
        except Exception as e:
            print(f"Could not switch Funnel off ({e}); run: tailscale funnel --https=443 off")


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
    parser.add_argument("--tunnel", choices=["tailscale", "cloudflare"], default="tailscale")
    parser.add_argument("--port", type=int, default=LIVE_PORT)
    parser.add_argument("--no-publish", action="store_true", help="do not update Remote Config")
    args = parser.parse_args()

    server: subprocess.Popen | None = None
    tunnel: Tunnel | Funnel | None = None
    try:
        print(f"Starting the server in live mode on port {args.port}...")
        server = start_server(args.port)
        if args.tunnel == "tailscale":
            print("Opening Tailscale Funnel...")
            tunnel = Funnel(args.port).start()
        else:
            print("Opening the Cloudflare tunnel...")
            tunnel = start_tunnel(args.port)
            # Check only after Cloudflare has the tunnel: asking for a brand-new
            # name too early makes Windows cache "not found" for minutes.
            if not tunnel.registered.wait(60):
                raise GoLiveError("cloudflared did not connect to Cloudflare. Check the internet.")
            time.sleep(5)
        url = tunnel.url
        if wait_for(f"{url}/health", 90):
            print(f"\nPingMe is live at {url}\n")
        else:
            print(f"\nThe tunnel is connected but {url} did not answer from this PC "
                  "(often a stale DNS cache here). Publishing anyway.\n")
        if not args.no_publish:
            publish(url)
        print("Press Ctrl+C to stop.")
        while server.poll() is None and tunnel.alive():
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
