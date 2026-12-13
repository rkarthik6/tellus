"""Shared helpers for the admin web database tests (test_admin_*.py). Not collected by pytest.

Real bookings are made through the booking engine (demo booking API on PostgreSQL). Admin
sessions are inserted directly, since sign-in itself is covered by test_admin_auth.py.
"""
import os
import secrets
import uuid
from datetime import timedelta

import psycopg
import pytest
from fastapi.testclient import TestClient

from app import booking_store, user_api
from app.admin_cli import provision_admin
from app.admin_crypto import token_digest
from app.details_api import sample_availability
from app.ground_catalogue import today
from app.main import app

client = TestClient(app)

ENV = dict(APP_ENV='test', PITCHGO_DEMO_BOOKING='1', PITCHGO_LOCAL_AUTH='1', PITCHGO_IDENTITY_STORE='postgres',
           PITCHGO_BOOKING_STORE='postgres', PITCHGO_RATE_SESSION='0/60', PITCHGO_RATE_ADMIN_DATA='0/60')


def connect_admin():
    url = os.environ.get('MIGRATION_DATABASE_URL')
    if not url or not os.environ.get('DATABASE_URL') or not os.environ.get('PITCHGO_MFA_ENCRYPTION_KEY'):
        pytest.fail('MIGRATION_DATABASE_URL, DATABASE_URL and PITCHGO_MFA_ENCRYPTION_KEY are required')
    return psycopg.connect(url, autocommit=True)


def postgres_booking_env(mp: pytest.MonkeyPatch) -> None:
    for k, v in ENV.items():
        mp.setenv(k, v)
    mp.setattr(user_api, 'identity', lambda token: token)


def admin_session(db, user_id) -> str:
    token = secrets.token_urlsafe(32)
    db.execute("""INSERT INTO iam.sessions(id,user_id,token_digest,expires_at,kind,created_at,last_active_at)
                  VALUES(%s,%s,%s,clock_timestamp()+interval '1 hour','ADMIN_WEB',clock_timestamp(),clock_timestamp())""",
               (uuid.uuid4(), user_id, token_digest(token)))
    return token


def make_admins(db, run: str, prefix: str, roles: dict[str, str]) -> dict:
    """{'ops': 'OPERATIONS_ADMIN', ...} -> {'ops': {'id': uuid, 'token': str}, ...}"""
    out = {}
    for key, role in roles.items():
        uid, _ = provision_admin(db, email=f'{prefix}-{key}.{run}@pitchgo.test', name=f'{prefix} {key}', firebase_uid=f'{prefix}-{key}-{run}', roles=[role])
        out[key] = dict(id=uid, token=admin_session(db, uid))
    return out


def mobile_login(firebase_uid: str) -> dict:
    body = {'firebase_id_token': firebase_uid, 'installation_id': str(uuid.uuid4()), 'platform': 'ANDROID', 'app_version': '1.0'}
    r = client.post('/api/v1/auth/session', json=body)
    assert r.status_code == 200, r.text
    return {'Authorization': 'Bearer ' + r.json()['access_token']}


def open_selection(ground_index: int, days_ahead: int, team: str, skip: int = 0) -> dict:
    """A future session with the full ground free (bookings are full-ground only since 2026-12-03)."""
    day = today() + timedelta(days=days_ahead)
    gid = f'demo-0-{ground_index}'
    found = []
    for s in sample_availability(gid, day, 'pitch-1', 'TENNIS', 'T20')['sessions']:
        start, end = booking_store.period_of(gid, s['id'])
        if s['full_ground'] and booking_store.bookable(start, end):
            found.append(dict(ground_id=gid, match_date=str(day), area='pitch-1', ball='TENNIS', format='T20',
                              session_id=s['id'], side='FULL', team_name=team))
    if len(found) <= skip:
        pytest.skip('no open session for this ground/day')
    return found[skip]


def hold(h: dict, selection: dict) -> dict:
    q = client.post('/api/v1/demo/bookings/quotes', json=selection, headers=h)
    assert q.status_code == 200, q.text
    r = client.post('/api/v1/demo/bookings/holds', json={'quote_id': q.json()['id'], 'request_id': str(uuid.uuid4()), 'accept_policy': True}, headers=h)
    assert r.status_code == 200, r.text
    return r.json()


def pay(h: dict, hold_id: str) -> None:
    r = client.post(f'/api/v1/demo/bookings/holds/{hold_id}/simulate-payment', json={'request_id': str(uuid.uuid4()), 'outcome': 'SUCCESS'}, headers=h)
    assert r.status_code == 200 and r.json()['status'] == 'CONFIRMED', r.text


def cancel(h: dict, booking_id: str) -> None:
    r = client.post(f'/api/v1/demo/bookings/{booking_id}/cancel', json={'request_id': str(uuid.uuid4()), 'expected_revision': 0}, headers=h)
    assert r.status_code == 200 and r.json()['status'] == 'CANCELLED', r.text


def lapse(db, quote_id: str) -> None:
    """guard_hold_status forbids editing holds; bypass triggers for this one statement to simulate time passing."""
    with db.transaction():
        db.execute('SET LOCAL session_replication_role = replica')
        db.execute("UPDATE reservation.holds SET expires_at=now()-interval '1 second' WHERE quote_id=%s", (quote_id,))


def admin_get(admins: dict, who: str, path: str, **params):
    return client.get(path, params=params, headers={'Authorization': f"Bearer {admins[who]['token']}"})
