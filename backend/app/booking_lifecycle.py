"""Single-process simulated booking lifecycle. No payment provider calls."""
import time
import uuid
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, ConfigDict, Field

from app import booking_api as booking
from app import booking_store as store
from app import user_api as users
from app.details_api import find
from app.ground_catalogue import today

router = APIRouter(prefix='/api/v1/demo/bookings')


class Mutation(BaseModel):
    model_config = ConfigDict(extra='forbid')
    request_id: uuid.UUID


class Cancel(Mutation):
    expected_revision: int = Field(ge=0)


class Move(Mutation):
    quote_id: uuid.UUID


def session_snapshot(record):
    return record.get('session') or booking.quotes[record['quote_id']]


def ground_name_city(ground_id):
    """Name and city for a booking's ground. An owner ground that is no longer live keeps the name the booking saw."""
    try:
        return find(ground_id, today())
    except HTTPException:
        from app.ground_directory import ground_info
        info = ground_info(ground_id)
        return {'name': info['name'], 'city': info['city'] or ''} if info else {'name': 'Ground no longer listed', 'city': ''}


def describe(record):
    if 'starts_at' in record and 'owner' not in record:  # a database view already carries its session
        session = record
    else:
        session = session_snapshot(record)
    ground = ground_name_city(record['selection']['ground_id'])
    status = record['status']
    if status == 'CONFIRMED' and session['starts_at'] + 90 * 60 <= time.time():
        status = 'COMPLETED'
    return {
        **booking.public(record), 'status': status, 'ground_name': ground['name'],
        'city': ground['city'], 'start': session['start'], 'end': session['end'],
    }


def owned_booking(booking_id, actor):
    record = booking.own(booking.holds, booking_id, actor)
    if not record['booking_reference']:
        raise HTTPException(404, 'Booking not found')
    return record


def require_future(record):
    if record['status'] != 'CONFIRMED' or session_snapshot(record)['starts_at'] <= time.time():
        raise HTTPException(409, 'Booking cannot be changed')


def financial_entry(record, kind, amount):
    balance = sum(
        entry['amount_minor'] if entry['kind'] == 'PAYMENT' else -entry['amount_minor']
        for entry in record['transactions']
    )
    if kind == 'REFUND' and amount > balance:
        raise HTTPException(409, 'Refund exceeds simulated payments')
    return {'id': str(uuid.uuid4()), 'kind': kind, 'amount_minor': amount, 'created_at': time.time()}


@router.get('/history')
def history(
    state: Literal['UPCOMING', 'COMPLETED'] = 'UPCOMING',
    q: str = Query('', max_length=100),
    ctx=Depends(users.current),
):
    if store.enabled():
        booking.actor(ctx)
        records = [describe(record) for record in store.PG.bookings(ctx) if record['booking_reference']]
    else:
        with users.lock:
            actor = booking.actor(ctx)
            records = [
                describe(record) for record in booking.holds.values()
                if record['owner'] == actor and record['booking_reference']
            ]
    items = [
        item for item in records
        if (item['status'] == 'CONFIRMED') == (state == 'UPCOMING')
        and q.strip().casefold() in ' '.join((
            item['ground_name'], item['selection']['team_name'], item['booking_reference'],
        )).casefold()
    ]
    return {'items': items, 'development_only': True}


@router.get('/history/{booking_id}')
def detail(booking_id: uuid.UUID, ctx=Depends(users.current)):
    actor = booking.actor(ctx)
    if store.enabled():
        record = store.PG.get(ctx, booking_id)
    else:
        with users.lock:
            record = booking.own(booking.holds, booking_id, actor).copy()
    if not record['booking_reference'] and record['status'] != 'PAYMENT_FAILED':
        raise HTTPException(404, 'Booking not found')
    return describe(record)


@router.post('/{booking_id}/cancel')
def cancel(booking_id: uuid.UUID, body: Cancel, ctx=Depends(users.current)):
    if store.enabled():
        booking.actor(ctx)
        return describe(store.PG.cancel(ctx, booking_id, body.expected_revision))
    with users.lock:
        actor = booking.actor(ctx)
        record = owned_booking(booking_id, actor)
        operation = 'cancel:' + str(booking_id)
        payload = body.model_dump(mode='json')
        previous = booking.replay(actor, operation, body.request_id, payload)
        if previous is not None:
            return previous
        require_future(record)
        if body.expected_revision != record['revision']:
            raise HTTPException(409, 'Booking changed; refresh before cancelling')
        refund = financial_entry(record, 'REFUND', record['total_minor'])
        record.update(status='CANCELLED', revision=record['revision'] + 1,
                      transactions=[*record['transactions'], refund])
        return booking.save(actor, operation, body.request_id, payload, describe(record))


@router.post('/{booking_id}/reschedule-quote')
def move_quote(booking_id: uuid.UUID, selection: booking.Selection, ctx=Depends(users.current)):
    if store.enabled():
        booking.actor(ctx)
        session, start = booking.priced_session(selection)
        return store.PG.reschedule_quote(ctx, booking_id, selection, session, start)
    with users.lock:
        actor = booking.actor(ctx)
        record = owned_booking(booking_id, actor)
        require_future(record)
        session, start = booking.priced_session(selection)
        target = selection.model_dump(mode='json')
        if target['session_id'] == record['selection']['session_id']:
            raise HTTPException(409, 'Choose another session')
        booking.expire()
        if booking.conflicts(target, record['id']):
            raise HTTPException(409, 'Conflicting reservation')
        amount = session['price_minor'][selection.side]
        quote_id = str(uuid.uuid4())
        quote = dict(
            id=quote_id, owner=actor, reschedule_for=record['id'], revision=record['revision'],
            selection=target, start=session['start'], end=session['end'], starts_at=start,
            total_minor=amount, difference_minor=amount - record['total_minor'],
            expires_at=min(start, time.time() + 300), development_only=True,
        )
        booking.quotes[quote_id] = quote
        return booking.public(quote)


@router.post('/{booking_id}/reschedule')
def move(booking_id: uuid.UUID, body: Move, ctx=Depends(users.current)):
    if store.enabled():
        booking.actor(ctx)
        return describe(store.PG.reschedule(ctx, booking_id, body.quote_id))
    with users.lock:
        actor = booking.actor(ctx)
        record = owned_booking(booking_id, actor)
        operation = 'reschedule:' + str(booking_id)
        payload = body.model_dump(mode='json')
        previous = booking.replay(actor, operation, body.request_id, payload)
        if previous is not None:
            return previous
        require_future(record)
        quote = booking.own(booking.quotes, body.quote_id, actor)
        if quote.get('reschedule_for') != record['id'] or quote['revision'] != record['revision']:
            raise HTTPException(409, 'Reschedule quote is stale')
        if quote['expires_at'] <= time.time():
            raise HTTPException(409, 'Reschedule quote expired')
        booking.expire()
        if booking.conflicts(quote['selection'], record['id']):
            raise HTTPException(409, 'Conflicting reservation')
        delta = quote['difference_minor']
        entries = record['transactions']
        if delta:
            adjustment = financial_entry(record, 'PAYMENT' if delta > 0 else 'REFUND', abs(delta))
            entries = [*entries, adjustment]
        record.update(selection=quote['selection'], session=booking.public(quote),
                      total_minor=quote['total_minor'], revision=record['revision'] + 1,
                      transactions=entries)
        return booking.save(actor, operation, body.request_id, payload, describe(record))


def actor_transactions(actor, ctx=None):
    if store.enabled():
        return [
            {**entry, 'booking_reference': record['booking_reference']}
            for record in store.PG.bookings(ctx) for entry in record['transactions']
        ]
    return [
        {**entry, 'booking_reference': record['booking_reference']}
        for record in booking.holds.values() if record['owner'] == actor
        for entry in record.get('transactions', [])
    ]


@router.get('/refunds')
def refunds(ctx=Depends(users.current)):
    with users.lock:
        actor = booking.actor(ctx)
        return {'items': [entry for entry in actor_transactions(actor, ctx) if entry['kind'] == 'REFUND']}


@router.get('/transactions')
def transactions(ctx=Depends(users.current)):
    with users.lock:
        return {'items': actor_transactions(booking.actor(ctx), ctx)}
