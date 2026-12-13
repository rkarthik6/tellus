"""PostgreSQL booking store behind the /api/v1/demo/bookings contracts (migration 0018).

Selected with PITCHGO_BOOKING_STORE=postgres (default: memory, the in-process simulator).
The Postgres store needs the Postgres identity store, because every call runs inside
identity_store.POSTGRES.bound(), which binds app.actor_id for the r9/0018 tx_* gateways.

Mapping between the app's demo ids and database rows:
  * Each demo ground (demo-<city>-<i>) is one organization with one playing area. Ids are
    md5('pitchgo-demo:<kind>:<ground id>') as a UUID, the same formula as demo_catalogue.sql.
  * A session id "<ground>:<date>:<PERIOD>:<i>" is the 90-minute Asia/Kolkata period that
    details_api.sample_availability describes; the booking id doubles as the hold id.

Payments go through the 0019 gateways (finance.tx_create_payment_order, tx_record_capture).
Differences from the simulator, all enforced by the database rules:
  * a reschedule stays on the same ground and may not cost more than the booking;
  * a failed simulated payment releases the hold (0020_release_hold) and reads PAYMENT_FAILED;
  * the 22:30-24:00 evening slot cannot be booked (see demo_catalogue.sql).
"""
import hashlib
import os
import time
import uuid
from datetime import date, datetime, time as dtime, timedelta
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from psycopg.types.range import Range
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app.ground_catalogue import CITIES

IST = ZoneInfo('Asia/Kolkata')
PERIODS = {'MORNING': 6, 'AFTERNOON': 12, 'EVENING': 18}
STATUS = {'PENDING_PAYMENT': 'HELD'}  # other database statuses keep their names
POLICY = 'Demo only: no money collected; full refund at any notice.'


def demo_uuid(kind: str, ground_id: str) -> uuid.UUID:
    return uuid.UUID(hashlib.md5(f'pitchgo-demo:{kind}:{ground_id}'.encode(), usedforsecurity=False).hexdigest())


GROUNDS = [f'demo-{c}-{i}' for c in range(len(CITIES)) for i in range(12)]
GROUND_BY_AREA = {demo_uuid('area', g): g for g in GROUNDS}


def enabled() -> bool:
    name = os.getenv('PITCHGO_BOOKING_STORE', 'memory')
    if name not in ('memory', 'postgres'):
        raise RuntimeError('PITCHGO_BOOKING_STORE must be "postgres" or "memory"')
    return name == 'postgres'


class HoldNotPayable(HTTPException):
    """The hold expired, failed or was released before the payment arrived: refund the payment."""
    def __init__(self, status):
        super().__init__(409, f'Hold not payable ({status})')


CANCEL_REASON = uuid.UUID(hashlib.md5(b'cancellation_reason:PLANS_CHANGED', usedforsecurity=False).hexdigest())  # master_data.sql


def period_of(ground_id: str, session_id: str):
    """(start, end) aware datetimes for a demo session id; 409 if malformed or for another ground."""
    try:
        gid, day, name, index = session_id.rsplit(':', 3)
        day, index = date.fromisoformat(day), int(index)
        base = PERIODS[name]
    except (ValueError, KeyError):
        raise HTTPException(409, 'Session unavailable') from None
    if gid != ground_id or not 0 <= index < 4:
        raise HTTPException(409, 'Session unavailable')
    start = datetime.combine(day, dtime(base), IST) + timedelta(minutes=90 * index)
    return start, start + timedelta(minutes=90)


def session_id_of(ground_id: str, start: datetime) -> tuple[str, str]:
    local = start.astimezone(IST)
    minutes = local.hour * 60 + local.minute
    name = 'EVENING' if local.hour >= 18 else 'AFTERNOON' if local.hour >= 12 else 'MORNING'
    index = (minutes - PERIODS[name] * 60) // 90
    return f'{ground_id}:{local.date()}:{name}:{index}', str(local.date())


def bookable(start: datetime, end: datetime) -> bool:
    """reservation.is_open needs start and end on the same local date (no 22:30-24:00 slot)."""
    return start.astimezone(IST).date() == end.astimezone(IST).date()


def _hhmm(moment: datetime) -> str:
    return moment.astimezone(IST).strftime('%H:%M')


def _rejected(exc: DBAPIError) -> HTTPException:
    state = getattr(exc.orig, 'sqlstate', None)
    message = getattr(getattr(exc.orig, 'diag', None), 'message_primary', None) or ''
    if state == '23P01':
        return HTTPException(409, 'Conflicting reservation')
    if state in ('42501', 'P0002'):
        return HTTPException(404, 'Not found')
    if state == '23505':
        return HTTPException(409, 'Quote already used')
    if message == 'hold limit':
        return HTTPException(409, 'Hold limit')
    if message == 'expired or legacy quote':
        return HTTPException(409, 'Quote expired')
    if message in ('confirmed booking required', 'booking started'):
        return HTTPException(409, 'Booking cannot be changed')
    if message == 'same session':
        return HTTPException(409, 'Choose another session')
    if message.startswith('additional capture required'):
        return HTTPException(409, 'The new session costs more; cancel and book it instead')
    if state == '55000':
        return HTTPException(409, 'Hold not payable')
    if state in ('P0001', '22023'):
        return HTTPException(409, 'Booking rejected')
    raise exc


def _bound(ctx):
    from app.identity_store import POSTGRES
    return POSTGRES.bound(ctx[0])


def _hold_view(row) -> dict:
    period = row['period']
    from app.ground_directory import ground_of_area
    found = ground_of_area(row['area_id'])
    ground_id = found['ground_id'] if found else 'unknown'
    session_id, match_date = session_id_of(ground_id, period.lower)
    status = STATUS.get(row['status'], row['status'])
    view = dict(
        id=str(row['booking_id']), quote_id=str(row['quote_id']),
        selection=dict(ground_id=ground_id, match_date=match_date, area='pitch-1', ball=row['ball_type'],
                       format=row['match_format'], session_id=session_id, side=row['side'],
                       team_name=row['team_name'] or ''),
        status=status, expires_at=row['hold_expires'].timestamp() if row['hold_expires'] else None,
        total_minor=row['total_minor'], currency='INR', development_only=True,
        booking_reference='DEMO-' + str(row['booking_id']) if status not in ('HELD', 'EXPIRED') else None,
        revision=row['revision'], start=_hhmm(period.lower), end=_hhmm(period.upper),
        starts_at=period.lower.timestamp(), transactions=[],
    )
    if row['paid_minor']:
        view['transactions'].append({'id': str(uuid.uuid5(row['booking_id'], 'payment')), 'kind': 'PAYMENT',
                                     'amount_minor': row['paid_minor'], 'created_at': None})
    if row['refund_minor'] is not None:
        view['transactions'].append({'id': str(uuid.uuid5(row['booking_id'], 'refund')), 'kind': 'REFUND',
                                     'amount_minor': row['refund_minor'], 'created_at': None})
    return view


class PgBookingStore:
    def quote(self, ctx, body, session, starts_at) -> dict:
        start, end = period_of(body.ground_id, body.session_id)
        if not bookable(start, end):
            raise HTTPException(409, 'Session unavailable')
        from app.ground_directory import ref as ground_ref
        ref = ground_ref(body.ground_id)
        if ref is None:
            raise HTTPException(404, 'Ground not found')
        try:
            with _bound(ctx) as (c, _):
                row = c.execute(
                    text('SELECT * FROM reservation.tx_quote(:o, :a, :p, :ball, :fmt, :side, :team)'),
                    dict(o=ref[0], a=ref[2], p=Range(start, end, '[)'), ball=body.ball, fmt=body.format, side=body.side,
                         team=body.team_name),
                ).mappings().one()
        except DBAPIError as exc:
            raise _rejected(exc) from None
        total = row['o_total']
        return dict(id=str(row['o_quote']), selection=body.model_dump(mode='json'), start=session['start'],
                    end=session['end'], starts_at=starts_at, expires_at=row['o_expires'].timestamp(),
                    price_minor=total, tax_minor=0, total_minor=total, currency='INR', policy=POLICY,
                    development_only=True)

    def hold(self, ctx, quote_id) -> dict:
        try:
            with _bound(ctx) as (c, _):
                booking_id = c.execute(text('SELECT reservation.tx_hold(:q)'), {'q': quote_id}).scalar_one()
        except DBAPIError as exc:
            if getattr(exc.orig, 'sqlstate', None) != '23505':
                raise _rejected(exc) from None
            # A concurrent replay of the same quote won the race: return its booking.
            with _bound(ctx) as (c, _):
                booking_id = c.execute(
                    text('SELECT booking_id FROM reservation.tx_my_bookings() WHERE quote_id=:q'), {'q': quote_id},
                ).scalar_one_or_none()
            if booking_id is None:
                raise _rejected(exc) from None
        return self.get(ctx, booking_id)

    def get(self, ctx, booking_id) -> dict:
        with _bound(ctx) as (c, _):
            row = c.execute(text('SELECT * FROM reservation.tx_my_bookings(:b)'), {'b': booking_id}).mappings().first()
        if row is None:
            raise HTTPException(404, 'Not found')
        return _hold_view(row)

    @staticmethod
    def _row(c, booking_id):
        row = c.execute(text('SELECT * FROM reservation.tx_my_bookings(:b)'), {'b': booking_id}).mappings().first()
        if row is None:
            raise HTTPException(404, 'Not found')
        return row

    def capture(self, c, booking_id, provider, provider_order_id, provider_payment_id, amount_minor) -> dict:
        """Record a captured payment and confirm the booking, in the caller's bound transaction.
        Idempotent on provider_payment_id. HoldNotPayable when the caller must refund."""
        row = self._row(c, booking_id)
        if provider_payment_id in (row['payment_ids'] or ()):
            return _hold_view(row)  # replay of the payment that confirmed this booking
        if row['status'] != 'PENDING_PAYMENT':
            raise HoldNotPayable(STATUS.get(row['status'], row['status']))  # late or duplicate: refund
        if amount_minor != row['total_minor']:
            raise HoldNotPayable('amount mismatch')
        try:
            order = c.execute(text('SELECT finance.tx_create_payment_order(:o, :b, :p, :po)'),
                              dict(o=row['organization_id'], b=booking_id, p=provider,
                                   po=provider_order_id)).scalar_one()
            result = c.execute(text('SELECT finance.tx_record_capture(:o, :ord, :p, :pay, :amt)'),
                               dict(o=row['organization_id'], ord=order, p=provider, pay=provider_payment_id,
                                    amt=amount_minor)).scalar_one()
        except DBAPIError as exc:
            if getattr(exc.orig, 'sqlstate', None) == '55000':
                raise HoldNotPayable('payment order conflict') from None
            raise _rejected(exc) from None
        if result in ('RECONCILIATION_REQUIRED', 'DUPLICATE_PAYMENT'):
            raise HoldNotPayable(result)
        return _hold_view(self._row(c, booking_id))

    def simulate_payment(self, ctx, booking_id, request_id, outcome) -> dict:
        with _bound(ctx) as (c, _):
            row = self._row(c, booking_id)
            if outcome == 'FAILURE':
                if row['status'] == 'PAYMENT_FAILED':
                    return _hold_view(row)  # replay
                if row['status'] != 'PENDING_PAYMENT':
                    raise HTTPException(409, 'Hold not active')
                try:  # release the slot now, as the simulator does (0020_release_hold)
                    c.execute(text('SELECT reservation.tx_release_hold(:b)'), {'b': booking_id})
                except DBAPIError as exc:
                    raise _rejected(exc) from None
                return _hold_view(self._row(c, booking_id))
            payment_id = f'simpay_{uuid.UUID(str(request_id)).hex}'
            if payment_id in (row['payment_ids'] or ()):
                return _hold_view(row)  # replay of this simulated payment
            if row['status'] != 'PENDING_PAYMENT':
                raise HTTPException(409, 'Hold not active')
            try:
                return self.capture(c, booking_id, 'simulated', f'simorder_{uuid.UUID(str(booking_id)).hex}',
                                    payment_id, row['total_minor'])
            except HoldNotPayable:
                raise HTTPException(409, 'Hold not active') from None

    def cancel(self, ctx, booking_id, expected_revision) -> dict:
        with _bound(ctx) as (c, _):
            row = self._row(c, booking_id)
            if row['status'] == 'CANCELLED':
                return _hold_view(row)  # replay
            if row['status'] != 'CONFIRMED' or row['period'].lower.timestamp() <= time.time():
                raise HTTPException(409, 'Booking cannot be changed')
            if row['revision'] != expected_revision:
                raise HTTPException(409, 'Booking changed; refresh before cancelling')
            try:
                c.execute(text('SELECT reservation.tx_cancel_paid(:o, :b, :r)'),
                          dict(o=row['organization_id'], b=booking_id, r=CANCEL_REASON))
            except DBAPIError as exc:
                raise _rejected(exc) from None
            return _hold_view(self._row(c, booking_id))

    def reschedule_quote(self, ctx, booking_id, body, session, starts_at) -> dict:
        with _bound(ctx) as (c, _):
            row = self._row(c, booking_id)
        current = _hold_view(row)
        if row['status'] != 'CONFIRMED' or row['period'].lower.timestamp() <= time.time():
            raise HTTPException(409, 'Booking cannot be changed')
        if body.ground_id != current['selection']['ground_id']:
            raise HTTPException(409, 'Reschedule within the same ground')
        if body.side != row['side']:
            raise HTTPException(409, 'Keep the same side when rescheduling')
        if body.session_id == current['selection']['session_id']:
            raise HTTPException(409, 'Choose another session')
        quote = self.quote(ctx, body, session, starts_at)
        if quote['total_minor'] > row['total_minor']:
            raise HTTPException(409, 'The new session costs more; cancel and book it instead')
        return {**quote, 'reschedule_for': str(booking_id), 'revision': row['revision'],
                'difference_minor': quote['total_minor'] - row['total_minor']}

    def reschedule(self, ctx, booking_id, quote_id) -> dict:
        with _bound(ctx) as (c, _):
            row = self._row(c, booking_id)
            q = c.execute(text('SELECT * FROM reservation.tx_my_quote(:q)'), {'q': quote_id}).mappings().first()
            if q is None:
                raise HTTPException(404, 'Not found')
            if q['organization_id'] != row['organization_id'] or q['side'] != row['side']:
                raise HTTPException(409, 'Reschedule quote is stale')
            if q['expires_at'].timestamp() <= time.time():
                raise HTTPException(409, 'Reschedule quote expired')
            if q['period'] == row['period'] and row['status'] == 'CONFIRMED':
                return _hold_view(row)  # replay: already moved to this session
            try:
                c.execute(text('SELECT reservation.tx_move_booking(:o, :b, :a, :p, :ball, :fmt)'),
                          dict(o=row['organization_id'], b=booking_id, a=q['area_id'], p=q['period'],
                               ball=q['ball_type'], fmt=q['match_format']))
            except DBAPIError as exc:
                raise _rejected(exc) from None
            return _hold_view(self._row(c, booking_id))

    def get_for_owner(self, owner, booking_id) -> dict:
        """A hold/booking as its owner sees it, without a session token. Server-verified flows only
        (owner from server-side state such as the checkout token, never from the client)."""
        from app.identity_store import POSTGRES
        with POSTGRES.bound_user(owner) as c:
            return _hold_view(self._row(c, booking_id))

    def bookings(self, ctx) -> list[dict]:
        with _bound(ctx) as (c, _):
            rows = c.execute(text('SELECT * FROM reservation.tx_my_bookings()')).mappings().all()
        return [_hold_view(r) for r in rows]

    def occupancy(self, ctx, ground_ids, day: date) -> dict:
        """{session_id: [{'side','ball','format'}]} of live rights on these grounds for one local day.
        Sessions overlapping an unreleased maintenance/owner block get a {'side': 'BLOCKED'} entry."""
        if not ground_ids:
            return {}
        from app.ground_directory import ref as ground_ref
        start = datetime.combine(day, dtime(0), IST)
        refs = {g: r for g in ground_ids if (r := ground_ref(g, fresh=False)) is not None}
        if not refs:
            return {}
        by_area = {r[2]: g for g, r in refs.items()}
        params = dict(o=[r[0] for r in refs.values()], a=[r[2] for r in refs.values()],
                      w=Range(start, start + timedelta(days=1), '[)'))
        with _bound(ctx) as (c, _):
            rows = c.execute(text('SELECT * FROM reservation.tx_occupancy(:o, :a, :w)'), params).mappings().all()
            blocks = c.execute(text('SELECT * FROM reservation.tx_blocked(:o, :a, :w)'), params).mappings().all()
        taken = {}
        for r in rows:
            session_id, _ = session_id_of(by_area[r['area_id']], r['period'].lower)
            side = {'A': 'TEAM_A', 'B': 'TEAM_B'}[r['side']]
            taken.setdefault(session_id, []).append(dict(side=side, ball=r['ball_type'], format=r['match_format']))
        for r in blocks:
            ground_id = by_area.get(r['area_id'])
            if ground_id is None:
                continue
            for name in PERIODS:
                for index in range(4):
                    session_id = f'{ground_id}:{day}:{name}:{index}'
                    lo, hi = period_of(ground_id, session_id)
                    if (r['period'].lower is None or r['period'].lower < hi) and (r['period'].upper is None or lo < r['period'].upper):
                        taken.setdefault(session_id, []).append(dict(side='BLOCKED', ball=None, format=None))
        return taken


PG = PgBookingStore()


def side_open(taken: list[dict], side: str, ball: str | None, fmt: str | None) -> bool:
    """Whether `side` of a session can still be booked given its live rights (same rules as
    reservation.available: a session already set up for another ball/format is fully taken)."""
    for other in taken:
        if other['side'] == 'BLOCKED':
            return False
        if (ball and other['ball'] != ball) or (fmt and other['format'] != fmt):
            return False
        if side == 'FULL' or other['side'] == side:
            return False
    return True
