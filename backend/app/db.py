"""PostgreSQL access for endpoints that persist to the database (runtime role pitchgo_app).

Pool settings come from the environment (DB_POOL_SIZE, DB_MAX_OVERFLOW, DB_POOL_TIMEOUT,
DB_POOL_RECYCLE, DB_SSL_MODE, DB_STATEMENT_TIMEOUT_MS). Sync endpoints run in Starlette's
thread pool (40 threads by default), so keep DB_POOL_SIZE + DB_MAX_OVERFLOW close to the
number of concurrent DB-bound requests you expect per process, and keep DB_POOL_TIMEOUT short
so overload fails fast instead of queueing.
"""
import os
import threading

from fastapi import HTTPException
from sqlalchemy import Engine, create_engine

_engine: Engine | None = None
_lock = threading.Lock()
_SSL_MODES = {'disable', 'allow', 'prefer', 'require', 'verify-ca', 'verify-full'}


def _int(name: str, default: int, minimum: int = 0) -> int:
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    try:
        value = int(raw)
    except ValueError:
        raise RuntimeError(f'{name} must be an integer') from None
    if value < minimum:
        raise RuntimeError(f'{name} must be >= {minimum}')
    return value


def engine_options() -> dict:
    connect_args = {
        'connect_timeout': 3,
        'options': f"-c statement_timeout={_int('DB_STATEMENT_TIMEOUT_MS', 5000, 1)}",
    }
    ssl_mode = (os.getenv('DB_SSL_MODE') or '').strip()
    if ssl_mode:
        if ssl_mode not in _SSL_MODES:
            raise RuntimeError(f'DB_SSL_MODE must be one of {sorted(_SSL_MODES)}')
        connect_args['sslmode'] = ssl_mode
    return dict(
        pool_size=_int('DB_POOL_SIZE', 10, 1),
        max_overflow=_int('DB_MAX_OVERFLOW', 5),
        pool_timeout=_int('DB_POOL_TIMEOUT', 10, 1),
        pool_recycle=_int('DB_POOL_RECYCLE', 1800, 1),
        pool_pre_ping=True,
        connect_args=connect_args,
    )


def engine() -> Engine:
    global _engine
    with _lock:
        if _engine is None:
            url = os.getenv('DATABASE_URL')
            if not url:
                raise HTTPException(503, 'Database not configured')
            _engine = create_engine(url.replace('postgresql://', 'postgresql+psycopg://', 1), **engine_options())
        return _engine
