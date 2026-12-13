"""Password identity for admins. Passwords live with the identity provider, never in PostgreSQL.

Production uses Firebase Authentication (email/password) through the Identity Toolkit
REST API. Local development swaps in a fixed-account provider from
devtools/mock_identity_server.py, the same way mobile sign-in is mocked.
"""
import os
from typing import Protocol

import httpx
from fastapi import HTTPException


class InvalidResetToken(Exception):
    pass


class AdminIdentityProvider(Protocol):
    def verify_password(self, email: str, password: str) -> str | None:
        """Return the provider UID when the password is correct, else None."""

    def send_password_reset(self, email: str) -> None:
        """Email a single-use reset link. Must not reveal whether the account exists."""

    def confirm_password_reset(self, token: str, new_password: str) -> str:
        """Set the new password; return the account email. Raise InvalidResetToken."""

    def change_password(self, email: str, current_password: str, new_password: str) -> bool:
        """Return False when the current password is wrong."""


class UnconfiguredProvider:
    def _fail(self, *_args):
        raise HTTPException(503, 'Admin identity provider not configured')

    verify_password = send_password_reset = confirm_password_reset = change_password = _fail


class FirebaseIdentityProvider:
    """Firebase Authentication via the Identity Toolkit REST API.

    Not yet exercised against a real Firebase project; see docs/admin-web-plan.md.
    """

    BASE = 'https://identitytoolkit.googleapis.com/v1/accounts:'

    def __init__(self, api_key: str, timeout: float = 5.0):
        self._key = api_key
        self._timeout = timeout

    def _post(self, method: str, body: dict) -> tuple[int, dict]:
        try:
            r = httpx.post(self.BASE + method, params={'key': self._key}, json=body, timeout=self._timeout)
        except httpx.HTTPError:
            raise HTTPException(503, 'Identity provider unavailable') from None
        try:
            data = r.json()
        except ValueError:
            data = {}
        return r.status_code, data

    @staticmethod
    def _error(data: dict) -> str:
        return str(data.get('error', {}).get('message', ''))

    def _sign_in(self, email: str, password: str) -> dict | None:
        status, data = self._post('signInWithPassword', {'email': email, 'password': password, 'returnSecureToken': True})
        if status == 200:
            return data
        if self._error(data).startswith('TOO_MANY_ATTEMPTS'):
            raise HTTPException(429, 'Too many attempts. Try again later.')
        return None

    def verify_password(self, email: str, password: str) -> str | None:
        data = self._sign_in(email, password)
        return data.get('localId') if data else None

    def send_password_reset(self, email: str) -> None:
        self._post('sendOobCode', {'requestType': 'PASSWORD_RESET', 'email': email})

    def confirm_password_reset(self, token: str, new_password: str) -> str:
        status, data = self._post('resetPassword', {'oobCode': token, 'newPassword': new_password})
        if status != 200 or not data.get('email'):
            raise InvalidResetToken()
        return data['email']

    def change_password(self, email: str, current_password: str, new_password: str) -> bool:
        data = self._sign_in(email, current_password)
        if not data:
            return False
        status, _ = self._post('update', {'idToken': data['idToken'], 'password': new_password, 'returnSecureToken': False})
        if status != 200:
            raise HTTPException(503, 'Identity provider rejected the change')
        return True


def _default() -> AdminIdentityProvider:
    key = os.getenv('FIREBASE_WEB_API_KEY')
    return FirebaseIdentityProvider(key) if key else UnconfiguredProvider()


provider: AdminIdentityProvider = _default()
