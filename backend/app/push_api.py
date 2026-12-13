"""Session-bound Android device registration and customer notification history."""
from datetime import datetime, timezone
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text

from app import transactional_push as push
from app.identity_store import lock, store
from app.user_api import current

router = APIRouter(prefix='/api/v1')
memory_devices = {}
memory_notifications = {}


class Installation(BaseModel):
    model_config = ConfigDict(extra='forbid')
    installation_id: UUID


class Registration(Installation):
    platform: Literal['ANDROID']
    token: str = Field(min_length=1, max_length=4096, pattern=r'^[!-~]+$')


def execute(ctx, sql, params=None):
    with store().bound(ctx[0]) as (conn, _):
        return conn.execute(text(sql), params or {}).scalar_one()


def check_installation(ctx, installation):
    if str(installation) != ctx[1]['installation_id'] or ctx[1]['platform'] != 'ANDROID':
        raise HTTPException(403, 'Installation does not match the Android session')


@router.post('/devices/register')
def register(body: Registration, ctx=Depends(current)):
    check_installation(ctx, body.installation_id)
    try:
        ciphertext, digest = push.protect(body.token)
    except push.ConfigError:
        raise HTTPException(503, 'Push registration unavailable') from None
    st = store()
    if st.name == 'memory':
        with lock:
            uid = st.user_id(*ctx)
            installation = str(body.installation_id)
            for (owner, device), record in memory_devices.items():
                if (owner, device) != (uid, installation) and (record['digest'] == digest or device == installation):
                    record.update(active=False, reason='REPLACED')
            memory_devices[uid, installation] = dict(ciphertext=ciphertext, digest=digest, active=True)
        return {'registered': True}
    return execute(ctx, 'SELECT communication.tx_push_register(:i,:p,:c,:d)',
                   dict(i=body.installation_id, p=body.platform, c=ciphertext, d=digest))


def memory_logout(ctx, all_devices=False):
    st = store()
    if st.name != 'memory':
        return
    with lock:
        uid = st.user_id(*ctx)
        for (owner, installation), record in memory_devices.items():
            if owner == uid and (all_devices or installation == ctx[1]['installation_id']) and record['active']:
                record.update(active=False, reason='LOGOUT')


@router.delete('/devices/current', status_code=204)
def unregister(body: Installation, ctx=Depends(current)):
    check_installation(ctx, body.installation_id)
    if store().name == 'memory':
        memory_logout(ctx)
    else:
        execute(ctx, 'SELECT communication.tx_push_unregister()')


def memory_history(ctx):
    uid = store().user_id(*ctx)
    return memory_notifications.setdefault(uid, [])


@router.get('/notifications')
def notifications(before: datetime | None = None, before_id: UUID | None = None,
                  limit: Annotated[int, Query(ge=1, le=100)] = 30, ctx=Depends(current)):
    if (before is None) != (before_id is None) or (before and before.tzinfo is None):
        raise HTTPException(422, 'Invalid notification cursor')
    if store().name == 'memory':
        with lock:
            rows = [dict(row) for row in memory_history(ctx)]
        unread = sum(row['read_at'] is None for row in rows)
        rows.sort(key=lambda row: (row['created_at'], row['id']), reverse=True)
        if before:
            rows = [row for row in rows if (row['created_at'], row['id']) < (before, str(before_id or UUID(int=0)))]
        rows = rows[:limit]
    else:
        with store().bound(ctx[0]) as (conn, _):
            rows = conn.execute(text('SELECT communication.tx_my_notifications(:b,:i,:n)'),
                                dict(b=before, i=before_id, n=limit)).scalar_one()
            unread = conn.execute(text('SELECT communication.tx_unread_count()')).scalar_one()
    cursor = {'before': rows[-1]['created_at'], 'before_id': rows[-1]['id']} if len(rows) == limit else None
    return {'items': rows, 'next_cursor': cursor, 'unread_count': unread}


@router.get('/notifications/unread-count')
def unread_count(ctx=Depends(current)):
    if store().name == 'memory':
        with lock:
            return {'count': sum(row['read_at'] is None for row in memory_history(ctx))}
    return {'count': execute(ctx, 'SELECT communication.tx_unread_count()')}


@router.patch('/notifications/{notification_id}/read', status_code=204)
def mark_read(notification_id: UUID, ctx=Depends(current)):
    if store().name == 'memory':
        with lock:
            for row in memory_history(ctx):
                if row['id'] == str(notification_id):
                    row['read_at'] = row['read_at'] or datetime.now(timezone.utc)
                    return
    elif execute(ctx, 'SELECT communication.tx_mark_read(:i)', dict(i=notification_id)):
        return
    raise HTTPException(404, 'Notification unavailable')


@router.post('/notifications/read-all')
def mark_all_read(ctx=Depends(current)):
    if store().name == 'memory':
        now = datetime.now(timezone.utc)
        with lock:
            unread = [row for row in memory_history(ctx) if row['read_at'] is None]
            for row in unread:
                row['read_at'] = now
        return {'updated': len(unread)}
    return {'updated': execute(ctx, 'SELECT communication.tx_mark_all_read()')}

