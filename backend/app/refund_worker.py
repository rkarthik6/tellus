"""Sends reserved booking refunds to the payment provider (Razorpay TEST mode only).

Cancellations and cheaper reschedules reserve a refund in the database and write an outbox event
in the same transaction (see database/booking_r11.sql). This worker turns each event into exactly
one provider refund:

  1. finance.tx_refund_next() returns one undelivered Razorpay refund, row-locked for this
     transaction (other workers skip it). Simulated and provider-less refunds are settled there.
  2. If Razorpay already has a refund with our receipt (the event id) it is reused: this covers a
     crash after Razorpay accepted the refund but before our commit. Otherwise the refund is created.
  3. finance.tx_refund_done() records Razorpay's refund id and status in finance.refund_events.

A network error, 5xx, 429 or 401 rolls the transaction back and leaves the event for the next run.
A permanent 4xx rejection (or a mismatching refund) is recorded as MANUAL_REVIEW and not retried.
Amounts and payment ids always come from the database. Live keys are refused by rp.config().

Run: in the API process (PAYMENT_PROVIDER=razorpay, PITCHGO_BOOKING_STORE=postgres,
PITCHGO_REFUND_WORKER not '0'), or once from a shell: python -m app.refund_worker
"""
import logging
import os
import threading

import httpx
from fastapi import HTTPException
from sqlalchemy import text

from app import payments_razorpay as rp

log = logging.getLogger('pitchgo.refunds')
BATCH = 20


class Transient(Exception):
    """Retry later: the provider or network failed; nothing was recorded."""


class Rejected(Exception):
    """The provider refused the refund permanently; needs a person."""


def call(method: str, path: str, **kwargs) -> dict:
    key_id, secret = rp.config()
    try:
        response = httpx.request(method, rp.API + path, auth=(key_id, secret), timeout=15, **kwargs)
    except httpx.HTTPError:
        raise Transient('provider unreachable') from None
    if response.status_code in (401, 429) or response.status_code >= 500:
        raise Transient(f'provider status {response.status_code}')
    if response.status_code >= 400:
        try:
            detail = response.json().get('error', {}).get('description') or 'rejected'
        except ValueError:
            detail = 'rejected'
        raise Rejected(f'provider {response.status_code}: {detail}'[:200])
    return response.json()


def enabled() -> bool:
    if os.getenv('PITCHGO_REFUND_WORKER', '1') == '0' or os.getenv('PITCHGO_BOOKING_STORE') != 'postgres':
        return False
    try:
        rp.config()
    except HTTPException:
        return False
    return True


def deliver_one(conn) -> str | None:
    """Deliver at most one refund inside the caller's transaction. Returns None when none is due."""
    row = conn.execute(text('SELECT * FROM finance.tx_refund_next()')).mappings().first()
    if row is None:
        return None
    event, payment, amount = str(row['event_id']), row['provider_payment_id'], row['amount_minor']
    try:
        existing = call('GET', f'/payments/{payment}/refunds').get('items', [])
        refund = next((r for r in existing if r.get('receipt') == event), None)
        if refund is None:
            refund = call('POST', f'/payments/{payment}/refund', json={
                'amount': amount, 'speed': 'normal', 'receipt': event,
                'notes': {'refund_id': str(row['refund_id']), 'source': 'pitchgo-refund-worker'},
            })
        if refund.get('amount') != amount or refund.get('status') == 'failed':
            raise Rejected(f"refund {refund.get('id')} amount {refund.get('amount')} status {refund.get('status')}")
    except Rejected as error:
        log.warning('refund needs manual review event=%s payment=%s: %s', event, payment, error)
        conn.execute(text('SELECT finance.tx_refund_abandon(:e, :r)'), {'e': event, 'r': str(error)})
        return 'manual_review'
    status = 'PROCESSED' if refund.get('status') == 'processed' else 'PENDING'
    conn.execute(text('SELECT finance.tx_refund_done(:e, :r, :s)'), {'e': event, 'r': refund['id'], 's': status})
    log.info('refund sent event=%s payment=%s refund=%s amount=%s', event, payment, refund['id'], amount)
    return 'sent'


def run_once(engine=None, batch: int = BATCH) -> dict:
    """Deliver due refunds, one transaction each. Stops early on a transient provider failure."""
    if engine is None:
        from app.db import engine as make_engine
        engine = make_engine()
    counts = {'sent': 0, 'manual_review': 0, 'retry': 0}
    for _ in range(batch):
        try:
            with engine.begin() as conn:
                outcome = deliver_one(conn)
        except Transient as error:
            log.warning('refund delivery deferred: %s', error)
            counts['retry'] += 1
            break
        if outcome is None:
            break
        counts[outcome] += 1
    return counts


_stop = threading.Event()


def start_background(interval: float | None = None) -> threading.Thread | None:
    if not enabled():
        return None
    interval = interval or float(os.getenv('PITCHGO_REFUND_INTERVAL', '30'))

    def loop():
        while not _stop.wait(interval):
            try:
                run_once()
            except Exception:  # keep the worker alive; the event stays pending
                log.exception('refund worker run failed')
    thread = threading.Thread(target=loop, name='pitchgo-refund-worker', daemon=True)
    thread.start()
    log.info('refund worker started interval=%ss', interval)
    return thread


def stop_background():
    _stop.set()


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO)
    if not enabled():
        raise SystemExit('Refund worker disabled: needs PAYMENT_PROVIDER=razorpay with a rzp_test_ key, '
                         'PITCHGO_BOOKING_STORE=postgres and APP_ENV local/test')
    print(run_once())
