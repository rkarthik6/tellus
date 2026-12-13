"""Partner (owner) workspace on PostgreSQL: migration 0023 (database/owner_workspace.sql).

The /api/v1/demo/owner endpoints call the organization.tx_partner_* / tx_owner_* / tx_admin_*
gateways inside a transaction bound to the caller's mobile session (iam.mobile_bind). The
gateways authorise every call, record idempotency keys and write the audit log, so this module
only validates input shapes (pydantic, in owner_api) and maps database errors to HTTP.

Selection: PITCHGO_OWNER_STORE=postgres|memory. Default: the value of PITCHGO_BOOKING_STORE, so
`start-local.ps1 -BookingStore postgres` moves bookings and the owner workspace together.
PostgreSQL mode needs the PostgreSQL identity store (the session must exist in iam.sessions).
"""
import json
import os
import uuid

from fastapi import HTTPException
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError


def enabled() -> bool:
    name = os.getenv('PITCHGO_OWNER_STORE') or os.getenv('PITCHGO_BOOKING_STORE') or 'memory'
    if name not in ('memory', 'postgres'):
        raise RuntimeError('PITCHGO_OWNER_STORE must be "postgres" or "memory"')
    return name == 'postgres'


# (sqlstate, message) -> HTTP. Messages come from owner_workspace.sql and are stable.
_ERRORS = {
    '42501': 403, 'P0002': 404, '55000': 409, '23505': 409, '23P01': 409, '22000': 409, '22023': 422,
}


def _rejected(exc: DBAPIError) -> HTTPException:
    state = getattr(exc.orig, 'sqlstate', None)
    message = getattr(getattr(exc.orig, 'diag', None), 'message_primary', None) or ''
    if state not in _ERRORS:
        raise exc
    if state == '42501' and message in ('actor required', 'inactive actor'):
        return HTTPException(401, 'Invalid session')
    if state == '23P01':
        message = 'Overlapping reservation'
    elif state == '23505' and message != 'Application already exists':
        message = 'Conflict'
    return HTTPException(_ERRORS[state], message or 'Request rejected')


class PgOwnerStore:
    @staticmethod
    def _call(key, sql, **params):
        from app.identity_store import POSTGRES
        try:
            with POSTGRES.bound(key) as (c, _):
                return c.execute(text(sql), params).scalar_one()
        except DBAPIError as exc:
            raise _rejected(exc) from None

    @staticmethod
    def _body(body):
        return json.dumps(body.model_dump(mode='json', exclude={'request_id'}), sort_keys=True)

    def me(self, key):
        return self._call(key, 'SELECT organization.tx_partner_me()')

    def apply(self, key, body):
        return self._call(key, 'SELECT organization.tx_partner_apply(:k, CAST(:b AS jsonb))',
                          k=body.request_id, b=self._body(body))

    def applications(self, key):
        return self._call(key, 'SELECT organization.tx_admin_applications()')

    def review(self, key, application_id, body):
        return self._call(key, 'SELECT organization.tx_admin_review(:a, :k, CAST(:b AS jsonb))',
                          a=_uuid(application_id, 'Application not found'), k=body.request_id, b=self._body(body))

    def audit(self, key):
        return self._call(key, 'SELECT organization.tx_admin_audit()')

    def dashboard(self, key):
        return {**self._call(key, 'SELECT organization.tx_owner_dashboard()'), 'development_only': True}

    def save_ground(self, key, ground_id, body):
        return self._call(key, 'SELECT organization.tx_owner_ground_save(:g, :k, CAST(:b AS jsonb))',
                          g=None if ground_id is None else _uuid(ground_id, 'Ground not found'),
                          k=body.request_id, b=self._body(body))

    def reserve(self, key, ground_id, body):
        return self._call(key, 'SELECT organization.tx_owner_reserve(:g, :k, CAST(:b AS jsonb))',
                          g=_uuid(ground_id, 'Ground not found'), k=body.request_id, b=self._body(body))


def _uuid(value, missing):
    try:
        return uuid.UUID(str(value))
    except ValueError:
        raise HTTPException(404, missing) from None


PG = PgOwnerStore()
