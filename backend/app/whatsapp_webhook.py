"""Meta WhatsApp Cloud API webhook: delivery status callbacks (docs/whatsapp-confirmation-plan.md, phase 3).

GET  /api/v1/webhooks/whatsapp   Meta's subscription check: echoes hub.challenge when hub.verify_token
                                 matches META_WEBHOOK_VERIFY_TOKEN.
POST /api/v1/webhooks/whatsapp   Status callbacks. X-Hub-Signature-256 must be HMAC-SHA256(raw body,
                                 META_APP_SECRET); anything else is rejected before parsing.

Each status (sent, delivered, read, failed) goes through communication.tx_whatsapp_status() in its own
transaction: deduplicated by "<message id>:<status>", forward-only, and matched by message id or by the
delivery id we sent as biz_opaque_callback_data (which resolves an UNKNOWN send).
Only statuses for our phone number id are applied. Inbound customer messages are ignored and never stored.
The stored payload keeps the status, time, error codes and pricing category: never the recipient's number.

Responses: 200 once every status is recorded (duplicates included), so Meta stops retrying. A database
failure returns 500 and Meta retries; statuses already recorded are then reported as duplicates.
"""
import hashlib
import hmac
import json
import logging
import os
import re
import uuid

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import PlainTextResponse
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

log = logging.getLogger('pitchgo.whatsapp')
router = APIRouter(prefix='/api/v1/webhooks')
MAX_BYTES = 512 * 1024
STATUSES = {'sent', 'delivered', 'read', 'failed'}
WAMID = re.compile(r'[A-Za-z0-9._=+/:-]{1,200}')


def _settings() -> tuple[str, str, str]:
    secret = (os.getenv('META_APP_SECRET') or '').strip()
    verify = (os.getenv('META_WEBHOOK_VERIFY_TOKEN') or '').strip()
    if not secret or not verify or os.getenv('PITCHGO_BOOKING_STORE') != 'postgres':
        raise HTTPException(503, 'WhatsApp webhook is not configured')
    return secret, verify, (os.getenv('META_WHATSAPP_PHONE_NUMBER_ID') or '').strip()


@router.get('/whatsapp', response_class=PlainTextResponse)
def verify_subscription(mode: str = Query('', alias='hub.mode', max_length=32),
                        token: str = Query('', alias='hub.verify_token', max_length=256),
                        challenge: str = Query('', alias='hub.challenge', max_length=200)):
    _, expected, _ = _settings()
    if mode != 'subscribe' or not hmac.compare_digest(token.encode(), expected.encode()):
        raise HTTPException(403, 'Verification failed')
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,200}', challenge):  # never reflect arbitrary text
        raise HTTPException(400, 'Invalid challenge')
    return challenge


def signature_ok(secret: str, body: bytes, header: str) -> bool:
    if not header.startswith('sha256='):
        return False
    expected = hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, header[len('sha256='):].strip().lower())


def statuses(event: dict, phone_number_id: str):
    """Yield (status object) for our number from a Meta webhook body. Tolerates unknown shapes."""
    if not isinstance(event, dict) or event.get('object') != 'whatsapp_business_account':
        return
    for entry in event.get('entry') or []:
        for change in (entry or {}).get('changes') or []:
            if not isinstance(change, dict) or change.get('field') != 'messages':
                continue
            value = change.get('value') or {}
            ours = ((value.get('metadata') or {}).get('phone_number_id') or '')
            if phone_number_id and str(ours) != phone_number_id:
                continue
            for status in value.get('statuses') or []:
                if isinstance(status, dict):
                    yield status


def parse(status: dict) -> dict | None:
    """The fields tx_whatsapp_status needs, or None for a status we do not track."""
    wamid, state = status.get('id'), status.get('status')
    if not isinstance(wamid, str) or not WAMID.fullmatch(wamid) or state not in STATUSES:
        return None
    delivery = None
    callback = status.get('biz_opaque_callback_data')
    if isinstance(callback, str):
        try:
            delivery = str(uuid.UUID(callback))
        except ValueError:
            delivery = None
    errors = [e for e in status.get('errors') or [] if isinstance(e, dict)]
    error = None
    if errors:
        first = errors[0]
        detail = (first.get('error_data') or {}).get('details') or first.get('title') or first.get('message') or ''
        error = f"{first.get('code', '')}: {detail}"[:300]
    pricing = status.get('pricing') if isinstance(status.get('pricing'), dict) else {}
    return {
        'event_key': f'{wamid}:{state}',
        'provider_ref': wamid, 'status': state, 'delivery': delivery, 'error': error,
        # Never the recipient_id (the customer's number) or message content.
        'payload': {'status': state, 'timestamp': str(status.get('timestamp', ''))[:20],
                    'error_codes': [e.get('code') for e in errors if isinstance(e.get('code'), int)][:5],
                    'pricing_category': str(pricing.get('category', ''))[:40] or None,
                    'billable': pricing.get('billable') if isinstance(pricing.get('billable'), bool) else None},
    }


@router.post('/whatsapp')
async def receive(request: Request):
    secret, _, phone_number_id = _settings()
    body = await request.body()
    if len(body) > MAX_BYTES:
        raise HTTPException(413, 'Payload too large')
    if not signature_ok(secret, body, request.headers.get('x-hub-signature-256', '')):
        log.warning('whatsapp webhook rejected: bad signature')
        raise HTTPException(401, 'Invalid signature')
    try:
        event = json.loads(body)
    except ValueError:
        raise HTTPException(400, 'Invalid payload') from None

    from app.db import engine
    from app.whatsapp_worker import apply_status
    counts: dict[str, int] = {}
    for raw in statuses(event, phone_number_id):
        item = parse(raw)
        if item is None:
            counts['UNTRACKED'] = counts.get('UNTRACKED', 0) + 1
            continue
        try:
            with engine().begin() as conn:
                outcome = apply_status(conn, item['event_key'], item['provider_ref'], item['status'],
                                       item['delivery'], item['error'], item['payload'])
        except DBAPIError as exc:
            if getattr(exc.orig, 'sqlstate', None) == '22023':  # malformed for us: skip, do not block the batch
                log.warning('whatsapp webhook status skipped: invalid input')
                counts['INVALID'] = counts.get('INVALID', 0) + 1
                continue
            raise  # 500: Meta retries; recorded statuses come back as DUPLICATE
        counts[outcome] = counts.get(outcome, 0) + 1
    log.info('whatsapp webhook processed %s', counts)
    return {'status': 'ok', 'counts': counts}
