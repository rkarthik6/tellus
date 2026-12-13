"""TOTP (RFC 6238) and secret encryption for admin MFA.

The TOTP secret is encrypted with AES-256-GCM under PITCHGO_MFA_ENCRYPTION_KEY
(base64, 32 bytes) before it reaches the database. The same key derives the HMAC
used to digest emails and IP addresses in login records.
"""
import base64
import hashlib
import hmac
import os
import secrets
import struct
import time

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

STEP_SECONDS = 30
DIGITS = 6
_AAD = b'pitchgo:iam.mfa_factors:v1'


class MfaKeyMissing(RuntimeError):
    pass


def _key() -> bytes:
    raw = os.getenv('PITCHGO_MFA_ENCRYPTION_KEY', '')
    try:
        key = base64.b64decode(raw, validate=True)
    except Exception:
        key = b''
    if len(key) != 32:
        raise MfaKeyMissing('PITCHGO_MFA_ENCRYPTION_KEY must be 32 bytes, base64-encoded')
    return key


def encrypt_secret(secret_b32: str) -> bytes:
    nonce = secrets.token_bytes(12)
    return nonce + AESGCM(_key()).encrypt(nonce, secret_b32.encode('ascii'), _AAD)


def decrypt_secret(blob: bytes) -> str:
    blob = bytes(blob)
    return AESGCM(_key()).decrypt(blob[:12], blob[12:], _AAD).decode('ascii')


def new_totp_secret() -> str:
    return base64.b32encode(secrets.token_bytes(20)).decode('ascii').rstrip('=')


def _hotp(secret_b32: str, counter: int) -> str:
    key = base64.b32decode(secret_b32 + '=' * (-len(secret_b32) % 8), casefold=True)
    digest = hmac.new(key, struct.pack('>Q', counter), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code = (struct.unpack('>I', digest[offset:offset + 4])[0] & 0x7FFFFFFF) % (10 ** DIGITS)
    return f'{code:0{DIGITS}d}'


def current_step(now: float | None = None) -> int:
    return int((time.time() if now is None else now) // STEP_SECONDS)


def totp_code(secret_b32: str, step: int | None = None) -> str:
    return _hotp(secret_b32, current_step() if step is None else step)


def verify_totp(secret_b32: str, code: str, last_used_step: int, now: float | None = None) -> int | None:
    """Return the matched time step, or None. Allows one step of clock drift; rejects reuse."""
    if not (isinstance(code, str) and len(code) == DIGITS and code.isdigit()):
        return None
    step = current_step(now)
    for candidate in (step - 1, step, step + 1):
        if candidate > last_used_step and hmac.compare_digest(_hotp(secret_b32, candidate), code):
            return candidate
    return None


def otpauth_uri(secret_b32: str, email: str) -> str:
    from urllib.parse import quote
    return f'otpauth://totp/pitchGo%20Admin:{quote(email)}?secret={secret_b32}&issuer=pitchGo%20Admin&digits={DIGITS}&period={STEP_SECONDS}'


def keyed_digest(value: str) -> str:
    """HMAC so stored email/IP digests can't be reversed with a lookup table."""
    return hmac.new(_key(), value.encode('utf-8'), hashlib.sha256).hexdigest()


def token_digest(token: str) -> str:
    return hashlib.sha256(token.encode('ascii')).hexdigest()
