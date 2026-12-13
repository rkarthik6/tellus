"""Fixed-window rate limiting for authentication endpoints.

Counters live in Redis (REDIS_URL) so every API process shares them. If Redis is not
configured or unreachable, a per-process in-memory counter is used instead and a warning
is logged, so a Redis outage weakens the limit but never takes sign-in down.

Limits are "<requests>/<seconds>" strings read from the environment on every call, so
operators (and tests) can change them without a restart. "0/<seconds>" disables a limit.
"""
import logging
import os
import threading
import time

from fastapi import HTTPException, Request

log = logging.getLogger('pitchgo.rate_limit')

_redis = None
_redis_lock = threading.Lock()
_memory: dict[str, tuple[int, float]] = {}
_memory_lock = threading.Lock()
_MEMORY_MAX_KEYS = 50_000
# After a Redis failure, skip Redis for this long so each request doesn't wait on a dead socket.
_REDIS_RETRY_AFTER = 30.0
_redis_down_until = 0.0


def _parse(spec: str) -> tuple[int, int]:
    try:
        count, window = spec.split('/', 1)
        count, window = int(count), int(window)
    except ValueError:
        raise RuntimeError(f'Invalid rate limit {spec!r}; expected "<requests>/<seconds>"') from None
    if count < 0 or window <= 0:
        raise RuntimeError(f'Invalid rate limit {spec!r}')
    return count, window


def _client():
    global _redis
    url = os.getenv('REDIS_URL')
    if not url:
        return None
    with _redis_lock:
        if _redis is None:
            import redis
            _redis = redis.Redis.from_url(url, socket_connect_timeout=1, socket_timeout=1)
        return _redis


def _hit_redis(key: str, window: int) -> int:
    client = _client()
    if client is None:
        raise ConnectionError('Redis not configured')
    pipe = client.pipeline()
    pipe.incr(key)
    pipe.expire(key, window, nx=True)
    count, _ = pipe.execute()
    return int(count)


def _hit_memory(key: str, window: int) -> int:
    now = time.monotonic()
    with _memory_lock:
        if len(_memory) > _MEMORY_MAX_KEYS:
            for k in [k for k, (_, reset) in _memory.items() if reset <= now]:
                del _memory[k]
        count, reset = _memory.get(key, (0, now + window))
        if reset <= now:
            count, reset = 0, now + window
        _memory[key] = (count + 1, reset)
        return count + 1


def hit(scope: str, identity: str, spec: str) -> bool:
    """Count one request; return False when the limit for this window is exceeded."""
    global _redis_down_until
    limit, window = _parse(spec)
    if limit == 0:
        return True
    bucket = int(time.time() // window)
    key = f'pitchgo:rl:{scope}:{identity}:{bucket}'
    count = None
    if time.monotonic() >= _redis_down_until:
        try:
            count = _hit_redis(key, window)
        except Exception as exc:  # Redis down or not configured: degrade, don't fail sign-in.
            if os.getenv('REDIS_URL'):
                _redis_down_until = time.monotonic() + _REDIS_RETRY_AFTER
                log.warning('rate limiter falling back to memory for %.0fs: %s', _REDIS_RETRY_AFTER, type(exc).__name__)
    if count is None:
        count = _hit_memory(key, window)
    return count <= limit


def limit(scope: str, env_var: str, default: str):
    """FastAPI dependency limiting requests per client IP."""
    def check(request: Request) -> None:
        ip = request.client.host if request.client else 'unknown'
        if not hit(scope, ip, os.getenv(env_var, default)):
            raise HTTPException(429, 'Too many requests. Try again later.')
    return check


def reset_memory() -> None:
    """Test helper."""
    global _redis_down_until
    _redis_down_until = 0.0
    with _memory_lock:
        _memory.clear()
