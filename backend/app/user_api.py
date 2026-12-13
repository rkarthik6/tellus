"""Customer identity and session endpoints. Never authorizes booking or finance.

Storage lives in app.identity_store (PostgreSQL in deployed environments, in-memory for unit
tests). `lock`, `users` and `sessions` are re-exported for the booking and owner simulators,
which still keep their own state in memory.
"""
import os, uuid
from typing import Literal
from pydantic import field_validator
from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from pydantic import BaseModel, Field, ConfigDict
from app.firebase_identity import VerifiedUid, admin_app, authenticate, phone_of
from app.identity_store import TTL, digest, lock, sessions, store, users  # noqa: F401  (re-exported)
from app.master_data import MatchFormat
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1')
bearer = HTTPBearer(auto_error=False)
session_limit = Depends(limit('session', 'PITCHGO_RATE_SESSION', '30/60'))
CUSTOMER_PERMISSIONS = ('profile:read', 'profile:write', 'devices:manage')
class SessionRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    firebase_id_token: str = Field(min_length=1,max_length=16384)
    installation_id: uuid.UUID
    platform: Literal['ANDROID','IOS']
    app_version: str = Field(min_length=1,max_length=40)
class ProfilePatch(BaseModel):
    model_config = ConfigDict(extra='forbid')
    display_name: str = Field(min_length=1,max_length=80)
    player_type: Literal['BATSMAN','BOWLER','ALL_ROUNDER','WICKET_KEEPER'] | None = None
    preferred_format: MatchFormat | None = None
    home_city: str | None = Field(default=None,max_length=100)

    @field_validator('home_city')
    @classmethod
    def clean_city(cls, value):
        if value is None: return value
        value=value.strip()
        if not value or any(ord(c)<32 for c in value): raise ValueError('Invalid city')
        return value

def identity(token):
    project = os.getenv('FIREBASE_PROJECT_ID')
    if not project: raise HTTPException(503,'Identity provider not configured')
    try:
        admin_app()
        who = authenticate(token,project)
        return VerifiedUid(who.uid, who.phone)
    except Exception:
        raise HTTPException(401,'Identity verification failed') from None

def enabled():
    if os.getenv('PITCHGO_LOCAL_AUTH') != '1': raise HTTPException(503,'Local identity store disabled')

def grant(uid, token, sid):
    return {'access_token':token,'token_type':'Bearer','expires_in':TTL,'session_id':sid,**{key: value for key, value in access_for(uid, digest(token)).items() if key != 'permissions'}}

def current(credentials: HTTPAuthorizationCredentials | None=Depends(bearer)):
    enabled()
    if not credentials or len(credentials.credentials)>128: raise HTTPException(401,'Invalid session')
    key=digest(credentials.credentials)
    s=store().resolve(key)
    if s is None: raise HTTPException(401,'Invalid session')
    return key,s


# ---------- helpers for other routers (no direct access to identity storage) ----------

def session_user_id(ctx) -> str:
    """The caller's user id, re-checking that the session and account are still active (401 if not)."""
    return store().user_id(*ctx)

def selected_city(ctx):
    return store().selected_city(*ctx)

def set_selected_city(ctx, city):
    store().set_selected_city(*ctx, city)


# ---------- endpoints ----------

@router.post('/auth/session')
def login(body:SessionRequest, _rl=session_limit):
    enabled(); uid=identity(body.firebase_id_token)
    token,sid=store().sign_in(uid,body.installation_id,body.platform,body.app_version,phone_of(uid))
    return grant(uid,token,sid)

@router.post('/auth/session/refresh')
def refresh(body:SessionRequest, ctx=Depends(current), _rl=session_limit):
    key,s=ctx; uid=identity(body.firebase_id_token)
    issued=store().refresh(key,s,uid,body.installation_id,body.platform,body.app_version,phone_of(uid))
    if issued is None: raise HTTPException(401,'Invalid refresh')
    return grant(uid,*issued)

@router.get('/users/me')
def me(ctx=Depends(current)):
    return store().profile(*ctx)

@router.patch('/users/me')
def patch(body:ProfilePatch,ctx=Depends(current)):
    name=body.display_name.strip()
    if not name or any(ord(c)<32 for c in name): raise HTTPException(422,'Invalid display name')
    return store().update_profile(*ctx,{**body.model_dump(exclude_unset=True),'display_name':name})

def access_for(uid, key=None):
    from app import owner_store
    from app.owner_api import applications, roles

    if owner_store.enabled():
        # Roles come from the database (organization membership, iam.user_roles), never the client.
        me = owner_store.PG.me(key)
        owner = 'OWNER' in me['roles']
        return {'roles': me['roles'], 'organizations': me['organizations'],
                'permissions': [*CUSTOMER_PERMISSIONS, *(['ground:manage'] if owner else [])]}
    with lock:
        active_roles = roles(uid)
        owner = 'OWNER' in active_roles
        return {
            'roles': active_roles,
            'organizations': [applications[uid]['id']] if owner else [],
            'permissions': [*CUSTOMER_PERMISSIONS, *(['ground:manage'] if owner else [])],
        }


@router.get('/auth/permissions')
def permissions(ctx=Depends(current)):
    return access_for(ctx[1]['uid'], ctx[0])

@router.get('/auth/sessions')
def list_sessions(ctx=Depends(current)):
    return store().list_sessions(*ctx)

@router.delete('/auth/sessions/{sid}',status_code=204)
def revoke(sid:uuid.UUID,ctx=Depends(current)):
    if not store().revoke_session(*ctx,sid): raise HTTPException(404,'Session not found')

@router.post('/auth/logout',status_code=204)
def logout(ctx=Depends(current)):
    from app.push_api import memory_logout
    memory_logout(ctx)
    store().logout(*ctx)

@router.post('/auth/logout-all',status_code=204)
def logout_all(ctx=Depends(current)):
    from app.push_api import memory_logout
    memory_logout(ctx, all_devices=True)
    store().logout_all(*ctx)


# Authorization is server-side; no role or organization is accepted from clients.
def require_permission(permission):
    def check(ctx=Depends(current)):
        if permission not in access_for(ctx[1]['uid'], ctx[0])['permissions']:
            raise HTTPException(403,'Permission denied')
        return ctx
    return check

@router.get('/auth/devices')
def devices(ctx=Depends(require_permission('devices:manage'))):
    return [{k:s[k] for k in ('installation_id','platform','app_version')} for s in store().list_sessions(*ctx)]

@router.delete('/auth/devices/{installation_id}',status_code=204)
def revoke_device(installation_id:uuid.UUID,ctx=Depends(require_permission('devices:manage'))):
    if not store().revoke_device(*ctx,installation_id): raise HTTPException(404,'Device not found')

@router.get('/owner/access')
def owner_access(ctx=Depends(require_permission('ground:manage'))):
    return {'authorized':True}


class DeletionRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    firebase_id_token: str = Field(min_length=1,max_length=16384)
    confirmation: Literal['DELETE']

@router.post('/users/me/deletion-request',status_code=202)
def request_deletion(body:DeletionRequest,ctx=Depends(current)):
    uid=identity(body.firebase_id_token)
    request_id=store().request_deletion(*ctx,uid)
    if request_id is None: raise HTTPException(401,'Invalid identity')
    return {'request_id':request_id,'status':'PENDING','grace_period_days':30,'development_only':True}

@router.get('/privacy/status')
def privacy_status(ctx=Depends(current)):
    return {'environment':'development','storage':{'postgres':'database','memory':'temporary memory'}[store().name],'policy_status':'PENDING_APPROVAL','deletion_available':'Deletion requests are completed after a 30-day grace period, during which you can cancel by signing in again. Booking and payment records are kept anonymously for the period the law requires.','export_available':store().name=='postgres'}
