"""Prepare and send Android V1 deliveries outside booking transactions."""
import logging
import os
import threading
from datetime import timedelta

from cryptography.exceptions import InvalidTag
from sqlalchemy import text

from app import transactional_push as push

log = logging.getLogger('pitchgo.push')


def run_once(engine, cfg, batch=20):
    # History is always recorded. With push off, deliveries are stored as SKIPPED
    # (PUSH_DISABLED), so turning push on later never sends a backlog.
    with engine.begin() as conn:
        conn.execute(text('SELECT communication.tx_push_prepare(50, :send)'), dict(send=cfg.enabled))
    if not cfg.enabled:
        return
    for _ in range(batch):
        with engine.begin() as conn:
            claim = conn.execute(text('SELECT communication.tx_push_claim()')).scalar_one()
        if claim is None:
            return
        credentials_failed = False
        try:
            token = push.decrypt(claim['ciphertext'])
            result = push.send(cfg, claim, token)
        except push.CredentialsError:
            result = push.Result('RETRY', error='CREDENTIALS')
            credentials_failed = True
        except (InvalidTag, KeyError, ValueError):
            result = push.Result('FAILED', error='BAD_DATA')
        with engine.begin() as conn:
            conn.execute(text('SELECT communication.tx_push_device_result(:id,:attempt,:digest,:outcome,:ref,:error,:max,:delay)'),
                         dict(id=claim['delivery_id'], attempt=claim['attempt'], digest=claim['digest'],
                              outcome=result.outcome, ref=result.provider_ref, error=result.error,
                              max=cfg.max_attempts, delay=timedelta(minutes=1)))
        if credentials_failed:
            raise push.CredentialsError


def start_background():
    if os.getenv('PUSH_WORKER', '1') == '0' or os.getenv('PITCHGO_BOOKING_STORE') != 'postgres':
        return None
    try:
        cfg = push.config()
    except push.ConfigError as exc:
        log.error('Push worker configuration error: %s', exc)
        return None
    from app.db import engine

    stop = threading.Event()

    def loop():
        while not stop.wait(cfg.interval):
            try:
                run_once(engine(), cfg)
            except push.CredentialsError:
                log.critical('Push worker stopped after Firebase rejected its credentials')
                return
            except Exception:
                log.error('Push worker iteration failed')

    thread = threading.Thread(target=loop, name='pitchgo-push', daemon=True)
    thread.start()
    return stop

