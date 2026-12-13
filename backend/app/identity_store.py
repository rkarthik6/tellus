"""Customer identity and session storage behind the mobile auth endpoints.

Two interchangeable stores:
  PostgresStore  iam.users / iam.user_profiles / iam.sessions (kind MOBILE) through the runtime
                 role. Every request transaction binds the bearer token with iam.mobile_bind(),
                 so RLS only exposes the caller's own rows (database/mobile_identity.sql).
  MemoryStore    the original single-process dicts. Kept for unit tests and offline
                 development; state is lost on restart and it cannot run with several workers.

Selection: PITCHGO_IDENTITY_STORE=postgres|memory. Default: postgres when DATABASE_URL is set.
Session dicts have the same shape in both stores:
  {uid (Firebase UID), user_id, id (session id), installation_id, platform, app_version, expires (epoch s)}
"""
import hashlib
import os
import secrets
import threading
import time
import uuid
from contextlib import contextmanager

from fastapi import HTTPException
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

TTL = 900
PROFILE_FIELDS = ('player_type', 'preferred_format', 'home_city')

# In-memory state. user_api re-exports these; tests and the booking simulator use them directly.
lock = threading.RLock()
users: dict[str, dict] = {}
sessions: dict[str, dict] = {}


def digest(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def _invalid() -> HTTPException:
    return HTTPException(401, 'Invalid session')


def _public(user: dict) -> dict:
    # The phone number is never returned by the profile endpoints (same as the PostgreSQL store).
    return {k: v for k, v in user.items() if k != 'phone'}


class MemoryStore:
    name = 'memory'

    @staticmethod
    def _live(key, s=None):
        current = sessions.get(key)
        if current is None or (s is not None and current is not s) or current['expires'] <= time.time():
            return None
        if users[current['uid']]['status'] != 'ACTIVE':
            return None
        return current

    def _issue(self, uid, installation, platform, version, sid=None):
        token = secrets.token_urlsafe(32)
        sid = sid or str(uuid.uuid4())
        sessions[digest(token)] = {
            'uid': uid, 'user_id': users[uid]['id'], 'id': sid, 'installation_id': str(installation),
            'platform': platform, 'app_version': version, 'expires': time.time() + TTL,
        }
        return token, sid

    def sign_in(self, uid, installation, platform, version, phone=None):
        with lock:
            user = users.setdefault(uid, {'id': str(uuid.uuid4()), 'display_name': 'Player', 'status': 'ACTIVE',
                                          'player_type': None, 'preferred_format': None, 'home_city': None})
            if user['status'] != 'ACTIVE':
                raise HTTPException(403, 'Account unavailable')
            if phone:
                user['phone'] = phone
            for k, s in list(sessions.items()):
                if s['expires'] <= time.time() or (s['uid'] == uid and s['installation_id'] == str(installation)):
                    sessions.pop(k)
            return self._issue(uid, installation, platform, version)

    def resolve(self, key):
        with lock:
            return self._live(key)

    def refresh(self, key, s, uid, installation, platform, version, phone=None):
        with lock:
            if uid != s['uid'] or str(installation) != s['installation_id'] or not self._live(key, s):
                return None
            if phone:
                users[uid]['phone'] = phone
            sessions.pop(key)
            return self._issue(uid, installation, platform, version, s['id'])

    def user_id(self, key, s):
        with lock:
            if not self._live(key, s):
                raise _invalid()
            return users[s['uid']]['id']

    def profile(self, key, s):
        with lock:
            if not self._live(key, s):
                raise _invalid()
            return _public(users[s['uid']])

    def update_profile(self, key, s, fields):
        with lock:
            if not self._live(key, s):
                raise _invalid()
            users[s['uid']].update(fields)
            return _public(users[s['uid']])

    def selected_city(self, key, s):
        with lock:
            return users[s['uid']].get('selected_city')

    def set_selected_city(self, key, s, city):
        with lock:
            if not self._live(key, s):
                raise _invalid()
            users[s['uid']]['selected_city'] = city

    def list_sessions(self, key, s):
        with lock:
            return [{k: x[k] for k in ('id', 'installation_id', 'platform', 'app_version', 'expires')}
                    for x in sessions.values() if x['uid'] == s['uid'] and x['expires'] > time.time()]

    def revoke_session(self, key, s, sid):
        with lock:
            for k, x in list(sessions.items()):
                if x['uid'] == s['uid'] and x['id'] == str(sid):
                    sessions.pop(k)
                    return True
            return False

    def logout(self, key, s):
        with lock:
            sessions.pop(key, None)

    def logout_all(self, key, s):
        with lock:
            for k, x in list(sessions.items()):
                if x['uid'] == s['uid']:
                    sessions.pop(k)

    def revoke_device(self, key, s, installation):
        with lock:
            keys = [k for k, x in sessions.items() if x['uid'] == s['uid'] and x['installation_id'] == str(installation)]
            for k in keys:
                sessions.pop(k)
            return bool(keys)

    def request_deletion(self, key, s, uid):
        with lock:
            if uid != s['uid'] or not self._live(key, s):
                return None
            request_id = str(uuid.uuid4())
            users[uid].update(status='DELETION_PENDING', deletion_request_id=request_id)
            for k, x in list(sessions.items()):
                if x['uid'] == uid:
                    sessions.pop(k)
            return request_id


class PostgresStore:
    name = 'postgres'

    @staticmethod
    def _engine():
        from app.db import engine
        return engine()

    @contextmanager
    def bound(self, key):
        """A transaction in which RLS exposes only the session owner's rows. 401 if not live."""
        with self._engine().begin() as c:
            row = c.execute(text('SELECT * FROM iam.mobile_bind(:d)'), {'d': key}).mappings().first()
            if row is None:
                raise _invalid()
            yield c, row

    @contextmanager
    def bound_user(self, user_id):
        """A transaction acting as `user_id` without a session token, for server-verified flows
        only (a payment-provider callback after its signature and server-side payment checks).
        The tx_* gateways still refuse unknown or inactive users. Never pass a client-supplied id."""
        with self._engine().begin() as c:
            c.execute(text("SELECT set_config('app.actor_id', :u, true)"), {'u': str(uuid.UUID(str(user_id)))})
            yield c

    @staticmethod
    def _session(row):
        return {
            'uid': row['o_firebase_uid'], 'user_id': str(row['o_user']), 'id': str(row['o_session']),
            'installation_id': str(row['o_installation']), 'platform': row['o_platform'],
            'app_version': row['o_app_version'], 'expires': row['o_expires'].timestamp(),
        }

    @staticmethod
    def _record_phone(c, token, uid, phone):
        # Same transaction as the new session, so the phone is saved only for a live, verified sign-in.
        if phone:
            c.execute(text('SELECT iam.mobile_record_phone(:d, :uid, :phone)'),
                      dict(d=digest(token), uid=str(uid), phone=phone))

    def sign_in(self, uid, installation, platform, version, phone=None):
        token = secrets.token_urlsafe(32)
        try:
            with self._engine().begin() as c:
                row = c.execute(
                    text('SELECT * FROM iam.mobile_sign_in(:uid, :inst, :platform, :version, :d, :ttl)'),
                    dict(uid=uid, inst=installation, platform=platform, version=version, d=digest(token), ttl=TTL),
                ).mappings().one()
                self._record_phone(c, token, uid, phone)
        except DBAPIError as exc:
            if getattr(exc.orig, 'sqlstate', None) == '28000':
                raise HTTPException(403, 'Account unavailable') from None
            raise
        return token, str(row['o_session'])

    def resolve(self, key):
        try:
            with self.bound(key) as (_, row):
                return self._session(row)
        except HTTPException:
            return None

    def refresh(self, key, s, uid, installation, platform, version, phone=None):
        token = secrets.token_urlsafe(32)
        with self._engine().begin() as c:
            row = c.execute(
                text('SELECT * FROM iam.mobile_refresh(:old, :uid, :inst, :platform, :version, :d, :ttl)'),
                dict(old=key, uid=uid, inst=installation, platform=platform, version=version, d=digest(token), ttl=TTL),
            ).mappings().first()
            if row:
                self._record_phone(c, token, uid, phone)
        return (token, str(row['o_session'])) if row else None

    def user_id(self, key, s):
        with self.bound(key) as (_, row):
            return str(row['o_user'])

    _PROFILE_SQL = text('''SELECT u.id, u.display_name, u.status, p.player_type, p.preferred_format, p.home_city, p.selected_city
                           FROM iam.users u LEFT JOIN iam.user_profiles p ON p.user_id=u.id
                           WHERE u.id=(SELECT iam.session_actor())''')

    def _profile(self, c):
        row = c.execute(self._PROFILE_SQL).mappings().first()
        if row is None:
            raise _invalid()
        return {**row, 'id': str(row['id'])}

    def profile(self, key, s):
        with self.bound(key) as (c, _):
            return self._profile(c)

    def update_profile(self, key, s, fields):
        with self.bound(key) as (c, _):
            if 'display_name' in fields:
                c.execute(text('UPDATE iam.users SET display_name=:n WHERE id=(SELECT iam.session_actor())'),
                          {'n': fields['display_name']})
            changes = {k: fields[k] for k in PROFILE_FIELDS if k in fields}
            if changes:
                assignments = ', '.join(f'{k}=:{k}' for k in changes)  # keys come from PROFILE_FIELDS only
                # nosemgrep: python.sqlalchemy.security.audit.avoid-sqlalchemy-text.avoid-sqlalchemy-text (only constant SQL fragments; values are bound)
                c.execute(text(f'UPDATE iam.user_profiles SET {assignments}, updated_at=clock_timestamp() '  # nosec B608
                               'WHERE user_id=(SELECT iam.session_actor())'), changes)
            return self._profile(c)

    def selected_city(self, key, s):
        with self.bound(key) as (c, _):
            return c.execute(text('SELECT selected_city FROM iam.user_profiles WHERE user_id=(SELECT iam.session_actor())')).scalar()

    def set_selected_city(self, key, s, city):
        with self.bound(key) as (c, _):
            c.execute(text('UPDATE iam.user_profiles SET selected_city=:c, updated_at=clock_timestamp() '
                           'WHERE user_id=(SELECT iam.session_actor())'), {'c': city})

    _LIVE = "kind='MOBILE' AND revoked_at IS NULL AND expires_at>clock_timestamp() AND user_id=(SELECT iam.session_actor())"

    def list_sessions(self, key, s):
        with self.bound(key) as (c, _):
            # nosemgrep: python.sqlalchemy.security.audit.avoid-sqlalchemy-text.avoid-sqlalchemy-text (only constant SQL fragments; values are bound)
            rows = c.execute(text(f'SELECT id, installation_id, platform, app_version, expires_at FROM iam.sessions '  # nosec B608 (_LIVE is a class constant)
                                  f'WHERE {self._LIVE} ORDER BY created_at')).mappings().all()
        return [{'id': str(r['id']), 'installation_id': str(r['installation_id']), 'platform': r['platform'],
                 'app_version': r['app_version'], 'expires': r['expires_at'].timestamp()} for r in rows]

    def _revoke(self, key, where, params=None):
        with self.bound(key) as (c, _):
            # `where` is a literal from the callers below.
            # nosemgrep: python.sqlalchemy.security.audit.avoid-sqlalchemy-text.avoid-sqlalchemy-text (only constant SQL fragments; values are bound)
            return c.execute(text(f'UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE {self._LIVE} AND {where}'),  # nosec B608
                             params or {}).rowcount

    def revoke_session(self, key, s, sid):
        return self._revoke(key, 'id=:id', {'id': sid}) > 0

    def logout(self, key, s):
        self._revoke(key, 'token_digest=:d', {'d': key})

    def logout_all(self, key, s):
        self._revoke(key, 'true')

    def revoke_device(self, key, s, installation):
        return self._revoke(key, 'installation_id=:i', {'i': installation}) > 0

    def request_deletion(self, key, s, uid):
        with self._engine().begin() as c:
            rid = c.execute(text('SELECT iam.mobile_request_deletion(:d, :uid)'), {'d': key, 'uid': uid}).scalar()
        return str(rid) if rid else None


MEMORY = MemoryStore()
POSTGRES = PostgresStore()


def store():
    name = os.getenv('PITCHGO_IDENTITY_STORE') or ('postgres' if os.getenv('DATABASE_URL') else 'memory')
    if name == 'postgres':
        return POSTGRES
    if name == 'memory':
        return MEMORY
    raise RuntimeError('PITCHGO_IDENTITY_STORE must be "postgres" or "memory"')
