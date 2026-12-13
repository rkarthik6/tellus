"""Firebase Admin adapter. No database privileges are granted by this module."""
import re
from dataclasses import dataclass
from typing import Callable, Mapping

E164 = re.compile(r'^\+[1-9][0-9]{7,14}$')  # same rule as iam.users user_phone_format


@dataclass(frozen=True)
class FirebaseIdentity:
    uid: str
    project: str
    # Verified by Firebase phone OTP; None when the token carries no usable phone number.
    phone: str | None = None


class VerifiedUid(str):
    """A Firebase UID that also carries the token's verified phone number.

    Callers and test stubs that only deal in plain UID strings keep working: a plain str has no
    phone, which reads as "not known" (see phone_of)."""
    phone: str | None = None

    def __new__(cls, uid: str, phone: str | None = None):
        value = super().__new__(cls, uid)
        value.phone = phone
        return value


def phone_of(uid) -> str | None:
    return getattr(uid, 'phone', None)


def phone_claim(claims: Mapping) -> str | None:
    """The phone_number claim, if it is a valid E.164 number. Never fails sign-in over it."""
    phone = claims.get('phone_number')
    return phone if isinstance(phone, str) and E164.fullmatch(phone) else None


def authenticate(token: str, project: str, verify: Callable | None = None) -> FirebaseIdentity:
    if not project or not isinstance(token, str) or not token or len(token)>16384:
        raise ValueError('invalid authentication input')
    if verify is None:
        from firebase_admin import auth, get_app
        app = get_app()
        if app.project_id != project:
            raise ValueError('Firebase project mismatch')
        verify = lambda value, **kw: auth.verify_id_token(value, app=app, **kw)
    claims: Mapping = verify(token, check_revoked=True)
    uid = claims.get('uid')
    if (not isinstance(uid, str) or not uid or len(uid)>128 or claims.get('sub') != uid
            or claims.get('aud') != project or claims.get('iss') != f'https://securetoken.google.com/{project}'):
        raise ValueError('invalid Firebase identity')
    return FirebaseIdentity(uid, project, phone_claim(claims))


def admin_app():
    import os
    import firebase_admin
    from app.identity_store import lock

    project = os.getenv('FIREBASE_PROJECT_ID')
    if not project:
        raise ValueError('Firebase project is not configured')
    with lock:
        try:
            app = firebase_admin.get_app()
        except ValueError:
            app = firebase_admin.initialize_app(options={'projectId': project})
    if app.project_id != project:
        raise ValueError('Firebase project mismatch')
    return app
