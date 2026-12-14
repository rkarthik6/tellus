"""Admin web authentication: /api/v1/admin/auth (ADM-001 to ADM-007).

Persists to PostgreSQL through the least-privilege runtime role. Passwords are checked by
the identity provider (app.admin_identity); this module owns the mandatory TOTP second
factor, admin sessions, lockout, and the audit trail.
"""
import ipaddress
import json
import logging
import os
import re
import secrets
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, ConfigDict, Field, field_validator
from pydantic.alias_generators import to_camel
from sqlalchemy import Connection, text

from app import admin_identity as idp
from app import runtime_profile
from app.admin_crypto import MfaKeyMissing, decrypt_secret, keyed_digest, token_digest, verify_totp
from app.db import engine
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin/auth', tags=['admin auth'])
log = logging.getLogger('tellus.admin_auth')
# Per client IP, shared by the unauthenticated endpoints (login, MFA, forgot, reset).
ip_limit = Depends(limit('admin_auth', 'TELLUS_RATE_ADMIN_AUTH', '30/300'))
bearer = HTTPBearer(auto_error=False)
ADMIN_COOKIE = '__Host-tellus_admin'
# From TELLUS_ADMIN_WEB_ORIGINS; localhost:5173/5174 by default in local/test only (CR-031).
ADMIN_WEB_ORIGINS = runtime_profile.admin_web_origins()

def _require_admin_web(request: Request) -> None:
    if (request.headers.get('origin') not in ADMIN_WEB_ORIGINS
            or request.headers.get('x-tellus-admin-request') != '1'):
        raise HTTPException(403, 'Admin browser request rejected')

ADMIN_ROLES = ('SUPER_ADMIN', 'OPERATIONS_ADMIN', 'VERIFICATION_ADMIN', 'FINANCE_ADMIN', 'SUPPORT_ADMIN', 'MARKETING_ADMIN', 'SECURITY_ADMIN', 'AUDITOR')
MAX_FAILED_LOGINS = 5
LOCKOUT = timedelta(minutes=15)
CHALLENGE_TTL = timedelta(minutes=5)
MAX_MFA_ATTEMPTS = 5
# Wrong TOTP codes across challenges since the last successful sign-in. Without this, a holder
# of the password could loop login -> 5 guesses -> login and brute-force the 6-digit code.
MAX_MFA_FAILURES = 10
SESSION_TTL = timedelta(hours=8)
IDLE_TIMEOUT = timedelta(minutes=int(os.getenv('ADMIN_IDLE_TIMEOUT_MINUTES', '15')))
RESET_REQUESTS_PER_HOUR = 3
GENERIC_LOGIN_ERROR = 'Incorrect email or password.'


# ---------- request models ----------

class Camel(BaseModel):
    model_config = ConfigDict(extra='forbid', alias_generator=to_camel, populate_by_name=True, str_strip_whitespace=True)


def _check_password_policy(v: str) -> str:
    rules = [len(v) >= 12, re.search(r'[A-Z]', v), re.search(r'[a-z]', v), re.search(r'[0-9]', v), re.search(r'[^A-Za-z0-9]', v)]
    if not all(rules):
        raise ValueError('Password does not meet the requirements')
    return v


class LoginBody(Camel):
    email: str = Field(min_length=3, max_length=254, pattern=r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
    password: str = Field(min_length=1, max_length=128)


class MfaBody(Camel):
    challenge_id: str = Field(min_length=32, max_length=128)
    code: str = Field(pattern=r'^[0-9]{6}$')


class ForgotBody(Camel):
    email: str = Field(min_length=3, max_length=254, pattern=r'^[^@\s]+@[^@\s]+\.[^@\s]+$')


class ResetBody(Camel):
    token: str = Field(min_length=16, max_length=512)
    new_password: str = Field(max_length=128)
    _policy = field_validator('new_password')(_check_password_policy)


class ProfileBody(Camel):
    display_name: str = Field(min_length=2, max_length=80)
    phone: str | None = Field(default=None, max_length=16)

    @field_validator('display_name')
    @classmethod
    def clean_name(cls, v: str) -> str:
        if any(ord(c) < 32 for c in v) or '<' in v or '>' in v:
            raise ValueError('Name contains characters that are not allowed')
        return v

    @field_validator('phone')
    @classmethod
    def indian_mobile(cls, v: str | None) -> str | None:
        if v in (None, ''):
            return None
        if not re.fullmatch(r'\+91[6-9][0-9]{9}', v):
            raise ValueError('Use +91 followed by a 10-digit mobile number')
        return v


class ChangePasswordBody(Camel):
    current_password: str = Field(min_length=1, max_length=128)
    new_password: str = Field(max_length=128)
    _policy = field_validator('new_password')(_check_password_policy)


# ---------- helpers ----------

def _now(c: Connection) -> datetime:
    return c.execute(text('SELECT clock_timestamp()')).scalar_one()


def _iso(dt: datetime | None) -> str | None:
    return dt.astimezone(timezone.utc).isoformat().replace('+00:00', 'Z') if dt else None


def _client_ip(request: Request) -> str | None:
    host = request.client.host if request.client else None
    try:
        return str(ipaddress.ip_address(host)) if host else None
    except ValueError:
        return None


def _browser(ua: str) -> str:
    browser = 'Edge' if 'Edg/' in ua else 'Firefox' if 'Firefox/' in ua else 'Chrome' if 'Chrome/' in ua else 'Safari' if 'Safari/' in ua else 'Browser'
    os_name = 'Windows' if 'Windows' in ua else 'Android' if 'Android' in ua else 'iOS' if ('iPhone' in ua or 'iPad' in ua) else 'macOS' if 'Mac OS' in ua else 'Linux' if 'Linux' in ua else 'Unknown OS'
    return f'{browser} on {os_name}'


def _mask_email(email: str) -> str:
    local, _, domain = email.partition('@')
    return f"{local[:2]}{'•' * max(len(local) - 2, 3)}@{domain}"


def _audit(c: Connection, actor: uuid.UUID | None, action: str, target_type: str, target_id: uuid.UUID | None, ip: str | None, **details) -> None:
    c.execute(
        text('INSERT INTO operations.audit_logs(id,actor_id,action,target_type,target_id,occurred_at,details,ip_address) '
             'VALUES(:id,:actor,:action,:tt,:tid,clock_timestamp(),CAST(:details AS jsonb),CAST(:ip AS inet))'),
        dict(id=uuid.uuid4(), actor=actor, action=action, tt=target_type, tid=target_id, details=json.dumps(details), ip=ip),
    )


def _security_event(c: Connection, user_id: uuid.UUID | None, event: str, severity: str, **details) -> None:
    c.execute(
        text('INSERT INTO operations.security_events(id,user_id,event_type,severity,occurred_at,details) '
             'VALUES(:id,:uid,:ev,:sev,clock_timestamp(),CAST(:details AS jsonb))'),
        dict(id=uuid.uuid4(), uid=user_id, ev=event, sev=severity, details=json.dumps(details)),
    )


def _login_event(c: Connection, user_id: uuid.UUID | None, outcome: str, email_digest: str, ip: str | None, reason: str | None = None) -> None:
    c.execute(
        text("INSERT INTO iam.login_events(id,user_id,outcome,occurred_at,ip_digest,email_digest,channel,reason) "
             "VALUES(:id,:uid,:outcome,clock_timestamp(),:ipd,:ed,'ADMIN_WEB',:reason)"),
        dict(id=uuid.uuid4(), uid=user_id, outcome=outcome, ipd=keyed_digest(ip) if ip else None, ed=email_digest, reason=reason),
    )


def _admin_by(c: Connection, where: str, **params) -> dict | None:
    """An ACTIVE user holding at least one admin role and an active TOTP factor."""
    # `where` is always a literal from this module (CR-031 Bandit review).
    row = c.execute(
        # nosemgrep: python.sqlalchemy.security.audit.avoid-sqlalchemy-text.avoid-sqlalchemy-text (only literal WHERE fragments; values are bound)
        text(f'''SELECT u.id, u.firebase_uid, u.email, u.display_name, u.phone, u.status
                 FROM iam.users u
                 WHERE {where} AND u.status='ACTIVE'
                   AND EXISTS(SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=u.id AND r.code = ANY(:admin_roles))
                   AND EXISTS(SELECT 1 FROM iam.mfa_factors f WHERE f.user_id=u.id AND f.disabled_at IS NULL)'''),  # nosec B608
        dict(params, admin_roles=list(ADMIN_ROLES)),
    ).mappings().first()
    return dict(row) if row else None


def _profile(c: Connection, user: dict) -> dict:
    roles = [r for (r,) in c.execute(
        text('SELECT r.code FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=:u AND r.code = ANY(:admin_roles) ORDER BY r.code'),
        dict(u=user['id'], admin_roles=list(ADMIN_ROLES)))]
    permissions = [p for (p,) in c.execute(
        text('''SELECT DISTINCT p.code FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id
                JOIN iam.role_permissions rp ON rp.role_id=r.id JOIN iam.permissions p ON p.id=rp.permission_id
                WHERE ur.user_id=:u AND r.code = ANY(:admin_roles) ORDER BY p.code'''),
        dict(u=user['id'], admin_roles=list(ADMIN_ROLES)))]
    last_login = c.execute(text("SELECT max(occurred_at) FROM iam.login_events WHERE user_id=:u AND channel='ADMIN_WEB' AND outcome='SUCCESS'"), dict(u=user['id'])).scalar()
    pw_changed = c.execute(text("SELECT max(occurred_at) FROM operations.audit_logs WHERE target_id=:u AND action IN ('admin.password_changed','admin.password_reset')"), dict(u=user['id'])).scalar()
    return {
        'id': str(user['id']),
        'email': user['email'],
        'displayName': user['display_name'],
        'phone': user['phone'],
        'roles': roles,
        'permissions': permissions,
        'mfaEnabled': True,
        'lastLoginAt': _iso(last_login),
        'passwordChangedAt': _iso(pw_changed),
    }


def _guard_key_configured() -> None:
    try:
        keyed_digest('probe')
    except MfaKeyMissing:
        raise HTTPException(503, 'Admin MFA is not configured') from None


class AdminContext:
    def __init__(self, user: dict, session_id: uuid.UUID, ip: str | None, session_digest: str):
        self.user, self.session_id, self.ip = user, session_id, ip
        self.session_digest = session_digest


def current_admin(request: Request, credentials: HTTPAuthorizationCredentials | None = Depends(bearer)) -> AdminContext:
    cookie = request.cookies.get(ADMIN_COOKIE)
    if cookie and request.method not in {'GET', 'HEAD', 'OPTIONS'}:
        _require_admin_web(request)
    # Existing local integration clients may authenticate outside the browser (local/test only;
    # hosted profiles accept the browser cookie and nothing else, CR-031).
    token = cookie if cookie is not None else (
        credentials.credentials
        if credentials and 'origin' not in request.headers and runtime_profile.dev_auth_allowed() else ''
    )
    if not re.fullmatch(r'[A-Za-z0-9_-]{16,128}', token):
        raise HTTPException(401, 'Your session has ended. Sign in again.')
    session_digest = token_digest(token)
    with engine().begin() as c:
        row = c.execute(
            text('''SELECT s.id, s.user_id, s.last_active_at, clock_timestamp() AS now FROM iam.sessions s
                    WHERE s.token_digest=:d AND s.kind='ADMIN_WEB' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()'''),
            dict(d=session_digest),
        ).mappings().first()
        user = row and _admin_by(c, 'u.id=:id', id=row['user_id'])
        if not row or not user:
            raise HTTPException(401, 'Your session has ended. Sign in again.')
        idle_for = row['now'] - row['last_active_at']
        if idle_for > IDLE_TIMEOUT:
            c.execute(text('UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE id=:id'), dict(id=row['id']))
            _audit(c, user['id'], 'admin.session_idle_expired', 'iam.session', row['id'], _client_ip(request))
        elif idle_for > timedelta(seconds=30):
            c.execute(text('UPDATE iam.sessions SET last_active_at=clock_timestamp() WHERE id=:id'), dict(id=row['id']))
    # Raised after the block so the revocation above is committed.
    if idle_for > IDLE_TIMEOUT:
        raise HTTPException(401, 'You were signed out after a period of inactivity.')
    return AdminContext(user, row['id'], _client_ip(request), session_digest)


def _open_session(c: Connection, user: dict, ip: str | None, ua: str, email_digest: str, **audit) -> tuple[str, dict, dict]:
    """Create the admin session row, record the successful login. Returns (token, session row, profile)."""
    token = secrets.token_urlsafe(32)
    session = c.execute(
        text('''INSERT INTO iam.sessions(id,user_id,token_digest,expires_at,kind,user_agent,ip_address)
                VALUES(:id,:u,:d,clock_timestamp()+:ttl,'ADMIN_WEB',:ua,CAST(:ip AS inet)) RETURNING id, expires_at'''),
        dict(id=uuid.uuid4(), u=user['id'], d=token_digest(token), ttl=SESSION_TTL, ua=ua or None, ip=ip),
    ).mappings().one()
    _login_event(c, user['id'], 'SUCCESS', email_digest, ip)
    _audit(c, user['id'], 'admin.login', 'iam.session', session['id'], ip, **audit)
    return token, session, _profile(c, user)


def _is_browser(request: Request) -> bool:
    """Browsers get an HttpOnly cookie and must come from the admin web origin; dev API clients get a bearer token."""
    browser = 'origin' in request.headers or 'x-tellus-admin-request' in request.headers
    if browser or not runtime_profile.dev_auth_allowed():
        _require_admin_web(request)
        return True
    return False


def _grant(response: Response, browser: bool, token: str, session: dict, profile: dict) -> dict:
    grant = {'sessionId': str(session['id']), 'expiresAt': _iso(session['expires_at']), 'admin': profile}
    if browser:
        response.set_cookie(ADMIN_COOKIE, token, max_age=int(SESSION_TTL.total_seconds()), path='/',
                            secure=True, httponly=True, samesite='strict')
        return grant
    return {**grant, 'accessToken': token}


# ---------- endpoints ----------

@router.post('/login')
def login(body: LoginBody, request: Request, response: Response, _rl=ip_limit):
    skip_mfa = runtime_profile.admin_mfa_skipped()
    browser = _is_browser(request) if skip_mfa else False
    _guard_key_configured()
    email = body.email.lower()
    email_digest = keyed_digest(email)
    ip = _client_ip(request)
    with engine().begin() as c:
        # Serialize attempts for one email so concurrent guesses can't exceed the limit.
        c.execute(text('SELECT pg_advisory_xact_lock(hashtext(:d))'), dict(d=email_digest))
        failures = c.execute(
            text('''SELECT occurred_at FROM iam.login_events
                    WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome IN ('PASSWORD_FAILED','NOT_ADMIN')
                      AND occurred_at > clock_timestamp() - :lockout
                      AND occurred_at > coalesce((SELECT max(occurred_at) FROM iam.login_events
                                                  WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome IN ('PASSWORD_OK','SUCCESS')), '-infinity')
                    ORDER BY occurred_at DESC LIMIT :n'''),
            dict(d=email_digest, lockout=LOCKOUT, n=MAX_FAILED_LOGINS),
        ).scalars().all()
        mfa_failures = c.execute(
            text('''SELECT occurred_at FROM iam.login_events
                    WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome='MFA_FAILED'
                      AND occurred_at > clock_timestamp() - :lockout
                      AND occurred_at > coalesce((SELECT max(occurred_at) FROM iam.login_events
                                                  WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome='SUCCESS'), '-infinity')
                    ORDER BY occurred_at DESC LIMIT :n'''),
            dict(d=email_digest, lockout=LOCKOUT, n=MAX_MFA_FAILURES),
        ).scalars().all()
        if len(mfa_failures) >= MAX_MFA_FAILURES:
            failures = mfa_failures
        if len(failures) >= MAX_FAILED_LOGINS or len(mfa_failures) >= MAX_MFA_FAILURES:
            remaining = failures[-1] + LOCKOUT - _now(c)
            minutes = max(1, -(-int(remaining.total_seconds()) // 60))
            _login_event(c, None, 'LOCKED', email_digest, ip)
            locked_error = HTTPException(429, f"Too many failed attempts. Try again in {minutes} minute{'s' if minutes != 1 else ''}.")
        else:
            locked_error = None
    if locked_error:
        raise locked_error

    uid = idp.provider.verify_password(email, body.password)

    with engine().begin() as c:
        user = _admin_by(c, 'u.firebase_uid=:uid', uid=uid) if uid else None
        if not user or (user['email'] or '').lower() != email:
            _login_event(c, None, 'NOT_ADMIN' if uid else 'PASSWORD_FAILED', email_digest, ip)
            recent = c.execute(
                text("SELECT count(*) FROM iam.login_events WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome IN ('PASSWORD_FAILED','NOT_ADMIN') AND occurred_at > clock_timestamp() - :lockout"),
                dict(d=email_digest, lockout=LOCKOUT)).scalar_one()
            if recent == MAX_FAILED_LOGINS:
                _security_event(c, None, 'ADMIN_LOGIN_LOCKED', 'MEDIUM', email_digest=email_digest)
            failed = True
        elif skip_mfa:
            failed = False
            _login_event(c, user['id'], 'PASSWORD_OK', email_digest, ip)
            ua = (request.headers.get('user-agent') or '')[:512]
            token, session, profile = _open_session(c, user, ip, ua, email_digest, mfa='skipped (demo)')
        else:
            failed = False
            _login_event(c, user['id'], 'PASSWORD_OK', email_digest, ip)
            # One open challenge per admin.
            c.execute(text('UPDATE iam.mfa_challenges SET consumed_at=clock_timestamp() WHERE user_id=:u AND consumed_at IS NULL'), dict(u=user['id']))
            challenge = secrets.token_urlsafe(32)
            expires = c.execute(
                text('INSERT INTO iam.mfa_challenges(id,user_id,challenge_digest,expires_at) VALUES(:id,:u,:d,clock_timestamp()+:ttl) RETURNING expires_at'),
                dict(id=uuid.uuid4(), u=user['id'], d=token_digest(challenge), ttl=CHALLENGE_TTL),
            ).scalar_one()
    if failed:
        raise HTTPException(401, GENERIC_LOGIN_ERROR)
    if skip_mfa:
        return {'method': 'NONE', **_grant(response, browser, token, session, profile)}
    return {'challengeId': challenge, 'method': 'TOTP', 'maskedEmail': _mask_email(user['email']), 'expiresAt': _iso(expires)}


@router.post('/mfa/verify')
def verify_mfa(body: MfaBody, request: Request, response: Response, _rl=ip_limit):
    browser = _is_browser(request)
    _guard_key_configured()
    ip = _client_ip(request)
    ua = (request.headers.get('user-agent') or '')[:512]
    outcome: str
    with engine().begin() as c:
        ch = c.execute(
            text('''SELECT id, user_id, attempts FROM iam.mfa_challenges
                    WHERE challenge_digest=:d AND consumed_at IS NULL AND expires_at>clock_timestamp() FOR UPDATE'''),
            dict(d=token_digest(body.challenge_id)),
        ).mappings().first()
        user = ch and _admin_by(c, 'u.id=:id', id=ch['user_id'])
        if not ch or not user:
            raise HTTPException(401, 'This verification has expired. Sign in again.')
        factor = c.execute(
            text('SELECT id, secret_ciphertext, last_used_step FROM iam.mfa_factors WHERE user_id=:u AND disabled_at IS NULL FOR UPDATE'),
            dict(u=user['id'])).mappings().one()
        step = verify_totp(decrypt_secret(factor['secret_ciphertext']), body.code, factor['last_used_step'])
        email_digest = keyed_digest(user['email'].lower())
        if step is None:
            attempts = ch['attempts'] + 1
            exhausted = attempts >= MAX_MFA_ATTEMPTS
            c.execute(text('UPDATE iam.mfa_challenges SET attempts=:a, consumed_at=CASE WHEN :x THEN clock_timestamp() END WHERE id=:id'),
                      dict(a=attempts, x=exhausted, id=ch['id']))
            _login_event(c, user['id'], 'MFA_FAILED', email_digest, ip)
            if exhausted:
                _security_event(c, user['id'], 'ADMIN_MFA_EXHAUSTED', 'MEDIUM')
            recent = c.execute(
                text('''SELECT count(*) FROM iam.login_events
                        WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome='MFA_FAILED'
                          AND occurred_at > clock_timestamp() - :lockout
                          AND occurred_at > coalesce((SELECT max(occurred_at) FROM iam.login_events
                                                      WHERE channel='ADMIN_WEB' AND email_digest=:d AND outcome='SUCCESS'), '-infinity')'''),
                dict(d=email_digest, lockout=LOCKOUT)).scalar_one()
            if recent == MAX_MFA_FAILURES:
                _security_event(c, user['id'], 'ADMIN_MFA_LOCKED', 'HIGH', email_digest=email_digest)
            outcome = 'exhausted' if exhausted else 'wrong'
        else:
            outcome = 'ok'
            c.execute(text('UPDATE iam.mfa_challenges SET consumed_at=clock_timestamp() WHERE id=:id'), dict(id=ch['id']))
            c.execute(text('UPDATE iam.mfa_factors SET last_used_step=:s WHERE id=:id'), dict(s=step, id=factor['id']))
            token, session, profile = _open_session(c, user, ip, ua, email_digest)
    if outcome == 'exhausted':
        raise HTTPException(401, 'Too many incorrect codes. Sign in again.')
    if outcome == 'wrong':
        raise HTTPException(400, 'That code is not correct. Check your authenticator app and try again.')
    return _grant(response, browser, token, session, profile)


def _send_reset(email: str) -> None:
    try:
        idp.provider.send_password_reset(email)
    except Exception as exc:  # Runs after the response; never surfaces to the caller.
        log.warning('password reset email failed: %s', type(exc).__name__)


@router.post('/password/forgot', status_code=204)
def forgot_password(body: ForgotBody, request: Request, background: BackgroundTasks, _rl=ip_limit):
    """Always 204. The identity-provider call runs after the response is sent, so response
    time does not reveal whether the email belongs to an admin."""
    _guard_key_configured()
    email = body.email.lower()
    with engine().begin() as c:
        user = _admin_by(c, 'lower(u.email)=:e', e=email)
        if not user:
            return Response(status_code=204)
        recent = c.execute(
            text("SELECT count(*) FROM operations.audit_logs WHERE target_id=:u AND action='admin.password_reset_requested' AND occurred_at>clock_timestamp()-interval '1 hour'"),
            dict(u=user['id'])).scalar_one()
        if recent >= RESET_REQUESTS_PER_HOUR:
            _security_event(c, user['id'], 'ADMIN_RESET_RATE_LIMITED', 'LOW')
            return Response(status_code=204)
        _audit(c, None, 'admin.password_reset_requested', 'iam.user', user['id'], _client_ip(request))
    background.add_task(_send_reset, email)
    return Response(status_code=204)


@router.post('/password/reset', status_code=204)
def reset_password(body: ResetBody, request: Request, _rl=ip_limit):
    _guard_key_configured()
    try:
        email = idp.provider.confirm_password_reset(body.token, body.new_password)
    except idp.InvalidResetToken:
        raise HTTPException(400, 'This reset link is invalid or has expired. Request a new one.') from None
    with engine().begin() as c:
        user = _admin_by(c, 'lower(u.email)=:e', e=email.lower())
        if user:
            n = c.execute(text("UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE user_id=:u AND kind='ADMIN_WEB' AND revoked_at IS NULL"), dict(u=user['id'])).rowcount
            _audit(c, user['id'], 'admin.password_reset', 'iam.user', user['id'], _client_ip(request), sessions_revoked=n)
            _security_event(c, user['id'], 'ADMIN_PASSWORD_RESET', 'LOW')
    return Response(status_code=204)


@router.get('/me')
def me(ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        return _profile(c, ctx.user)


@router.patch('/me')
def update_me(body: ProfileBody, ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        c.execute(text('UPDATE iam.users SET display_name=:n, phone=:p WHERE id=:u'), dict(n=body.display_name, p=body.phone, u=ctx.user['id']))
        _audit(c, ctx.user['id'], 'admin.profile_updated', 'iam.user', ctx.user['id'], ctx.ip,
               changed=[k for k, old, new in (('displayName', ctx.user['display_name'], body.display_name), ('phone', ctx.user['phone'], body.phone)) if old != new])
        user = _admin_by(c, 'u.id=:id', id=ctx.user['id'])
        return _profile(c, user)


@router.post('/password/change', status_code=204)
def change_password(body: ChangePasswordBody, ctx: AdminContext = Depends(current_admin)):
    if body.current_password == body.new_password:
        raise HTTPException(400, 'Choose a password you have not used for this account.')
    if not idp.provider.change_password(ctx.user['email'], body.current_password, body.new_password):
        raise HTTPException(400, 'Your current password is not correct.')
    with engine().begin() as c:
        n = c.execute(
            text("UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE user_id=:u AND kind='ADMIN_WEB' AND revoked_at IS NULL AND id<>:s"),
            dict(u=ctx.user['id'], s=ctx.session_id)).rowcount
        _audit(c, ctx.user['id'], 'admin.password_changed', 'iam.user', ctx.user['id'], ctx.ip, sessions_revoked=n)
    return Response(status_code=204)


@router.get('/sessions')
def list_sessions(ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        rows = c.execute(
            text('''SELECT id, user_agent, host(ip_address) AS ip, created_at, last_active_at, expires_at FROM iam.sessions
                    WHERE user_id=:u AND kind='ADMIN_WEB' AND revoked_at IS NULL AND expires_at>clock_timestamp()
                      AND last_active_at > clock_timestamp() - :idle
                    ORDER BY last_active_at DESC'''),
            dict(u=ctx.user['id'], idle=IDLE_TIMEOUT)).mappings().all()
    return [{
        'id': str(r['id']),
        'current': r['id'] == ctx.session_id,
        'browser': _browser(r['user_agent'] or ''),
        'ipAddress': r['ip'] or 'Unknown',
        'location': None,
        'createdAt': _iso(r['created_at']),
        'lastActiveAt': _iso(r['last_active_at']),
        'expiresAt': _iso(r['expires_at']),
    } for r in rows]


@router.delete('/sessions/{session_id}', status_code=204)
def revoke_session(session_id: uuid.UUID, ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        n = c.execute(
            text("UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE id=:id AND user_id=:u AND kind='ADMIN_WEB' AND revoked_at IS NULL"),
            dict(id=session_id, u=ctx.user['id'])).rowcount
        if not n:
            # Another admin's session is "not found", never "forbidden".
            raise HTTPException(404, 'Session not found.')
        _audit(c, ctx.user['id'], 'admin.session_revoked', 'iam.session', session_id, ctx.ip)
    return Response(status_code=204)


@router.post('/sessions/revoke-others')
def revoke_others(ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        n = c.execute(
            text("UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE user_id=:u AND kind='ADMIN_WEB' AND revoked_at IS NULL AND id<>:s"),
            dict(u=ctx.user['id'], s=ctx.session_id)).rowcount
        _audit(c, ctx.user['id'], 'admin.sessions_revoked_others', 'iam.user', ctx.user['id'], ctx.ip, count=n)
    return {'revoked': n}


@router.post('/logout', status_code=204)
def logout(ctx: AdminContext = Depends(current_admin)):
    with engine().begin() as c:
        c.execute(text('UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE id=:id'), dict(id=ctx.session_id))
        _audit(c, ctx.user['id'], 'admin.logout', 'iam.session', ctx.session_id, ctx.ip)
    response = Response(status_code=204)
    response.delete_cookie(ADMIN_COOKIE, path='/', secure=True, httponly=True, samesite='strict')
    return response
