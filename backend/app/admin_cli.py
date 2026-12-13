"""Provision admin accounts. There is no public admin registration.

Runs with the administrative database URL (MIGRATION_DATABASE_URL) because the runtime
role cannot assign roles or enrol MFA factors.

  python -m app.admin_cli create-admin --email a@pitchgo.in --name "Asha" --firebase-uid <uid> --role SUPER_ADMIN

Prints the TOTP enrolment URI once. Scan it into an authenticator app; it is not shown again.
"""
import argparse
import json
import os
import sys
import uuid

import psycopg

from app.admin_auth_api import ADMIN_ROLES
from app.admin_crypto import encrypt_secret, new_totp_secret, otpauth_uri


def provision_admin(conn: psycopg.Connection, *, email: str, name: str, firebase_uid: str, roles: list[str], secret: str | None = None) -> tuple[uuid.UUID, str | None]:
    """Create or update an admin. Returns (user id, new TOTP secret or None if already enrolled)."""
    unknown = set(roles) - set(ADMIN_ROLES)
    if unknown or not roles:
        raise ValueError(f'Unknown admin role(s): {sorted(unknown)}')
    email = email.strip().lower()
    with conn.transaction():
        row = conn.execute('SELECT id FROM iam.users WHERE firebase_uid=%s', (firebase_uid,)).fetchone()
        if row:
            user_id = row[0]
            conn.execute('UPDATE iam.users SET email=%s, display_name=%s WHERE id=%s', (email, name, user_id))
        else:
            user_id = uuid.uuid4()
            conn.execute("INSERT INTO iam.users(id,firebase_uid,display_name,email,status,created_at) VALUES(%s,%s,%s,%s,'ACTIVE',clock_timestamp())",
                         (user_id, firebase_uid, name, email))
        for code in roles:
            conn.execute('''INSERT INTO iam.user_roles(id,user_id,role_id) SELECT %s,%s,id FROM iam.roles WHERE code=%s
                            ON CONFLICT(user_id,role_id) DO NOTHING''', (uuid.uuid4(), user_id, code))
        enrolled = conn.execute('SELECT 1 FROM iam.mfa_factors WHERE user_id=%s AND disabled_at IS NULL', (user_id,)).fetchone()
        new_secret = None
        if not enrolled:
            new_secret = secret or new_totp_secret()
            conn.execute("INSERT INTO iam.mfa_factors(id,user_id,kind,secret_ciphertext) VALUES(%s,%s,'TOTP',%s)",
                         (uuid.uuid4(), user_id, encrypt_secret(new_secret)))
        conn.execute('''INSERT INTO operations.audit_logs(id,actor_id,action,target_type,target_id,occurred_at,details)
                        VALUES(%s,NULL,'admin.provisioned','iam.user',%s,clock_timestamp(),%s::jsonb)''',
                     (uuid.uuid4(), user_id, json.dumps({'roles': sorted(roles), 'mfa_enrolled': bool(new_secret), 'source': 'admin_cli'})))
    return user_id, new_secret


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog='python -m app.admin_cli')
    sub = parser.add_subparsers(dest='command', required=True)
    create = sub.add_parser('create-admin', help='Create or update an admin and enrol TOTP')
    create.add_argument('--email', required=True)
    create.add_argument('--name', required=True)
    create.add_argument('--firebase-uid', required=True, help='UID of the Firebase account that holds the password')
    create.add_argument('--role', action='append', required=True, choices=ADMIN_ROLES)
    args = parser.parse_args(argv)

    url = os.environ.get('MIGRATION_DATABASE_URL')
    if not url:
        print('MIGRATION_DATABASE_URL is required', file=sys.stderr)
        return 2
    with psycopg.connect(url) as conn:
        user_id, secret = provision_admin(conn, email=args.email, name=args.name, firebase_uid=args.firebase_uid, roles=args.role)
    print(f'Admin {args.email} ready (user {user_id}).')
    if secret:
        print('Add this to the admin\'s authenticator app now. It will not be shown again:')
        print(otpauth_uri(secret, args.email.lower()))
    else:
        print('MFA was already enrolled; the existing factor is unchanged.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
