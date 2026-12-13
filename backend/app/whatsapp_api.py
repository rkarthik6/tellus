"""Customer WhatsApp opt-in for booking confirmations (checkout switch, CR-012).

GET /api/v1/users/me/whatsapp  -> {enabled, eligible, phone_masked}
PUT /api/v1/users/me/whatsapp  {enabled: bool} -> same shape

eligible: a verified Indian mobile number (+91, from Firebase phone sign-in) is on file. Opting in
without one is refused (409). The full number is never returned. Booking never depends on this.

PostgreSQL identity store: communication.tx_whatsapp_consent / tx_whatsapp_consent_status, in a
transaction bound to the caller's session (database/whatsapp_notifications.sql). Memory store: kept on
the in-memory user for unit tests and offline development.
"""
import re

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app.identity_store import lock, store, users
from app.user_api import current

router = APIRouter(prefix='/api/v1/users/me')
INDIAN_MOBILE = re.compile(r'^\+91[6-9][0-9]{9}$')
NO_PHONE = 'WhatsApp confirmations need a verified Indian mobile number'


class Choice(BaseModel):
    model_config = ConfigDict(extra='forbid')
    enabled: bool


def _memory_view(user: dict) -> dict:
    phone = user.get('phone') or ''
    eligible = bool(INDIAN_MOBILE.fullmatch(phone))
    return {'enabled': bool(user.get('whatsapp_consent')) and eligible, 'eligible': eligible,
            'phone_masked': '+91 ••••• ' + phone[-5:] if eligible else None}


def _memory_user(ctx) -> dict:
    key, s = ctx
    store().user_id(key, s)  # 401 unless the session and account are live
    return users[s['uid']]


@router.get('/whatsapp')
def whatsapp_status(ctx=Depends(current)):
    st = store()
    if st.name == 'memory':
        with lock:
            return _memory_view(_memory_user(ctx))
    with st.bound(ctx[0]) as (conn, _):
        return conn.execute(text('SELECT communication.tx_whatsapp_consent_status()')).scalar_one()


@router.put('/whatsapp')
def set_whatsapp(body: Choice, ctx=Depends(current)):
    st = store()
    if st.name == 'memory':
        with lock:
            user = _memory_user(ctx)
            view = _memory_view(user)
            if body.enabled and not view['eligible']:
                raise HTTPException(409, NO_PHONE)
            user['whatsapp_consent'] = body.enabled
            return _memory_view(user)
    try:
        with st.bound(ctx[0]) as (conn, _):
            conn.execute(text('SELECT communication.tx_whatsapp_consent(:g)'), {'g': body.enabled})
            return conn.execute(text('SELECT communication.tx_whatsapp_consent_status()')).scalar_one()
    except DBAPIError as exc:
        if getattr(exc.orig, 'sqlstate', None) == '55000':
            raise HTTPException(409, NO_PHONE) from None
        raise
