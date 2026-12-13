"""Admin web data endpoints: dashboard (ADM-009), customers (ADM-013/014), bookings (ADM-041–046, ADM-050).

Every endpoint calls one operations.admin_* gateway; see app/admin_access.py for the model.
"""
import uuid
from datetime import date
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query

from app.admin_access import AdminScope, call_json, require
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin', tags=['admin data'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

CustomerStatus = Literal['ACTIVE', 'INACTIVE', 'SUSPENDED', 'DELETED']


@router.get('/dashboard')
def dashboard(scope: AdminScope = Depends(require('dashboard:view'))):
    return call_json(scope, 'SELECT operations.admin_dashboard()')


@router.get('/users')
def customers(
    q: str | None = Query(default=None, max_length=100),
    status: CustomerStatus | None = None,
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('users:view')),
):
    return call_json(scope, 'SELECT operations.admin_customers(:q, :s, :l, :o)', q=q, s=status, l=limit_, o=offset)


@router.get('/users/{customer_id}')
def customer(customer_id: uuid.UUID, scope: AdminScope = Depends(require('users:view'))):
    result = call_json(scope, 'SELECT operations.admin_customer(:id)', id=customer_id)
    if result is None:
        raise HTTPException(404, 'Customer not found')
    return result


# ---------- bookings, read-only (slice 5.2: ADM-041 to ADM-046, ADM-050) ----------

BookingView = Literal['ALL', 'UPCOMING', 'COMPLETED', 'CANCELLED']
BookingStatus = Literal['PENDING_PAYMENT', 'CONFIRMED', 'COMPLETED', 'CANCELLED', 'EXPIRED']


@router.get('/bookings')
def bookings(
    view: BookingView = 'ALL',
    q: str | None = Query(default=None, max_length=100),
    status: BookingStatus | None = None,
    date_from: date | None = Query(default=None, alias='from'),
    date_to: date | None = Query(default=None, alias='to'),
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('bookings:view')),
):
    return call_json(scope, 'SELECT operations.admin_bookings(:v, :q, :s, :f, :t, :l, :o)',
                     v=view, q=q, s=status, f=date_from, t=date_to, l=limit_, o=offset)


@router.get('/bookings/expired-holds')
def expired_holds(
    date_from: date | None = Query(default=None, alias='from'),
    date_to: date | None = Query(default=None, alias='to'),
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('bookings:view')),
):
    return call_json(scope, 'SELECT operations.admin_expired_holds(:f, :t, :l, :o)', f=date_from, t=date_to, l=limit_, o=offset)


# Phase 6, read-only monitors (migration 0035: ADM-047 to ADM-049). Registered before /bookings/{booking_id}.

@router.get('/bookings/reschedules')
def reschedules(
    q: str | None = Query(default=None, max_length=100),
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('bookings:view')),
):
    return call_json(scope, 'SELECT operations.admin_reschedules(:q, :l, :o)', q=q, l=limit_, o=offset)


@router.get('/bookings/manual')
def manual_bookings(
    q: str | None = Query(default=None, max_length=100),
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('bookings:view')),
):
    return call_json(scope, 'SELECT operations.admin_manual_bookings(:q, :l, :o)', q=q, l=limit_, o=offset)


@router.get('/bookings/conflicts')
def booking_conflicts(scope: AdminScope = Depends(require('bookings:view'))):
    return call_json(scope, 'SELECT operations.admin_booking_conflicts()')


@router.get('/bookings/{booking_id}')
def booking(booking_id: uuid.UUID, scope: AdminScope = Depends(require('bookings:view'))):
    result = call_json(scope, 'SELECT operations.admin_booking(:id)', id=booking_id)
    if result is None:
        raise HTTPException(404, 'Booking not found')
    return result


@router.get('/bookings/{booking_id}/session')
def match_session(booking_id: uuid.UUID, scope: AdminScope = Depends(require('bookings:view'))):
    result = call_json(scope, 'SELECT operations.admin_match_session(:id)', id=booking_id)
    if result is None:
        raise HTTPException(404, 'Booking not found')
    return result


# ---------- insights and customer follow-ups (slice 5.8: ADM-010–012, 015–019) ----------

def _range(date_from: date | None, date_to: date | None) -> dict:
    return dict(f=date_from, t=date_to)


@router.get('/analytics/bookings')
def booking_analytics(
    date_from: date | None = Query(default=None, alias='from'),
    date_to: date | None = Query(default=None, alias='to'),
    scope: AdminScope = Depends(require('dashboard:view')),
):
    return call_json(scope, 'SELECT operations.admin_booking_analytics(:f, :t)', **_range(date_from, date_to))


@router.get('/analytics/revenue')
def revenue_analytics(
    date_from: date | None = Query(default=None, alias='from'),
    date_to: date | None = Query(default=None, alias='to'),
    scope: AdminScope = Depends(require('finance:view')),
):
    return call_json(scope, 'SELECT operations.admin_revenue_analytics(:f, :t)', **_range(date_from, date_to))


@router.get('/pending-actions')
def pending_actions(scope: AdminScope = Depends(require('dashboard:view'))):
    return call_json(scope, 'SELECT operations.admin_pending_actions()')


@router.get('/deletion-requests')
def deletion_requests(
    status: Literal['PENDING', 'IN_PROGRESS', 'COMPLETED', 'REJECTED'] | None = None,
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('users:manage')),
):
    return call_json(scope, 'SELECT operations.admin_deletion_requests(:s, :l, :o)', s=status, l=limit_, o=offset)


@router.get('/customer-activity')
def customer_activity(
    customer: uuid.UUID | None = None,
    kind: Literal['SIGN_IN', 'SIGN_OUT', 'BOOKING', 'PRIVACY', 'ADMIN_VIEW'] | None = None,
    date_from: date | None = Query(default=None, alias='from'),
    date_to: date | None = Query(default=None, alias='to'),
    limit_: int = Query(default=50, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('audit:view')),
):
    return call_json(scope, 'SELECT operations.admin_customer_activity(:u, :k, :f, :t, :l, :o)',
                     u=customer, k=kind, l=limit_, o=offset, **_range(date_from, date_to))


@router.get('/users/{customer_id}/bookings')
def customer_bookings(
    customer_id: uuid.UUID,
    status: BookingStatus | None = None,
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('users:view')),
):
    result = call_json(scope, 'SELECT operations.admin_customer_bookings(:u, :s, :l, :o)', u=customer_id, s=status, l=limit_, o=offset)
    if result is None:
        raise HTTPException(404, 'Customer not found')
    return result


@router.get('/users/{customer_id}/transactions')
def customer_transactions(
    customer_id: uuid.UUID,
    limit_: int = Query(default=25, ge=1, le=100, alias='limit'),
    offset: int = Query(default=0, ge=0, le=100_000),
    scope: AdminScope = Depends(require('finance:view')),
):
    result = call_json(scope, 'SELECT operations.admin_customer_transactions(:u, :l, :o)', u=customer_id, l=limit_, o=offset)
    if result is None:
        raise HTTPException(404, 'Customer not found')
    return result
