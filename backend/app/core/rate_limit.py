"""
In-memory rate limiting and login lockout.

Good for a single server process (our setup). Counters reset when the
server restarts. If PingMe ever runs several processes, move this to Redis.
"""

import math
import time
from collections import defaultdict, deque

from fastapi import Depends, HTTPException, Request, status

from app.core.config import settings
from app.core.dependencies import get_current_user
from app.models.user import User


class SlidingWindowLimiter:
    def __init__(self) -> None:
        self._hits: dict[str, deque[float]] = defaultdict(deque)

    def hit(self, key: str, limit: int, window_seconds: float) -> float | None:
        """Record one hit. Returns seconds to wait if over the limit, else None."""
        now = time.monotonic()
        hits = self._hits[key]
        while hits and hits[0] <= now - window_seconds:
            hits.popleft()
        if len(hits) >= limit:
            return hits[0] + window_seconds - now
        hits.append(now)
        return None

    def reset(self) -> None:
        self._hits.clear()


class LoginLockout:
    """Blocks an email + IP pair after too many failed logins."""

    MAX_FAILURES = 5
    WINDOW_SECONDS = 15 * 60

    def __init__(self) -> None:
        self._failures: dict[str, deque[float]] = defaultdict(deque)

    def _recent(self, key: str) -> deque[float]:
        now = time.monotonic()
        failures = self._failures[key]
        while failures and failures[0] <= now - self.WINDOW_SECONDS:
            failures.popleft()
        return failures

    def retry_after(self, key: str) -> float | None:
        failures = self._recent(key)
        if len(failures) >= self.MAX_FAILURES:
            return failures[0] + self.WINDOW_SECONDS - time.monotonic()
        return None

    def record_failure(self, key: str) -> None:
        self._recent(key).append(time.monotonic())

    def clear(self, key: str) -> None:
        self._failures.pop(key, None)

    def reset(self) -> None:
        self._failures.clear()


limiter = SlidingWindowLimiter()
login_lockout = LoginLockout()


def client_ip(request: Request) -> str:
    if settings.TRUST_PROXY_HEADERS:
        forwarded = request.headers.get("cf-connecting-ip") or request.headers.get(
            "x-forwarded-for", ""
        ).split(",")[0].strip()
        if forwarded:
            return forwarded
    return request.client.host if request.client else "unknown"


def too_many_requests(retry_after: float) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_429_TOO_MANY_REQUESTS,
        detail="Too many requests. Try again later.",
        headers={"Retry-After": str(max(1, math.ceil(retry_after)))},
    )


def limit_by_ip(scope: str, limit: int, window_seconds: float):
    """Dependency: at most `limit` requests per IP per window."""

    async def dependency(request: Request) -> None:
        if not settings.RATE_LIMIT_ENABLED:
            return
        wait = limiter.hit(f"{scope}:ip:{client_ip(request)}", limit, window_seconds)
        if wait is not None:
            raise too_many_requests(wait)

    return dependency


def limit_by_user(scope: str, limit: int, window_seconds: float):
    """Dependency: at most `limit` requests per signed-in user per window."""

    async def dependency(current_user: User = Depends(get_current_user)) -> None:
        if not settings.RATE_LIMIT_ENABLED:
            return
        wait = limiter.hit(f"{scope}:user:{current_user.id}", limit, window_seconds)
        if wait is not None:
            raise too_many_requests(wait)

    return dependency
