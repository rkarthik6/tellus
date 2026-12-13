"""Admin web phase 12, security and administration (ADM-099 to ADM-108). See backend/database/admin_security.sql.

Reads need security:view (audit log: audit:view; invitations: admins:manage).
Writes: suspend, reactivate and revoke a session need security:manage; roles and invitations need
admins:manage. Nobody changes their own account here, and the last active super admin is protected.
"""
import uuid
from datetime import date
from typing import Literal

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, ConfigDict, Field

from app.admin_access import AdminScope, require
from app.admin_partner_api import Limit, Offset, Search, call
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin/security', tags=['admin security'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

AdminRole = Literal['SUPER_ADMIN', 'OPERATIONS_ADMIN', 'VERIFICATION_ADMIN', 'FINANCE_ADMIN', 'SUPPORT_ADMIN',
                    'MARKETING_ADMIN', 'SECURITY_ADMIN', 'AUDITOR']
AccountStatus = Literal['ACTIVE', 'INACTIVE', 'SUSPENDED', 'DELETED']
InvitationStatus = Literal['PENDING', 'ACCEPTED', 'EXPIRED', 'REVOKED']
LoginOutcome = Literal['PASSWORD_OK', 'PASSWORD_FAILED', 'LOCKED', 'MFA_FAILED', 'SUCCESS', 'NOT_ADMIN']


class StatusChange(BaseModel):
    model_config = ConfigDict(extra='forbid')
    status: Literal['ACTIVE', 'SUSPENDED']
    reason: str = Field(min_length=3, max_length=300)


class RoleChange(BaseModel):
    model_config = ConfigDict(extra='forbid')
    roles: list[AdminRole] = Field(min_length=1, max_length=8)


class Invitation(BaseModel):
    model_config = ConfigDict(extra='forbid', populate_by_name=True)
    email: str = Field(min_length=3, max_length=254)
    display_name: str = Field(min_length=2, max_length=80, alias='displayName')
    roles: list[AdminRole] = Field(min_length=1, max_length=8)
    expires_in_days: int = Field(default=7, ge=1, le=14, alias='expiresInDays')


# ---------- admins, roles, invitations ----------

@router.get('/admins')
def admins(q: str | None = Search, status: AccountStatus | None = None, limit_: int = Limit, offset: int = Offset,
           scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_admins(:q, :s, :l, :o)', q=q, s=status, l=limit_, o=offset)


@router.get('/admins/{admin_id}')
def admin(admin_id: uuid.UUID, scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_admin(:id)', id=admin_id)


@router.put('/admins/{admin_id}/status')
def set_status(admin_id: uuid.UUID, body: StatusChange, scope: AdminScope = Depends(require('security:manage'))):
    return call(scope, 'SELECT operations.security_admin_status(:id, :s, :r)', id=admin_id, s=body.status, r=body.reason)


@router.put('/admins/{admin_id}/roles')
def set_roles(admin_id: uuid.UUID, body: RoleChange, scope: AdminScope = Depends(require('admins:manage'))):
    return call(scope, 'SELECT operations.security_admin_roles(:id, CAST(:r AS text[]))', id=admin_id, r=list(body.roles))


@router.get('/roles')
def roles(scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_roles()')


@router.get('/invitations')
def invitations(status: InvitationStatus | None = None, limit_: int = Limit, offset: int = Offset,
                scope: AdminScope = Depends(require('admins:manage'))):
    return call(scope, 'SELECT operations.admin_sec_invitations(:s, :l, :o)', s=status, l=limit_, o=offset)


@router.post('/invitations', status_code=201)
def invite(body: Invitation, scope: AdminScope = Depends(require('admins:manage'))):
    return call(scope, 'SELECT operations.security_invite(:e, :n, CAST(:r AS text[]), :d)',
                e=body.email, n=body.display_name, r=list(body.roles), d=body.expires_in_days)


@router.post('/invitations/{invitation_id}/revoke')
def revoke_invitation(invitation_id: uuid.UUID, scope: AdminScope = Depends(require('admins:manage'))):
    return call(scope, 'SELECT operations.security_invite_revoke(:id)', id=invitation_id)


# ---------- monitoring ----------

@router.get('/audit')
def audit(q: str | None = Search, actor: uuid.UUID | None = None,
          date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
          limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('audit:view'))):
    return call(scope, 'SELECT operations.admin_sec_audit(:q, :a, :f, :t, :l, :o)',
                q=q, a=actor, f=date_from, t=date_to, l=limit_, o=offset)


@router.get('/login-attempts')
def login_attempts(outcome: LoginOutcome | None = None,
                   date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
                   limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_logins(:s, :f, :t, :l, :o)', s=outcome, f=date_from, t=date_to, l=limit_, o=offset)


@router.get('/incidents')
def incidents(status: str | None = Query(default=None, max_length=30), scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_incidents(:s)', s=status)


@router.get('/sessions')
def sessions(limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_sessions(:l, :o)', l=limit_, o=offset)


@router.delete('/sessions/{session_id}')
def revoke_session(session_id: uuid.UUID, scope: AdminScope = Depends(require('security:manage'))):
    return call(scope, 'SELECT operations.security_session_revoke(:id)', id=session_id)


@router.get('/approval-workflows')
def workflows(scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_workflows()')


@router.get('/privacy')
def privacy(scope: AdminScope = Depends(require('security:view'))):
    return call(scope, 'SELECT operations.admin_sec_privacy()')
