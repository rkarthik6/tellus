"""Admin web: master data (ADM-066–074) and system settings (ADM-109–116). Migration 0030.

Database data comes from operations.platform_* gateways (backend/database/admin_platform.sql), which check the
permission inside PostgreSQL. The status pages (payment gateway, Firebase, health) add facts that only the API
process knows: configuration presence, never secret values.

Maintenance mode: while operations.system_settings 'maintenance_mode' is enabled, customer routes return 503 with
the admin's message. Admin, auth and health routes stay open. The state is cached for 15 seconds and the check
fails open (a database error never blocks customers). Under APP_ENV=test the check runs only with
PITCHGO_MAINTENANCE_CHECK=1, so other test suites are unaffected.
"""
import json
import os
import time
import uuid
from typing import Literal

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from sqlalchemy import text

from app.admin_access import AdminScope, require
from app.admin_partner_api import call
from app.db import engine
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin', tags=['admin master data and settings'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

STARTED = time.time()
MasterKind = Literal['countries', 'states', 'cities', 'localities', 'ball_types', 'match_formats', 'facility_types', 'tax_categories']


# ---------- master data ----------

class MasterEntry(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    code: str | None = Field(default=None, max_length=30)
    parent_id: uuid.UUID | None = Field(default=None, alias='parentId')
    overs: int | None = Field(default=None, ge=1, le=100)
    rate_bps: int | None = Field(default=None, ge=0, le=10_000, alias='rateBps')


def _entry(body: MasterEntry) -> str:
    raw = body.model_dump(by_alias=True, exclude_none=True, mode='json')
    if body.overs is None:
        raw['overs'] = None  # explicit: unlimited overs
    return json.dumps(raw)


@router.get('/masters/cancellation-policies')
def cancellation_policies(scope: AdminScope = Depends(require('masters:view'))):
    return call(scope, 'SELECT operations.platform_cancellation_policies()')


@router.get('/masters/{kind}')
def masters(kind: MasterKind, q: str | None = Query(default=None, max_length=100),
            scope: AdminScope = Depends(require('masters:view'))):
    return call(scope, 'SELECT operations.platform_masters(:k, :q)', k=kind, q=q)


@router.post('/masters/{kind}')
def create_master(kind: MasterKind, body: MasterEntry, scope: AdminScope = Depends(require('masters:manage'))):
    return call(scope, 'SELECT operations.platform_master_save(:k, NULL, CAST(:b AS jsonb))', k=kind, b=_entry(body))


@router.put('/masters/{kind}/{entry_id}')
def rename_master(kind: MasterKind, entry_id: uuid.UUID, body: MasterEntry, scope: AdminScope = Depends(require('masters:manage'))):
    return call(scope, 'SELECT operations.platform_master_save(:k, :id, CAST(:b AS jsonb))', k=kind, id=entry_id, b=_entry(body))


# ---------- settings ----------

class Setting(BaseModel):
    value: object
    version: int | None = Field(default=None, ge=1)


class Flag(BaseModel):
    enabled: bool
    description: str | None = Field(default=None, max_length=200)


class Template(BaseModel):
    code: str | None = Field(default=None, max_length=30)
    channel: Literal['EMAIL', 'SMS', 'PUSH'] | None = None
    subject: str | None = Field(default=None, max_length=150)
    body: str = Field(min_length=1, max_length=2000)


class Maintenance(BaseModel):
    enabled: bool
    message: str | None = Field(default=None, max_length=200)


@router.get('/settings')
def settings(scope: AdminScope = Depends(require('settings:view'))):
    return call(scope, 'SELECT operations.platform_settings()')


class Branding(BaseModel):
    app_name: str = Field(min_length=2, max_length=40)
    version: int = Field(ge=0)


@router.get('/settings/branding')
def branding_settings(scope: AdminScope = Depends(require('settings:view'))):
    return call(scope, 'SELECT operations.platform_branding()')


@router.put('/settings/branding')
def save_branding(body: Branding, scope: AdminScope = Depends(require('settings:manage'))):
    result = call(scope, 'SELECT operations.platform_branding_save(:n, :v)', n=body.app_name, v=body.version)
    _branding.update(at=0.0)  # this process shows the new name at once; other processes within BRANDING_TTL
    return result


@router.put('/settings/values/{key}')
def save_setting(key: str, body: Setting, scope: AdminScope = Depends(require('settings:manage'))):
    return call(scope, 'SELECT operations.platform_setting_save(:k, CAST(:v AS jsonb), :ver)', k=key, v=json.dumps(body.value), ver=body.version)


@router.get('/settings/feature-flags')
def flags(scope: AdminScope = Depends(require('settings:view'))):
    return call(scope, 'SELECT operations.platform_flags()')


@router.put('/settings/feature-flags/{code}')
def save_flag(code: str, body: Flag, scope: AdminScope = Depends(require('settings:manage'))):
    return call(scope, 'SELECT operations.platform_flag_save(:c, :e, :d)', c=code, e=body.enabled, d=body.description)


@router.get('/settings/notification-templates')
def templates(scope: AdminScope = Depends(require('settings:manage'))):
    return call(scope, 'SELECT operations.platform_templates()')


@router.post('/settings/notification-templates')
def create_template(body: Template, scope: AdminScope = Depends(require('settings:manage'))):
    return call(scope, 'SELECT operations.platform_template_save(NULL, :c, :ch, :s, :b)', c=body.code, ch=body.channel, s=body.subject, b=body.body)


@router.post('/settings/notification-templates/{template_id}/versions')
def add_template_version(template_id: uuid.UUID, body: Template, scope: AdminScope = Depends(require('settings:manage'))):
    return call(scope, 'SELECT operations.platform_template_save(:id, NULL, NULL, :s, :b)', id=template_id, s=body.subject, b=body.body)


@router.get('/settings/jobs')
def jobs(scope: AdminScope = Depends(require('settings:view'))):
    return call(scope, 'SELECT operations.platform_jobs()')


def _configured(name: str) -> bool:
    return bool(os.getenv(name, '').strip())


@router.get('/settings/payment-gateway')
def payment_gateway(scope: AdminScope = Depends(require('settings:view'))):
    status = call(scope, 'SELECT operations.platform_status()')
    key_id = os.getenv('RAZORPAY_KEY_ID', '')
    mode = 'test' if key_id.startswith('rzp_test_') else 'live' if key_id.startswith('rzp_live_') else None
    provider = os.getenv('PAYMENT_PROVIDER') or 'simulated'
    return {
        'provider': provider,
        'mode': mode,
        # Only the public key prefix is shown, never the secret or the full key id.
        'keyIdPrefix': key_id[:9] + '…' if key_id else None,
        'keySecretConfigured': _configured('RAZORPAY_KEY_SECRET'),
        'webhookSecretConfigured': _configured('RAZORPAY_WEBHOOK_SECRET'),
        'liveEnabled': os.getenv('LIVE_PAYMENTS_ENABLED', '').lower() in ('1', 'true', 'yes'),
        # payments_razorpay.config() refuses anything but rzp_test_ keys outside an approved release.
        'usable': provider == 'razorpay' and mode == 'test' and _configured('RAZORPAY_KEY_SECRET'),
        'webhooks': status['webhooks'],
    }


@router.get('/settings/firebase')
def firebase(scope: AdminScope = Depends(require('settings:view'))):
    call(scope, 'SELECT operations.platform_status()')
    creds = os.getenv('GOOGLE_APPLICATION_CREDENTIALS', '')
    return {
        'projectConfigured': _configured('FIREBASE_PROJECT_ID'),
        'projectId': os.getenv('FIREBASE_PROJECT_ID') or None,
        'credentialsConfigured': bool(creds),
        'credentialsFilePresent': bool(creds) and os.path.isfile(creds),
        'localDevSignIn': os.getenv('PITCHGO_LOCAL_AUTH') == '1',
        'mockIdentity': os.getenv('PITCHGO_MOCK_IDENTITY') == '1',
        'identityStore': os.getenv('PITCHGO_IDENTITY_STORE') or ('postgres' if os.getenv('DATABASE_URL') else 'memory'),
    }


@router.get('/settings/health')
def health(scope: AdminScope = Depends(require('settings:view'))):
    started = time.perf_counter()
    status = call(scope, 'SELECT operations.platform_status()')
    db_ms = round((time.perf_counter() - started) * 1000, 1)
    redis_ok = None
    if os.getenv('REDIS_URL'):
        try:
            import redis
            redis_ok = bool(redis.Redis.from_url(os.environ['REDIS_URL'], socket_timeout=1).ping())
        except Exception:
            redis_ok = False
    return {
        'api': {'version': '0.1.0', 'environment': os.getenv('APP_ENV', 'local'), 'uptimeSeconds': int(time.time() - STARTED)},
        'database': {'reachable': True, 'roundTripMs': db_ms, 'migration': status['migration'], 'postgres': status['postgres'],
                     'time': status['databaseTime']},
        'redis': {'configured': bool(os.getenv('REDIS_URL')), 'reachable': redis_ok},
        'stores': {name.lower(): os.getenv(f'PITCHGO_{name}_STORE') or None for name in ('BOOKING', 'OWNER', 'IDENTITY')},
    }


@router.get('/settings/maintenance')
def maintenance(scope: AdminScope = Depends(require('settings:view'))):
    return call(scope, 'SELECT operations.platform_maintenance()')


@router.put('/settings/maintenance')
def set_maintenance(body: Maintenance, scope: AdminScope = Depends(require('settings:manage'))):
    result = call(scope, 'SELECT operations.platform_maintenance_set(:e, :m)', e=body.enabled, m=body.message)
    _cache.update(at=0.0)  # apply on this process immediately
    return result


# ---------- maintenance enforcement ----------

OPEN_PREFIXES = ('/api/v1/admin', '/api/v1/auth', '/api/v1/health', '/api/v1/branding')
_cache: dict = {'at': 0.0, 'state': None}
TTL = 15.0


def _check_enabled() -> bool:
    if os.getenv('APP_ENV', 'local') == 'test':
        return os.getenv('PITCHGO_MAINTENANCE_CHECK') == '1'
    return bool(os.getenv('DATABASE_URL')) and os.getenv('PITCHGO_MAINTENANCE_CHECK', '1') != '0'


def maintenance_state() -> dict | None:
    now = time.monotonic()
    if now - _cache['at'] < TTL:
        return _cache['state']
    state = None
    try:
        with engine().connect() as conn:
            state = conn.execute(text('SELECT operations.platform_maintenance_state()')).scalar_one()
    except Exception:
        state = None  # fail open
    _cache.update(at=now, state=state)
    return state


def maintenance_response(request: Request) -> JSONResponse | None:
    path = request.url.path
    if not path.startswith('/api/v1/') or path.startswith(OPEN_PREFIXES) or not _check_enabled():
        return None
    state = maintenance_state()
    if state and state.get('enabled'):
        return JSONResponse(status_code=503, content={'detail': state.get('message') or 'pitchGo is under maintenance.', 'maintenance': True},
                            headers={'Retry-After': '300'})
    return None


# ---------- public branding (0048) ----------
# The app name the admin web and the mobile app show ("pitchGo" until an admin changes it in ADM-109).
# No sign-in needed: the sign-in screens show it too. Cached briefly; falls back to the default if the database is down.
public_router = APIRouter(prefix='/api/v1', tags=['branding'])
DEFAULT_BRANDING = {'appName': 'pitchGo'}
BRANDING_TTL = 30.0
_branding: dict = {'at': 0.0, 'value': DEFAULT_BRANDING}


@public_router.get('/branding')
def branding():
    now = time.monotonic()
    if now - _branding['at'] >= BRANDING_TTL:
        value = DEFAULT_BRANDING
        if os.getenv('DATABASE_URL'):
            try:
                with engine().connect() as conn:
                    value = conn.execute(text('SELECT operations.public_branding()')).scalar_one()
            except Exception:
                value = _branding['value']  # keep the last known name
        _branding.update(at=now, value=value)
    return _branding['value']
