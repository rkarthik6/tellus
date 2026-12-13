"""Permission-scoped database access for admin data endpoints (/api/v1/admin/*).

Each request:
  1. authenticates through admin_auth_api.current_admin (session expiry, revocation, idle time),
  2. opens one transaction as pitchgo_app and binds the session digest and client IP with
     transaction-local settings,
  3. calls an operations.admin_* SECURITY DEFINER gateway. The gateway re-resolves the admin
     from the digest and checks the permission inside PostgreSQL (backend/database/admin_access.sql).

The permission passed to `require` documents the endpoint (and is listed in OpenAPI tags by the
router). It is not checked in Python: PostgreSQL makes the only check, so the API cannot drift
from the database.
"""
from contextlib import contextmanager
from typing import Iterator

from fastapi import Depends, HTTPException, Response
from sqlalchemy import Connection, text
from sqlalchemy.exc import DBAPIError

from app.admin_auth_api import AdminContext, current_admin
from app.db import engine

FORBIDDEN = 'You do not have permission to do this.'


class AdminScope:
    def __init__(self, ctx: AdminContext, digest: str, permission: str):
        self.ctx, self.digest, self.permission = ctx, digest, permission


def require(permission: str):
    """FastAPI dependency: a signed-in admin, with responses marked as not cacheable."""
    def dependency(response: Response, ctx: AdminContext = Depends(current_admin)) -> AdminScope:
        response.headers['Cache-Control'] = 'no-store'
        return AdminScope(ctx, ctx.session_digest, permission)
    return dependency


def _sqlstate(e: DBAPIError) -> str | None:
    return getattr(e.orig, 'sqlstate', None)


@contextmanager
def admin_tx(scope: AdminScope) -> Iterator[Connection]:
    try:
        with engine().begin() as c:
            c.execute(text("SELECT set_config('app.admin_session_digest', :d, true), set_config('app.admin_client_ip', :ip, true)"),
                      dict(d=scope.digest, ip=scope.ctx.ip or ''))
            yield c
    except DBAPIError as e:
        state = _sqlstate(e)
        if state == '42501':
            raise HTTPException(403, FORBIDDEN) from None
        if state == '22023':
            raise HTTPException(422, 'Some filters are not valid.') from None
        raise


def call_json(scope: AdminScope, sql: str, **params):
    with admin_tx(scope) as c:
        return c.execute(text(sql), params).scalar_one()
