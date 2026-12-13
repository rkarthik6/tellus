"""Customer privacy endpoints and the public account-deletion page (item 16, CR-023).

Session-bound (Bearer):
  GET  /api/v1/privacy/requests                   the caller's deletion and export requests
  POST /api/v1/privacy/exports                    request a data export -> {request_id, expires_at, download_path}
Firebase-verified (no session: after a deletion request the account is inactive and cannot sign in):
  POST /api/v1/privacy/deletion/status  {firebase_id_token}   the latest deletion request, or 404
  POST /api/v1/privacy/deletion/cancel  {firebase_id_token}   cancel during the 30-day grace period
Link-token (the link itself is the credential, valid 24 hours, shown once):
  GET  /api/v1/privacy/exports/download/{token}   JSON file with the customer's own data
Public:
  GET  /privacy/delete-account                    how to delete an account (Google Play requirement)

Gateways: database/privacy_retention.sql. Needs the PostgreSQL identity store (503 otherwise).
"""
import hashlib
import json
import secrets

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import HTMLResponse, Response
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app import user_api
from app.identity_store import store
from app.rate_limit import limit
from app.user_api import current

router = APIRouter(prefix='/api/v1/privacy')
page_router = APIRouter()
privacy_limit = Depends(limit('privacy', 'PITCHGO_RATE_PRIVACY', '20/60'))
TOKEN_CHARS = set('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_')


class IdentityBody(BaseModel):
    model_config = ConfigDict(extra='forbid')
    firebase_id_token: str = Field(min_length=1, max_length=16384)


def _engine():
    if store().name != 'postgres':
        raise HTTPException(503, 'Privacy requests need the PostgreSQL identity store')
    from app.db import engine
    return engine()


def _bound(ctx):
    if store().name != 'postgres':
        raise HTTPException(503, 'Privacy requests need the PostgreSQL identity store')
    return store().bound(ctx[0])


def _sqlstate(exc: DBAPIError):
    return getattr(exc.orig, 'sqlstate', None)


@router.get('/requests')
def requests(ctx=Depends(current)):
    with _bound(ctx) as (conn, _):
        return conn.execute(text('SELECT compliance.tx_privacy_requests()')).scalar_one()


@router.post('/exports', status_code=201)
def request_export(ctx=Depends(current), _rl=privacy_limit):
    token = secrets.token_urlsafe(32)
    try:
        with _bound(ctx) as (conn, _):
            row = conn.execute(text('SELECT compliance.tx_export_request(:d)'),
                               {'d': hashlib.sha256(token.encode()).hexdigest()}).scalar_one()
    except DBAPIError as exc:
        if _sqlstate(exc) == '55000':
            raise HTTPException(409, 'You can request one export every 24 hours') from None
        raise
    return {**row, 'download_path': '/api/v1/privacy/exports/download/' + token}


@router.get('/exports/download/{token}')
def download_export(token: str, _rl=privacy_limit):
    if not 20 <= len(token) <= 128 or not set(token) <= TOKEN_CHARS:
        raise HTTPException(404, 'Export link not found or expired')
    with _engine().begin() as conn:
        data = conn.execute(text('SELECT compliance.tx_export_download(:d)'),
                            {'d': hashlib.sha256(token.encode()).hexdigest()}).scalar_one()
    if data is None:
        raise HTTPException(404, 'Export link not found or expired')
    return Response(json.dumps(data, indent=2, default=str), media_type='application/json',
                    headers={'Content-Disposition': 'attachment; filename="pitchgo-my-data.json"'})


def _verified_uid(body: IdentityBody) -> str:
    return str(user_api.identity(body.firebase_id_token))


@router.post('/deletion/status')
def deletion_status(body: IdentityBody, _rl=privacy_limit):
    engine = _engine()
    uid = _verified_uid(body)
    with engine.begin() as conn:
        view = conn.execute(text('SELECT compliance.tx_deletion_status(:u)'), {'u': uid}).scalar_one()
    if view is None:
        raise HTTPException(404, 'No deletion request')
    return view


@router.post('/deletion/cancel')
def deletion_cancel(body: IdentityBody, _rl=privacy_limit):
    engine = _engine()
    uid = _verified_uid(body)
    try:
        with engine.begin() as conn:
            return conn.execute(text('SELECT compliance.tx_deletion_cancel(:u)'), {'u': uid}).scalar_one()
    except DBAPIError as exc:
        if _sqlstate(exc) == 'P0002':
            raise HTTPException(404, 'No deletion request') from None
        if _sqlstate(exc) == '55000':
            raise HTTPException(409, 'This deletion can no longer be cancelled') from None
        raise


DELETE_PAGE = """<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Delete your pitchGo account</title>
<style>body{font-family:system-ui,sans-serif;max-width:640px;margin:2rem auto;padding:0 1rem;line-height:1.55;color:#1b2b22}
h1{font-size:1.6rem}h2{font-size:1.15rem;margin-top:1.6rem}li{margin:.3rem 0}.note{background:#f3f6f4;padding:.8rem 1rem;border-radius:8px}</style>
</head><body>
<h1>Delete your pitchGo account</h1>
<p>You can ask us to delete your pitchGo account and the personal data linked to it.</p>
<h2>In the app (fastest)</h2>
<ol><li>Open pitchGo and sign in with your mobile number.</li>
<li>Go to <strong>Profile &rarr; Account settings &rarr; Request account deletion</strong>.</li>
<li>Type <strong>DELETE</strong> and confirm. You are signed out on every device.</li></ol>
<h2>Without the app</h2>
<p>Write to our grievance officer from any email address, giving the mobile number you signed up with. We will
verify that the number is yours (by a one-time code) before acting on the request. We do not ask for any other
information on this page.</p>
<h2>What happens next</h2>
<ul><li>Your account is deactivated straight away.</li>
<li>For 30 days you can change your mind: sign in again with the same number and choose
<strong>Cancel deletion</strong>.</li>
<li>After 30 days your name, email, phone number, profile, devices, notification settings and consents are deleted
or anonymised, and your sign-in is removed.</li>
<li>Booking, payment and tax records are kept under an anonymous reference for the period the law requires
(for example GST and income-tax records), and then deleted. Records under a legal hold are kept until it is
released.</li></ul>
<p class="note">You can also download a copy of your data in the app: <strong>Profile &rarr; Account settings &rarr;
Privacy information &rarr; Download my data</strong>.</p>
</body></html>"""


@page_router.get('/privacy/delete-account', response_class=HTMLResponse)
def delete_account_page():
    return HTMLResponse(DELETE_PAGE, headers={
        'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'",
        'Cache-Control': 'public, max-age=3600'})
