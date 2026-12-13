"""Razorpay TEST-MODE checkout for demo holds (sandbox only; no live keys accepted).

Flow: POST /holds/{id}/razorpay-order (app, authenticated) -> Razorpay order + one-time checkout URL
      GET  /payments/razorpay/checkout/{token}  -> page that opens Razorpay Checkout (checkout.js)
      POST /payments/razorpay/verify            -> HMAC check + server-side payment fetch -> hold CONFIRMED
The client never decides that a hold is paid. Secrets come from the environment and are never logged.
"""
from app import runtime_profile
import hashlib
import hmac
import html
import json
import logging
import os
import re
import secrets
import time
import uuid

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, ConfigDict, Field

from app import booking_api as booking
from app import booking_store
from app import user_api as u

router = APIRouter(prefix='/api/v1')
log = logging.getLogger('pitchgo.payments')
API = 'https://api.razorpay.com/v1'
MIN_AMOUNT_MINOR = 100  # Razorpay minimum: 100 paise
checkout_tokens: dict[str, dict] = {}
# hold id -> Razorpay order {'id','amount','currency','attempts'}. In memory in both store modes: after an
# API restart a new order is created and old checkout links stop working (the payment is still verified).
razorpay_orders: dict[str, dict] = {}


def config():
    if not runtime_profile.simulators_allowed() or os.getenv('PAYMENT_PROVIDER') != 'razorpay':
        raise HTTPException(404, 'Not found')
    key_id, secret = os.getenv('RAZORPAY_KEY_ID', ''), os.getenv('RAZORPAY_KEY_SECRET', '')
    if not key_id.startswith('rzp_test_') or not secret:
        # Live keys are refused outright: live payments need separate approval.
        raise HTTPException(503, 'Razorpay test mode is not configured')
    return key_id, secret


def provider(method: str, path: str, **kwargs) -> dict:
    key_id, secret = config()
    try:
        response = httpx.request(method, API + path, auth=(key_id, secret), timeout=15, **kwargs)
    except httpx.HTTPError:
        raise HTTPException(502, 'Payment provider unavailable') from None
    if response.status_code == 401:
        log.error('razorpay authentication failed path=%s', path)
        raise HTTPException(502, 'Payment provider authentication failed')
    if response.status_code >= 400:
        log.error('razorpay error status=%s path=%s', response.status_code, path)
        raise HTTPException(502, 'Payment provider rejected the request')
    return response.json()


class OrderRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    request_id: uuid.UUID


class Verification(BaseModel):
    model_config = ConfigDict(extra='forbid')
    token: str = Field(min_length=20, max_length=64)
    razorpay_order_id: str = Field(min_length=1, max_length=64)
    razorpay_payment_id: str = Field(min_length=1, max_length=64)
    razorpay_signature: str = Field(min_length=64, max_length=128)


class Failure(BaseModel):
    model_config = ConfigDict(extra='forbid')
    token: str = Field(min_length=20, max_length=64)
    code: str = Field(default='', max_length=80)
    reason: str = Field(default='', max_length=200)


EXPIRED_LINK = 'Checkout link expired. Start the payment again from the app.'


def _issue_token(hold: dict, owner) -> str:
    now = time.time()
    for key in [k for k, v in checkout_tokens.items() if v['expires_at'] <= now]:
        checkout_tokens.pop(key, None)
    token = secrets.token_urlsafe(24)
    checkout_tokens[token] = {'hold_id': hold['id'], 'owner': owner, 'expires_at': hold['expires_at']}
    return token


def _hold_for_caller(ctx, hold_id) -> tuple[dict, str]:
    """The caller's hold and its owner id (iam.users id with the database store)."""
    if booking_store.enabled():
        return booking_store.PG.get(ctx, hold_id), str(u.session_user_id(ctx))
    with u.lock:
        uid = booking.actor(ctx); booking.expire()
        return booking.public(booking.own(booking.holds, hold_id, uid)), uid


def _token(token: str) -> tuple[dict, str]:
    """Hold and owner behind a checkout token. The owner comes from server state, never the browser."""
    entry = checkout_tokens.get(token)
    if not entry or entry['expires_at'] <= time.time():
        raise HTTPException(404, EXPIRED_LINK)
    if booking_store.enabled():
        try:
            return booking_store.PG.get_for_owner(entry['owner'], entry['hold_id']), entry['owner']
        except HTTPException:
            raise HTTPException(404, EXPIRED_LINK) from None
    with u.lock:
        booking.expire()
        hold = booking.holds.get(entry['hold_id'])
        if not hold or hold['owner'] != entry['owner']:
            raise HTTPException(404, EXPIRED_LINK)
        return booking.public(hold), entry['owner']


@router.post('/demo/bookings/holds/{hold_id}/razorpay-order')
def create_order(hold_id: uuid.UUID, body: OrderRequest, ctx=Depends(u.current)):
    key_id, _ = config()
    hold, owner = _hold_for_caller(ctx, hold_id)
    if hold['status'] != 'HELD':
        raise HTTPException(409, 'Hold not active')
    if hold['total_minor'] < MIN_AMOUNT_MINOR:
        raise HTTPException(409, 'Amount below the payment minimum')
    with u.lock:
        existing = razorpay_orders.get(hold['id'])
    if existing is None:
        # One order per hold: the amount always comes from the server-side hold, never from the client.
        order = provider('POST', '/orders', json={
            'amount': hold['total_minor'], 'currency': hold['currency'], 'receipt': hold['id'][:40],
            'notes': {'hold_id': hold['id'], 'environment': 'pitchgo-sandbox'},
        })
        with u.lock:
            existing = razorpay_orders.setdefault(hold['id'], {
                'id': order['id'], 'amount': order['amount'], 'currency': order['currency'], 'attempts': [],
            })
    with u.lock:
        token = _issue_token(hold, owner)
    return {
        'provider': 'razorpay', 'mode': 'test', 'key_id': key_id, 'order_id': existing['id'],
        'amount_minor': existing['amount'], 'currency': existing['currency'],
        'checkout_path': f'/api/v1/payments/razorpay/checkout/{token}',
    }


@router.get('/payments/razorpay/checkout/{token}', response_class=HTMLResponse)
def checkout_page(token: str):
    key_id, _ = config()
    hold, _ = _token(token)
    with u.lock:
        order = razorpay_orders.get(hold['id'])
    if not order:
        raise HTTPException(404, EXPIRED_LINK)
    active = hold['status'] == 'HELD'
    nonce = secrets.token_urlsafe(16)
    options = {
        'key': key_id, 'order_id': order['id'], 'amount': order['amount'], 'currency': order['currency'],
        'name': 'pitchGo (test mode)', 'description': 'Cricket ground booking (sandbox, no real money)',
    }
    page = PAGE.replace('{{NONCE}}', nonce).replace('{{OPTIONS}}', json.dumps(options).replace('<', '\\u003c')) \
        .replace('{{TOKEN}}', json.dumps(token)).replace('{{AMOUNT}}', html.escape(f"₹{order['amount'] / 100:,.2f}")) \
        .replace('{{ACTIVE}}', 'true' if active else 'false')
    response = HTMLResponse(page)
    response.headers['Content-Security-Policy'] = (
        f"default-src 'none'; script-src 'nonce-{nonce}' https://checkout.razorpay.com https://*.razorpay.com; "
        "frame-src https://*.razorpay.com; connect-src 'self' https://*.razorpay.com; "
        "img-src https: data:; style-src 'unsafe-inline' https:; font-src https: data:; base-uri 'none'; form-action 'none'"
    )
    return response


def _signature_ok(order_id: str, payment_id: str, signature: str) -> bool:
    _, secret = config()
    expected = hmac.new(secret.encode(), f'{order_id}|{payment_id}'.encode(), hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature)


@router.post('/payments/razorpay/verify')
def verify(body: Verification):
    hold, owner = _token(body.token)
    with u.lock:
        order = razorpay_orders.get(hold['id'])
    if not order or body.razorpay_order_id != order['id']:
        raise HTTPException(400, 'Payment does not match this booking')
    if not _signature_ok(body.razorpay_order_id, body.razorpay_payment_id, body.razorpay_signature):
        log.warning('razorpay signature mismatch hold=%s', hold['id'])
        raise HTTPException(400, 'Payment signature invalid; booking not confirmed')
    payment = provider('GET', f'/payments/{body.razorpay_payment_id}')
    if payment.get('order_id') != order['id'] or payment.get('amount') != order['amount'] \
            or payment.get('currency') != order['currency']:
        raise HTTPException(400, 'Payment does not match this booking')
    if payment.get('status') == 'authorized':
        payment = provider('POST', f'/payments/{payment["id"]}/capture',
                           json={'amount': order['amount'], 'currency': order['currency']})
    if payment.get('status') != 'captured':
        raise HTTPException(409, 'Payment not captured')
    # Owner comes from the hold behind the server-side checkout token, never from the browser.
    try:
        confirmed = booking.confirm_paid(hold['id'], 'razorpay', payment['id'], payment['amount'],
                                         owner=owner, provider_order_id=order['id'])
    except booking.HoldNotPayable as error:
        # Late (hold expired/released) or a second payment for an already-paid hold: refund it.
        log.warning('razorpay payment not applied hold=%s payment=%s reason=%s', hold['id'], payment['id'], error.detail)
        provider('POST', f'/payments/{payment["id"]}/refund', json={'notes': {'reason': 'late or duplicate payment'}})
        raise HTTPException(409, 'The hold ended before payment completed. The payment is being refunded.') from None
    log.info('razorpay payment confirmed hold=%s payment=%s', hold['id'], payment['id'])
    return {'status': 'CONFIRMED', 'booking_reference': confirmed['booking_reference']}


@router.post('/payments/razorpay/failed')
def failed(body: Failure):
    hold, _ = _token(body.token)
    with u.lock:
        attempts = razorpay_orders.get(hold['id'], {}).get('attempts')
        if attempts is not None and len(attempts) < 20:
            attempts.append({'code': body.code, 'reason': body.reason, 'at': time.time()})
    return {'status': hold['status']}


REFUND_EVENTS = {'refund.processed': 'PROCESSED', 'refund.failed': 'FAILED'}
WEBHOOK_MAX_BYTES = 256 * 1024


def webhook_secret() -> str:
    config()  # same gate as checkout: TEST keys, local/test env, PAYMENT_PROVIDER=razorpay
    secret = os.getenv('RAZORPAY_WEBHOOK_SECRET', '')
    if not secret or not booking_store.enabled():
        raise HTTPException(503, 'Razorpay webhook is not configured')
    return secret


@router.post('/payments/razorpay/webhook')
async def webhook(request: Request):
    """Razorpay webhook (refund status). Signature = HMAC-SHA256(raw body, webhook secret).

    Each event is recorded once in finance.provider_webhook_inbox; repeats return 200 and do nothing.
    Only refund.processed / refund.failed change state, through finance.tx_refund_status.
    The payload is never logged.
    """
    secret = webhook_secret()
    body = await request.body()
    if len(body) > WEBHOOK_MAX_BYTES:
        raise HTTPException(413, 'Payload too large')
    signature = request.headers.get('x-razorpay-signature', '')
    expected = hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected, signature):
        log.warning('razorpay webhook rejected: bad signature')
        raise HTTPException(400, 'Invalid signature')
    event_id = request.headers.get('x-razorpay-event-id', '')
    try:
        event = json.loads(body)
        event_type = event['event']
    except (ValueError, KeyError, TypeError):
        raise HTTPException(400, 'Invalid payload') from None
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', event_id) or not isinstance(event_type, str)             or not re.fullmatch(r'[a-z_.]{1,64}', event_type):
        raise HTTPException(400, 'Invalid event')

    from sqlalchemy import text
    from app.db import engine
    with engine().begin() as conn:
        new = conn.execute(text('SELECT finance.tx_inbox_receive(:p, :e, :t, :h)'), {
            'p': 'razorpay', 'e': event_id, 't': event_type, 'h': hashlib.sha256(body).hexdigest()}).scalar()
        if not new:
            log.info('razorpay webhook duplicate event=%s', event_id)
            return {'status': 'duplicate'}
        refund = ((event.get('payload') or {}).get('refund') or {}).get('entity') or {}
        refund_id, amount = refund.get('id'), refund.get('amount')
        if event_type in REFUND_EVENTS and isinstance(refund_id, str) and re.fullmatch(r'rfnd_[A-Za-z0-9]{8,40}', refund_id)                 and isinstance(amount, int) and not isinstance(amount, bool):
            outcome = conn.execute(text('SELECT finance.tx_refund_status(:e, :r, :s, :a)'), {
                'e': event_id, 'r': refund_id, 's': REFUND_EVENTS[event_type], 'a': amount}).scalar()
        else:
            conn.execute(text('SELECT finance.tx_inbox_ignore(:p, :e)'), {'p': 'razorpay', 'e': event_id})
            outcome = 'IGNORED'
    log.info('razorpay webhook event=%s type=%s outcome=%s', event_id, event_type, outcome)
    return {'status': outcome}


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>pitchGo test payment</title>
<style>
body{margin:0;font-family:system-ui,sans-serif;background:#F1F5F1;color:#14372B}
main{max-width:420px;margin:0 auto;padding:24px 16px;display:grid;gap:14px}
.card{background:#fff;border:1px solid #C5D6CB;border-radius:16px;padding:18px;display:grid;gap:8px}
h1{margin:0;font-size:24px}.badge{justify-self:start;background:#D4F39A;border-radius:8px;padding:4px 8px;font-size:12px;font-weight:700}
button{min-height:48px;border:0;border-radius:12px;background:#0F5A3F;color:#fff;font-size:16px;font-weight:700}
button:disabled{opacity:.5}#status{min-height:22px;font-weight:600}.muted{color:#4A6357;font-size:14px}
</style></head><body><main>
<span class="badge">TEST MODE · no real money</span>
<div class="card"><h1>Pay {{AMOUNT}}</h1><span class="muted">pitchGo cricket ground booking</span></div>
<button id="pay" type="button">Pay with Razorpay</button>
<div id="status" role="status"></div>
<p class="muted">Test UPI: success@razorpay · Test card: 4100 2800 0000 1007, any future expiry, CVV 123</p>
</main>
<script src="https://checkout.razorpay.com/v1/checkout.js" nonce="{{NONCE}}"></script>
<script nonce="{{NONCE}}">
const options={{OPTIONS}}, token={{TOKEN}}, active={{ACTIVE}};
const button=document.getElementById('pay'), status=document.getElementById('status');
const say=t=>{status.textContent=t};
async function post(path,body){const r=await fetch(path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
 let d={};try{d=await r.json()}catch(e){} if(!r.ok)throw new Error(d.detail||'Request failed');return d}
if(!active){button.disabled=true;say('This booking hold is no longer active. Return to the app.')}
button.onclick=()=>{
 button.disabled=true;say('Opening Razorpay…');
 const rzp=new Razorpay({...options,
  handler:async r=>{say('Verifying payment…');
   try{const d=await post('/api/v1/payments/razorpay/verify',{token,...r});say('Payment confirmed. Booking '+d.booking_reference+'. Return to the pitchGo app.')}
   catch(e){say(e.message);button.disabled=false}},
  modal:{ondismiss:()=>{say('Payment cancelled. You can try again while the hold is active.');button.disabled=false}}});
 rzp.on('payment.failed',r=>{const e=r.error||{};say('Payment failed: '+(e.description||'unknown error'));button.disabled=false;
  post('/api/v1/payments/razorpay/failed',{token,code:String(e.code||''),reason:String(e.reason||'')}).catch(()=>{})});
 rzp.open();};
</script></body></html>"""
