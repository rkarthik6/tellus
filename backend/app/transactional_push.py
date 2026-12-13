"""Android V1 device protection and Firebase Admin delivery."""
import base64
import binascii
import hashlib
import hmac
import math
import os
import secrets
from dataclasses import dataclass
from uuid import UUID, uuid4

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from app.firebase_identity import admin_app

# Unchanged from the 0043 helpers, so stored ciphertexts and digests stay valid.
_AAD = b'pitchgo:communication.push_tokens:v1'

BOOKING_EVENTS = {'BOOKING_CONFIRMED', 'BOOKING_CANCELLED', 'BOOKING_RESCHEDULED'}
PAYMENT_EVENTS = {'BOOKING_REFUND_RESERVED', 'REFUND_COMPLETED', 'PAYMENT_FAILED'}


class ConfigError(ValueError):
    pass


class CredentialsError(RuntimeError):
    pass


@dataclass(frozen=True)
class Config:
    enabled: bool
    mode: str
    max_attempts: int
    interval: float


@dataclass(frozen=True)
class Result:
    outcome: str
    provider_ref: str | None = None
    error: str | None = None


def config():
    enabled = os.getenv('PUSH_ENABLED', 'false').lower()
    mode = os.getenv('PUSH_MODE', 'simulation')
    try:
        attempts = int(os.getenv('PUSH_MAX_RETRIES', '3'))
        interval = float(os.getenv('PUSH_INTERVAL', '15'))
    except ValueError:
        raise ConfigError('Invalid push scheduling configuration') from None
    if enabled not in {'true', 'false'} or mode not in {'simulation', 'fcm'}:
        raise ConfigError('Invalid push mode or enabled flag')
    if not 1 <= attempts <= 10 or not math.isfinite(interval) or interval <= 0:
        raise ConfigError('Invalid push scheduling configuration')
    if enabled == 'true':
        require_key()
    return Config(enabled == 'true', mode, attempts, interval)


def require_key():
    try:
        value = base64.b64decode(os.getenv('PITCHGO_PUSH_ENCRYPTION_KEY', ''), validate=True)
    except binascii.Error:
        value = b''
    if len(value) != 32:
        raise ConfigError('PITCHGO_PUSH_ENCRYPTION_KEY must encode 32 bytes')


def _key():
    raw = os.getenv('PITCHGO_PUSH_ENCRYPTION_KEY', '').strip()
    if raw:
        try:
            key = base64.b64decode(raw, validate=True)
        except binascii.Error:
            key = b''
        if len(key) != 32:
            raise ConfigError('PITCHGO_PUSH_ENCRYPTION_KEY must encode 32 bytes')
        return key
    try:
        master = base64.b64decode(os.getenv('PITCHGO_MFA_ENCRYPTION_KEY', '').strip(), validate=True)
    except binascii.Error:
        master = b''
    if len(master) != 32:
        raise ConfigError('PITCHGO_PUSH_ENCRYPTION_KEY must encode 32 bytes')
    return hmac.new(master, b'pitchgo push token key v1', hashlib.sha256).digest()


def protect(token):
    require_key()
    key = _key()
    nonce = secrets.token_bytes(12)
    digest = hmac.new(key, b'digest:' + token.encode(), hashlib.sha256).hexdigest()
    return nonce + AESGCM(key).encrypt(nonce, token.encode(), _AAD), digest


def decrypt(ciphertext):
    blob = base64.b64decode(ciphertext)
    return AESGCM(_key()).decrypt(blob[:12], blob[12:], _AAD).decode()


def message(claim, token):
    from firebase_admin import messaging

    event = claim['type']
    if event not in BOOKING_EVENTS | PAYMENT_EVENTS:
        raise ValueError('Invalid push event')
    data = {'type': event, 'booking_id': str(UUID(claim['booking_id']))}
    # Channels 'bookings' and 'payments' are created natively in MainApplication.kt.
    return messaging.Message(
        token=token, data=data,
        notification=messaging.Notification(title=claim['title'], body=claim['body']),
        android=messaging.AndroidConfig(
            priority='high',
            notification=messaging.AndroidNotification(
                channel_id='bookings' if event in BOOKING_EVENTS else 'payments',
            ),
        ),
    )


def disable_sdk_retries(app):
    from firebase_admin import messaging
    from urllib3.util.retry import Retry

    # The synchronous Admin SDK retries socket reads by default. Install the
    # single-attempt policy so only a database delivery can schedule a resend.
    service = messaging._get_messaging_service(app)
    service._client.session.get_adapter('https://fcm.googleapis.com').max_retries = Retry(total=0)


def send(cfg, claim, token):
    if cfg.mode == 'simulation':
        if token.startswith('sim-bad'):
            return Result('FAILED', error='UNREGISTERED')
        return Result('ACCEPTED', f'sim:{uuid4()}')

    from firebase_admin import exceptions, messaging
    from google.auth import exceptions as auth_errors
    import requests

    payload = message(claim, token)
    try:
        app = admin_app()
        disable_sdk_retries(app)
    except (ValueError, auth_errors.GoogleAuthError):
        raise CredentialsError from None
    try:
        return Result('ACCEPTED', messaging.send(payload, app=app))
    except messaging.UnregisteredError:
        return Result('FAILED', error='UNREGISTERED')
    except messaging.SenderIdMismatchError:
        return Result('FAILED', error='SENDER_ID_MISMATCH')
    except exceptions.InvalidArgumentError:
        # FCM also returns this for a malformed message. Fail the delivery but keep the
        # device active, so a payload bug cannot deactivate every device.
        return Result('FAILED', error='INVALID_MESSAGE')
    except auth_errors.TransportError:
        return Result('RETRY', error='CREDENTIALS_UNAVAILABLE')
    except (exceptions.PermissionDeniedError, exceptions.UnauthenticatedError, auth_errors.GoogleAuthError):
        raise CredentialsError from None
    except (messaging.QuotaExceededError, requests.ConnectTimeout):
        return Result('RETRY', error='FCM_UNAVAILABLE')
    except exceptions.FirebaseError as exc:
        from urllib3.exceptions import MaxRetryError, NewConnectionError

        cause = exc.cause
        # Requests wraps failed connection establishment in MaxRetryError even
        # with retries disabled. A generic disconnect may follow a completed POST.
        if isinstance(cause, requests.ConnectTimeout) or (
            isinstance(cause, requests.ConnectionError) and cause.args
            and isinstance(cause.args[0], MaxRetryError)
            and isinstance(cause.args[0].reason, NewConnectionError)
        ) or (isinstance(exc, exceptions.UnavailableError) and not isinstance(cause, requests.ConnectionError)):
            return Result('RETRY', error='FCM_UNAVAILABLE')
        return Result('UNKNOWN', error='FCM_RESPONSE_UNKNOWN')
    except (requests.Timeout, requests.ConnectionError):
        return Result('UNKNOWN', error='FCM_RESPONSE_UNKNOWN')

