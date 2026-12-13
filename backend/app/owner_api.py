"""Opt-in local owner workspace; isolated from customer catalogue and real funds.

Storage: PostgreSQL (app.owner_store, migration 0023) when PITCHGO_OWNER_STORE resolves to postgres;
otherwise the in-memory dicts below (unit tests and offline development)."""
from app import runtime_profile
import os, time, uuid, copy
from datetime import date, datetime
from zoneinfo import ZoneInfo
from typing import Literal
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator
from app import user_api as u
from app import owner_store as store
from app.master_data import BallType, MatchFormat
INDIA_TIME = ZoneInfo('Asia/Kolkata')

router=APIRouter(prefix='/api/v1/demo/owner')
applications={}; grounds={}; reservations={}; audit=[]; requests={}
class Model(BaseModel):
    model_config=ConfigDict(extra='forbid',str_strip_whitespace=True)
class Application(Model):
    request_id:uuid.UUID
    business_name:str=Field(min_length=2,max_length=100)
    contact_name:str=Field(min_length=2,max_length=80)
    phone:str=Field(pattern=r'^\+[1-9][0-9]{7,14}$')
    city:str=Field(min_length=2,max_length=80)
class Review(Model):
    request_id:uuid.UUID
    decision:Literal['APPROVED','REJECTED','SUSPENDED']
    reason:str=Field(min_length=3,max_length=300)
class Ground(Model):
    request_id:uuid.UUID
    name:str=Field(min_length=2,max_length=100)
    location:str=Field(min_length=2,max_length=200)
    facilities:list[str]=Field(max_length=20)
    areas:list[str]=Field(min_length=1,max_length=20)
    team_a_minor:int=Field(gt=0,le=10000000)
    team_b_minor:int=Field(gt=0,le=10000000)
    full_minor:int=Field(gt=0,le=20000000)
    opens:int=Field(ge=0,le=23)
    closes:int=Field(ge=1,le=24)
    active:bool=True
    formats: list[MatchFormat] = Field(default_factory=lambda: ['T10', 'T20'], min_length=1, max_length=4)
    image_labels: list[str] = Field(default_factory=list, max_length=10)
    # Accepted ball types (0047). Omitted: a new ground takes TENNIS and LEATHER, an edit keeps the current ones.
    ball_types: list[BallType] | None = Field(default=None, min_length=1, max_length=2)
    @model_validator(mode='after')
    def valid(self):
        if self.opens>=self.closes or len(set(self.areas))!=len(self.areas) or any(not x.strip() or len(x)>80 for x in self.areas+self.facilities): raise ValueError('Invalid hours or resources')
        if self.ball_types is not None and len(set(self.ball_types)) != len(self.ball_types):
            raise ValueError('Invalid ball types')
        if len(set(self.formats)) != len(self.formats) or any(not label.strip() or len(label) > 100 for label in self.image_labels):
            raise ValueError('Invalid formats or image metadata')
        return self
class Reservation(Model):
    request_id:uuid.UUID
    area:str=Field(min_length=1,max_length=80)
    day:date
    start:int=Field(ge=0,le=23)
    end:int=Field(ge=1,le=24)
    kind:Literal['MAINTENANCE','MANUAL']
    label:str=Field(min_length=1,max_length=100)
def enabled(): return runtime_profile.simulators_allowed() and os.getenv('PITCHGO_DEMO_OWNER')=='1'
def roles(uid):
    a=applications.get(uid)
    return ['CUSTOMER']+(['OWNER'] if enabled() and a and a['status']=='APPROVED' else [])+(['ADMIN'] if enabled() and uid in {value.strip() for value in os.getenv('PITCHGO_DEMO_ADMIN_UIDS','').split(',') if value.strip()} else [])
def actor(ctx,role=None):
    if not enabled(): raise HTTPException(503,'Owner simulator disabled')
    uid=ctx[1]['uid']
    u.session_user_id(ctx)  # 401 unless the session and account are still active
    if role and role not in roles(uid): raise HTTPException(403,'Permission denied')
    return uid
def pg(ctx):
    """PostgreSQL mode: the session key for the gateways (which authorise), or None in memory mode."""
    if not store.enabled(): return None
    if not enabled(): raise HTTPException(503,'Owner simulator disabled')
    return ctx[0]
def mutate(uid,op,body,fn):
    payload=body.model_dump(mode='json'); key=(uid,op,str(body.request_id))
    if key in requests:
        old,result=requests[key]
        if old!=payload: raise HTTPException(409,'Idempotency key reused')
        return copy.deepcopy(result)
    result=fn(); requests[key]=(payload,copy.deepcopy(result)); audit.append(dict(actor=uid,operation=op,at=time.time(),target=result.get('id'))); return copy.deepcopy(result)
def own_ground(uid,gid):
    g=grounds.get(gid)
    if not g or g['organization_id']!=applications[uid]['id']: raise HTTPException(404,'Ground not found')
    return g
@router.get('/me')
def me(ctx=Depends(u.current)):
    if (k:=pg(ctx)):
        r=store.PG.me(k); return dict(roles=r['roles'],application=r['application'],development_only=True)
    with u.lock:
        uid=actor(ctx); return dict(roles=roles(uid),application=copy.deepcopy(applications.get(uid)),development_only=True)
@router.post('/applications')
def apply(body:Application,ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.apply(k,body)
    with u.lock:
        uid=actor(ctx)
        def action():
            if uid in applications: raise HTTPException(409,'Application already exists')
            a=dict(id=str(uuid.uuid4()),status='PENDING',**body.model_dump(exclude={'request_id'})); applications[uid]=a; return a
        return mutate(uid,'apply',body,action)
@router.get('/admin/applications')
def queue(ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.applications(k)
    with u.lock:
        actor(ctx,'ADMIN'); return copy.deepcopy(list(applications.values()))
@router.post('/admin/applications/{aid}/review')
def review(aid:str,body:Review,ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.review(k,aid,body)
    with u.lock:
        uid=actor(ctx,'ADMIN')
        def action():
            target=next(((k,v) for k,v in applications.items() if v['id']==aid),None)
            if not target: raise HTTPException(404,'Application not found')
            k,a=target
            if k==uid: raise HTTPException(403,'Self approval forbidden')
            if (a['status'],body.decision) not in [('PENDING','APPROVED'),('PENDING','REJECTED'),('APPROVED','SUSPENDED')]: raise HTTPException(409,'Invalid transition')
            a.update(status=body.decision,reason=body.reason); return a
        return mutate(uid,'review:'+aid,body,action)
@router.get('/dashboard')
def dashboard(ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.dashboard(k)
    with u.lock:
        uid=actor(ctx,'OWNER'); org=applications[uid]['id']; gs=[g for g in grounds.values() if g['organization_id']==org]; ids={g['id'] for g in gs}; rs=[r for r in reservations.values() if r['ground_id'] in ids]; return copy.deepcopy(dict(organization_id=org,grounds=gs,reservations=rs,development_only=True))
@router.post('/grounds')
def create(body:Ground,ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.save_ground(k,None,body)
    with u.lock:
        uid=actor(ctx,'OWNER')
        def action():
            g=dict(id=str(uuid.uuid4()),organization_id=applications[uid]['id'],**body.model_dump(exclude={'request_id'})); grounds[g['id']]=g; return g
        return mutate(uid,'ground:create',body,action)
@router.patch('/grounds/{gid}')
def update(gid:str,body:Ground,ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.save_ground(k,gid,body)
    with u.lock:
        uid=actor(ctx,'OWNER'); g=own_ground(uid,gid)
        def action():
            now = datetime.now(INDIA_TIME)
            for r in reservations.values():
                reservation_day = date.fromisoformat(r['day'])
                ongoing = reservation_day > now.date() or (reservation_day == now.date() and r['end'] > now.hour)
                if ongoing and r['ground_id']==gid and (not body.active or r['area'] not in body.areas or r['start']<body.opens or r['end']>body.closes): raise HTTPException(409,'Existing reservation conflicts with change')
            g.update(body.model_dump(exclude={'request_id'})); return g
        return mutate(uid,'ground:update:'+gid,body,action)
@router.post('/grounds/{gid}/reservations')
def reserve(gid:str,body:Reservation,ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.reserve(k,gid,body)
    with u.lock:
        uid=actor(ctx,'OWNER'); g=own_ground(uid,gid)
        def action():
            now = datetime.now(INDIA_TIME)
            start = datetime.combine(body.day, datetime.min.time(), INDIA_TIME).replace(hour=body.start)
            if not g['active'] or body.area not in g['areas'] or start <= now or not g['opens']<=body.start<body.end<=g['closes']: raise HTTPException(422,'Invalid reservation')
            for r in reservations.values():
                if r['ground_id']==gid and r['area']==body.area and r['day']==body.day.isoformat() and body.start<r['end'] and r['start']<body.end: raise HTTPException(409,'Overlapping reservation')
            r=dict(id=str(uuid.uuid4()),ground_id=gid,**body.model_dump(mode='json',exclude={'request_id'})); reservations[r['id']]=r; return r
        return mutate(uid,'reserve:'+gid,body,action)
@router.get('/admin/audit')
def audits(ctx=Depends(u.current)):
    if (k:=pg(ctx)): return store.PG.audit(k)
    with u.lock:
        actor(ctx,'ADMIN'); return copy.deepcopy(audit)
