"""Sends WhatsApp booking confirmations (docs/whatsapp-confirmation-plan.md).

Each run:
  1. communication.tx_whatsapp_prepare() turns new BOOKING_CONFIRMED outbox events into deliveries
     (or SKIPPED ones: no consent, no valid phone, booking no longer confirmed, match started).
  2. For each due delivery, in three steps so a crash can never cause a blind resend:
       a. tx_whatsapp_claim() marks it SENDING and returns the message details. Committed.
       b. The provider call (Meta, or the simulator), outside any transaction.
       c. tx_whatsapp_result() records ACCEPTED / RETRY / UNKNOWN / FAILED. Committed.
     If the worker dies between a and c, the row stays SENDING and the next claim marks it UNKNOWN.
  3. In simulation mode, fake "sent" and "delivered" callbacks go through tx_whatsapp_status(), the same
     path real Meta webhooks will use.

A booking is never affected: confirmation committed long before this runs.
An expired Meta token stops the run and logs an alert; the claimed delivery goes back to PENDING (RETRY).

Run: in the API process (WHATSAPP_ENABLED=true, PITCHGO_BOOKING_STORE=postgres, WHATSAPP_WORKER not '0'),
or once from a shell: python -m app.whatsapp_worker
"""
import json
import logging
import os
import threading
from datetime import timedelta

from sqlalchemy import text

from app import whatsapp as wa

log = logging.getLogger('pitchgo.whatsapp')
BATCH = 20


def enabled() -> bool:
    if os.getenv('WHATSAPP_WORKER', '1') == '0' or os.getenv('PITCHGO_BOOKING_STORE') != 'postgres':
        return False
    try:
        return wa.config().enabled
    except wa.ConfigError as error:
        log.error('WhatsApp worker not started: %s', error)
        return False


def _result(engine, cfg: wa.Config, delivery_id: str, result: wa.SendResult) -> str:
    with engine.begin() as conn:
        return conn.execute(text(
            'SELECT communication.tx_whatsapp_result(:d, :o, :r, :e, :c, :m, :a)'), {
            'd': delivery_id, 'o': result.outcome, 'r': result.provider_ref, 'e': result.error,
            'c': cfg.cost_micros if result.outcome == 'ACCEPTED' else None,
            'm': cfg.max_attempts, 'a': timedelta(seconds=cfg.retry_after_seconds),
        }).scalar_one()


def apply_status(conn, event_key: str, provider_ref: str, status: str, delivery_id: str | None,
                 error: str | None = None, payload: dict | None = None) -> str:
    """Record one provider status callback. Shared by the simulator and the Meta webhook."""
    return conn.execute(text(
        'SELECT communication.tx_whatsapp_status(:k, :r, :s, :d, :e, CAST(:p AS jsonb))'), {
        'k': event_key, 'r': provider_ref, 's': status, 'd': delivery_id, 'e': error,
        'p': json.dumps(payload or {}),
    }).scalar_one()


def _simulate_callbacks(engine, delivery_id: str, provider_ref: str):
    with engine.begin() as conn:
        for status in ('sent', 'delivered'):
            apply_status(conn, f'{provider_ref}:{status}', provider_ref, status, delivery_id,
                         payload={'simulated': True, 'status': status})


def send_one(engine, cfg: wa.Config) -> str | None:
    """Claim, send and record one delivery. Returns its new status, or None when nothing is due."""
    with engine.begin() as conn:
        claim = conn.execute(text('SELECT communication.tx_whatsapp_claim()')).scalar_one()
    if claim is None:
        return None
    delivery_id = str(claim['delivery_id'])
    try:
        body = wa.message(cfg, claim)
    except (KeyError, ValueError) as error:  # bad data: do not retry, a person must look
        status = _result(engine, cfg, delivery_id, wa.SendResult('FAILED', error=f'BAD_DATA: {error}'[:300]))
        log.error('whatsapp delivery=%s failed: bad data %s', delivery_id, error)
        return status
    try:
        result = wa.send(cfg, body)
    except wa.TokenError as error:
        _result(engine, cfg, delivery_id, wa.SendResult('RETRY', error=f'TOKEN: {error}'[:300]))
        raise
    status = _result(engine, cfg, delivery_id, result)
    # Never log the phone number or message text.
    log.info('whatsapp delivery=%s attempt=%s outcome=%s status=%s', delivery_id, claim['attempt'], result.outcome, status)
    if cfg.mode == 'simulation' and result.outcome == 'ACCEPTED':
        log.debug('simulated WhatsApp message:\n%s', wa.preview(claim))
        _simulate_callbacks(engine, delivery_id, result.provider_ref)
    return status


def run_once(engine=None, cfg: wa.Config | None = None, batch: int = BATCH) -> dict:
    if engine is None:
        from app.db import engine as make_engine
        engine = make_engine()
    cfg = cfg or wa.config()
    counts: dict[str, int] = {}
    with engine.begin() as conn:
        counts['prepared'] = conn.execute(text('SELECT communication.tx_whatsapp_prepare(:n)'), {'n': 50}).scalar_one()
    for _ in range(batch):
        try:
            status = send_one(engine, cfg)
        except wa.TokenError as error:
            log.critical('WhatsApp access token rejected; sending stopped until it is replaced: %s', error)
            counts['token_error'] = 1
            break
        if status is None:
            break
        counts[status] = counts.get(status, 0) + 1
    return counts


_stop = threading.Event()


def start_background(interval: float | None = None) -> threading.Thread | None:
    if not enabled():
        return None
    interval = interval or float(os.getenv('WHATSAPP_INTERVAL', '15'))

    def loop():
        while not _stop.wait(interval):
            try:
                run_once()
            except Exception:  # keep the worker alive; deliveries stay where they are
                log.exception('whatsapp worker run failed')
    thread = threading.Thread(target=loop, name='pitchgo-whatsapp-worker', daemon=True)
    thread.start()
    log.info('whatsapp worker started mode=%s interval=%ss', wa.config().mode, interval)
    return thread


def stop_background():
    _stop.set()


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO)
    if not enabled():
        raise SystemExit('WhatsApp worker disabled: needs WHATSAPP_ENABLED=true and PITCHGO_BOOKING_STORE=postgres')
    print(run_once())
