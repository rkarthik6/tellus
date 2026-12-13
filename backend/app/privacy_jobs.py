"""Privacy jobs (item 16, CR-023; database/privacy_retention.sql): the account-deletion executor and the
retention sweeper. Run from a scheduler or a shell; neither starts inside the API process.

Deletion executor, per due request (30-day grace period over, not cancelled):
  1. compliance.tx_deletion_claim() checks for a legal hold (blocked requests stay PENDING), then revokes
     sessions, deletes devices and push tokens, anonymises the profile and identity, keeps bookings and finance
     under the pseudonymous account id, and records each step in compliance.deletion_actions. Committed.
  2. The Firebase Auth user is deleted (PITCHGO_FIREBASE_DELETE_ENABLED=true; otherwise SKIPPED_DISABLED).
     A missing user counts as deleted. Any other Firebase error leaves the request IN_PROGRESS for the next run
     (the database steps are idempotent).
  3. compliance.tx_deletion_finish() replaces the Firebase UID, marks the account DELETED and the request COMPLETED.

Retention sweeper: always a dry run first, which records a report in compliance.retention_runs and prints its id.
A real run takes that id (valid 24 hours, same policy versions, used once).

  python -m app.privacy_jobs delete [--limit N]
  python -m app.privacy_jobs sweep --dry-run
  python -m app.privacy_jobs sweep --apply <dry-run id>

Never logs names, phone numbers, emails or Firebase UIDs.
"""
import argparse
import json
import logging
import os
from typing import Callable

from sqlalchemy import text

log = logging.getLogger('pitchgo.privacy')


class FirebaseDeleteError(RuntimeError):
    """Temporary Firebase failure: retry the request on the next run."""


def firebase_delete_enabled() -> bool:
    return os.getenv('PITCHGO_FIREBASE_DELETE_ENABLED', 'false').strip().lower() == 'true'


def firebase_deleter(uid: str) -> str:
    """Delete one Firebase Auth user. Returns DELETED or NOT_FOUND; raises FirebaseDeleteError otherwise.
    Needs FIREBASE_PROJECT_ID and Admin SDK credentials (GOOGLE_APPLICATION_CREDENTIALS, kept outside the repo)."""
    import firebase_admin
    from firebase_admin import auth
    project = os.getenv('FIREBASE_PROJECT_ID')
    if not project:
        raise FirebaseDeleteError('FIREBASE_PROJECT_ID not configured')
    try:
        try:
            app = firebase_admin.get_app()
        except ValueError:
            app = firebase_admin.initialize_app(options={'projectId': project})
        auth.delete_user(uid, app=app)
        return 'DELETED'
    except auth.UserNotFoundError:
        return 'NOT_FOUND'
    except Exception as error:
        raise FirebaseDeleteError(type(error).__name__) from None


def _engine(engine):
    if engine is not None:
        return engine
    from app.db import engine as make_engine
    return make_engine()


def delete_one(engine, deleter: Callable[[str], str] | None, enabled: bool) -> dict | None:
    """Process one due request. Returns {deletion_id, status} or None when nothing is due."""
    with engine.begin() as conn:
        claim = conn.execute(text('SELECT compliance.tx_deletion_claim()')).scalar_one()
    if claim is None:
        return None
    deletion = str(claim['deletion_id'])
    if not enabled:
        outcome = 'SKIPPED_DISABLED'
    else:
        try:
            outcome = (deleter or firebase_deleter)(claim['firebase_uid'])
        except FirebaseDeleteError as error:
            log.warning('deletion=%s firebase step failed (%s); retried next run', deletion, error)
            return {'deletion_id': deletion, 'status': 'IN_PROGRESS'}
    with engine.begin() as conn:
        result = conn.execute(text('SELECT compliance.tx_deletion_finish(:d, :o)'), {'d': deletion, 'o': outcome}).scalar_one()
    log.info('deletion=%s firebase=%s status=%s', deletion, outcome, result['status'])
    return {'deletion_id': deletion, 'status': result['status'], 'firebase': outcome}


def run_deletions(engine=None, deleter: Callable[[str], str] | None = None, enabled: bool | None = None,
                  limit: int = 20) -> list[dict]:
    engine = _engine(engine)
    enabled = firebase_delete_enabled() if enabled is None else enabled
    done, seen = [], set()
    for _ in range(limit):
        item = delete_one(engine, deleter, enabled)
        if item is None or item['deletion_id'] in seen:  # a failing Firebase step is retried next run, not now
            break
        seen.add(item['deletion_id'])
        done.append(item)
        if item['status'] == 'IN_PROGRESS':
            break
    return done


def sweep(engine=None, dry_run: bool = True, approved_run: str | None = None) -> dict:
    engine = _engine(engine)
    with engine.begin() as conn:
        return conn.execute(text('SELECT compliance.tx_retention_sweep(:d, :a)'),
                            {'d': dry_run, 'a': approved_run}).scalar_one()


def main(argv=None):
    parser = argparse.ArgumentParser(prog='python -m app.privacy_jobs')
    sub = parser.add_subparsers(dest='command', required=True)
    d = sub.add_parser('delete', help='run the account-deletion executor once')
    d.add_argument('--limit', type=int, default=20)
    s = sub.add_parser('sweep', help='retention sweeper')
    group = s.add_mutually_exclusive_group(required=True)
    group.add_argument('--dry-run', action='store_true')
    group.add_argument('--apply', metavar='DRY_RUN_ID')
    args = parser.parse_args(argv)
    if args.command == 'delete':
        print(json.dumps(run_deletions(limit=args.limit), default=str))
    else:
        print(json.dumps(sweep(dry_run=bool(args.dry_run), approved_run=args.apply), indent=2, default=str))


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO)
    main()
