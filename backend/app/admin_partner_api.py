"""Admin web: ground owners (ADM-020–028) and grounds (ADM-029–040). Migration 0028.

Every endpoint calls one organization.admin_* gateway (backend/database/admin_partners.sql). As in
app/admin_access.py, the permission named in `require` documents the endpoint; PostgreSQL makes the check.
Gateway errors become HTTP errors with the gateway's own message, so the admin sees why an action was refused.
"""
import json
import uuid
from contextlib import contextmanager
from datetime import date, datetime
from typing import Iterator, Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import Connection, text
from sqlalchemy.exc import DBAPIError

from app.admin_access import FORBIDDEN, AdminScope, require
from app.db import engine
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin', tags=['admin owners and grounds'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

_STATUS = {'P0002': 404, '55000': 409, '23505': 409, '23P01': 409, '22023': 422}


def _db_error(e: DBAPIError) -> HTTPException | None:
    orig = e.orig
    state = getattr(orig, 'sqlstate', None)
    diag = getattr(orig, 'diag', None)
    message = (getattr(diag, 'message_primary', None) or '').strip()
    if state == '42501':
        # "permission x required" comes from iam.admin_require; other 42501s are business rules with a reason.
        return HTTPException(403, FORBIDDEN if not message or message.startswith('permission ') else message)
    if state in _STATUS:
        if state == '22023' and (not message or message.startswith('invalid ')):
            message = 'Some details are not valid.'
        return HTTPException(_STATUS[state], message or 'Request refused')
    return None


@contextmanager
def _tx(scope: AdminScope) -> Iterator[Connection]:
    try:
        with engine().begin() as c:
            c.execute(text("SELECT set_config('app.admin_session_digest', :d, true), set_config('app.admin_client_ip', :ip, true)"),
                      dict(d=scope.digest, ip=scope.ctx.ip or ''))
            yield c
    except DBAPIError as e:
        mapped = _db_error(e)
        if mapped:
            raise mapped from None
        raise


def call(scope: AdminScope, sql: str, not_found: str | None = None, **params):
    with _tx(scope) as c:
        result = c.execute(text(sql), params).scalar_one()
    if result is None and not_found:
        raise HTTPException(404, not_found)
    return result


Limit = Query(default=25, ge=1, le=100, alias='limit')
Offset = Query(default=0, ge=0, le=100_000)
Search = Query(default=None, max_length=100)
Reason = Field(default=None, max_length=300)


# ---------- ground owners ----------

OwnerStatus = Literal['APPROVED', 'SUSPENDED', 'UNVERIFIED']
ApplicationStatus = Literal['PENDING', 'APPROVED', 'REJECTED', 'SUSPENDED']


class Decision(BaseModel):
    decision: Literal['APPROVED', 'REJECTED', 'SUSPENDED']
    reason: str | None = Reason
    # 0047: approve as PitchGo-owned (PitchGo's own grounds: no commission, GST registration or payout account).
    platform_owned: bool = False


class PlatformFlag(BaseModel):
    platform_owned: bool
    reason: str | None = Reason


@router.get('/owners')
def owners(status: OwnerStatus | None = None, q: str | None = Search, limit_: int = Limit, offset: int = Offset,
           scope: AdminScope = Depends(require('owners:view'))):
    return call(scope, 'SELECT organization.admin_owners(:s, :q, :l, :o)', s=status, q=q, l=limit_, o=offset)


@router.get('/owners/applications')
def applications(status: ApplicationStatus | None = None, q: str | None = Search, limit_: int = Limit, offset: int = Offset,
                 scope: AdminScope = Depends(require('owners:view'))):
    return call(scope, 'SELECT organization.admin_applications(:s, :q, :l, :o)', s=status, q=q, l=limit_, o=offset)


@router.get('/owners/applications/{application_id}')
def application(application_id: uuid.UUID, scope: AdminScope = Depends(require('owners:view'))):
    return call(scope, 'SELECT organization.admin_application(:id)', 'Application not found', id=application_id)


@router.post('/owners/applications/{application_id}/decision')
def decide(application_id: uuid.UUID, body: Decision, scope: AdminScope = Depends(require('owners:verify'))):
    if body.platform_owned and body.decision != 'APPROVED':
        raise HTTPException(422, 'Only an approval can mark the owner as PitchGo-owned.')
    with _tx(scope) as c:  # one transaction: the approval and the flag succeed or fail together
        result = c.execute(text('SELECT organization.admin_application_decide(:id, :d, :r)'),
                           dict(id=application_id, d=body.decision, r=body.reason)).scalar_one()
        if body.platform_owned:
            c.execute(text('SELECT organization.admin_owner_platform(:o, true, :r)'),
                      dict(o=uuid.UUID(result['ownerId']), r=body.reason))
            result = {**result, 'platformOwned': True}
    return result


@router.put('/owners/{owner_id}/platform')
def set_platform(owner_id: uuid.UUID, body: PlatformFlag, scope: AdminScope = Depends(require('owners:verify'))):
    return call(scope, 'SELECT organization.admin_owner_platform(:o, :p, :r)', o=owner_id, p=body.platform_owned, r=body.reason)


@router.get('/owners/payout-accounts')
def payout_accounts(status: str | None = Query(default=None, max_length=30), limit_: int = Limit, offset: int = Offset,
                    scope: AdminScope = Depends(require('owners:verify'))):
    return call(scope, 'SELECT organization.admin_payout_accounts(:s, :l, :o)', s=status, l=limit_, o=offset)


@router.get('/owners/{owner_id}')
def owner(owner_id: uuid.UUID, scope: AdminScope = Depends(require('owners:view'))):
    return call(scope, 'SELECT organization.admin_owner(:id)', 'Owner not found', id=owner_id)


# ---------- grounds ----------

GroundView = Literal['ALL', 'PENDING', 'INACTIVE', 'IMAGES']
Verification = Literal['PENDING', 'APPROVED', 'REJECTED', 'UNREVIEWED']


class GroundDecision(BaseModel):
    decision: Literal['APPROVED', 'REJECTED']
    reason: str | None = Reason


class ActiveChange(BaseModel):
    active: bool
    reason: str | None = Reason


class ImageRemoval(BaseModel):
    label: str = Field(min_length=1, max_length=200)
    reason: str | None = Reason


class Facilities(BaseModel):
    labels: list[str] = Field(max_length=20)


class AreaName(BaseModel):
    name: str = Field(min_length=1, max_length=80)


class DayHours(BaseModel):
    weekday: int = Field(ge=0, le=6)
    closed: bool = False
    opens: int | None = Field(default=None, ge=0, le=23)
    closes: int | None = Field(default=None, ge=1, le=24)


class Hours(BaseModel):
    hours: list[DayHours] = Field(min_length=1, max_length=7)


class Closure(BaseModel):
    starts_at: datetime = Field(alias='startsAt')
    ends_at: datetime = Field(alias='endsAt')
    reason: str = Field(min_length=3, max_length=300)


@router.get('/grounds')
def grounds(view: GroundView = 'ALL', q: str | None = Search, verification: Verification | None = None,
            limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('grounds:view'))):
    return call(scope, 'SELECT organization.admin_grounds(:v, :q, :ver, :l, :o)', v=view, q=q, ver=verification, l=limit_, o=offset)


@router.get('/grounds/pricing')
def pricing(flag: Literal['ALL', 'OUTLIERS'] = 'ALL', q: str | None = Search, limit_: int = Limit, offset: int = Offset,
            scope: AdminScope = Depends(require('grounds:verify'))):
    return call(scope, 'SELECT organization.admin_pricing(:f, :q, :l, :o)', f=flag, q=q, l=limit_, o=offset)


@router.get('/grounds/closures')
def closures(view: Literal['UPCOMING', 'PAST', 'RELEASED', 'ALL'] = 'UPCOMING', ground: uuid.UUID | None = None,
             limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_closures(:v, :g, :l, :o)', v=view, g=ground, l=limit_, o=offset)


@router.post('/grounds/closures/{block_id}/release')
def release_closure(block_id: uuid.UUID, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_closure_release(:id)', id=block_id)


@router.get('/grounds/{ground_id}')
def ground(ground_id: uuid.UUID, scope: AdminScope = Depends(require('grounds:view'))):
    return call(scope, 'SELECT organization.admin_ground(:id)', 'Ground not found', id=ground_id)


@router.get('/grounds/{ground_id}/calendar')
def calendar(ground_id: uuid.UUID, day: date, scope: AdminScope = Depends(require('grounds:view'))):
    return call(scope, 'SELECT organization.admin_ground_calendar(:id, :d)', id=ground_id, d=day)


@router.post('/grounds/{ground_id}/verification')
def verify_ground(ground_id: uuid.UUID, body: GroundDecision, scope: AdminScope = Depends(require('grounds:verify'))):
    return call(scope, 'SELECT organization.admin_ground_verify(:id, :d, :r)', id=ground_id, d=body.decision, r=body.reason)


@router.post('/grounds/{ground_id}/active')
def set_active(ground_id: uuid.UUID, body: ActiveChange, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_ground_active(:id, :a, :r)', id=ground_id, a=body.active, r=body.reason)


@router.post('/grounds/{ground_id}/images/remove')
def remove_image(ground_id: uuid.UUID, body: ImageRemoval, scope: AdminScope = Depends(require('grounds:verify'))):
    return call(scope, 'SELECT organization.admin_ground_image_remove(:id, :l, :r)', id=ground_id, l=body.label, r=body.reason)


@router.put('/grounds/{ground_id}/facilities')
def set_facilities(ground_id: uuid.UUID, body: Facilities, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_ground_facilities(:id, :l)', id=ground_id, l=body.labels)


@router.put('/grounds/{ground_id}/areas/{area_id}')
def rename_area(ground_id: uuid.UUID, area_id: uuid.UUID, body: AreaName, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_area_rename(:g, :a, :n)', g=ground_id, a=area_id, n=body.name)


@router.put('/grounds/{ground_id}/hours')
def set_hours(ground_id: uuid.UUID, body: Hours, scope: AdminScope = Depends(require('grounds:manage'))):
    payload = [h.model_dump(exclude_none=True) for h in body.hours]
    return call(scope, 'SELECT organization.admin_ground_hours(:id, CAST(:h AS jsonb))', id=ground_id, h=json.dumps(payload))


@router.post('/grounds/{ground_id}/closures')
def create_closure(ground_id: uuid.UUID, body: Closure, scope: AdminScope = Depends(require('grounds:manage'))):
    return call(scope, 'SELECT organization.admin_closure_create(:id, :f, :t, :r)', id=ground_id, f=body.starts_at, t=body.ends_at, r=body.reason)
