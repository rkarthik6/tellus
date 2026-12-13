"""Single-process simulator; no database or payment provider writes."""
from app import runtime_profile
import time, uuid, os
from datetime import date, datetime
from zoneinfo import ZoneInfo
from typing import Literal
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict, Field
from app import booking_store as store
from app import user_api as u
from app.details_api import sample_availability
from app.master_data import BallType, DemoFormat
router=APIRouter(prefix='/api/v1/demo/bookings')
quotes={}; holds={}; requests={}
class Selection(BaseModel):
    model_config=ConfigDict(extra='forbid',str_strip_whitespace=True)
    ground_id:str=Field(max_length=80)
    match_date:date
    area:Literal['pitch-1']
    ball:BallType
    format:DemoFormat
    session_id:str=Field(max_length=160)
    side:Literal['TEAM_A','TEAM_B','FULL']
    team_name:str=Field(min_length=1,max_length=80)
class HoldRequest(BaseModel):
    model_config=ConfigDict(extra='forbid')
    quote_id:uuid.UUID
    request_id:uuid.UUID
    accept_policy:Literal[True]
class Payment(BaseModel):
    model_config=ConfigDict(extra='forbid')
    request_id:uuid.UUID
    outcome:Literal['SUCCESS','FAILURE']
def enabled():
    return runtime_profile.simulators_allowed() and os.getenv('PITCHGO_DEMO_BOOKING') == '1'

def actor(ctx):
    if not enabled(): raise HTTPException(503,'Simulator disabled')
    return u.session_user_id(ctx)  # 401 unless the session and account are still active
def expire():
    for h in holds.values():
        if h['status']=='HELD' and h['expires_at']<=time.time(): h['status']='EXPIRED'
def own(store,key,uid):
    v=store.get(str(key))
    if not v or v['owner']!=uid: raise HTTPException(404,'Not found')
    return v
def public(v): return {k:x for k,x in v.items() if k!='owner'}
def replay(uid,operation,key,body):
    old=requests.get((uid,operation,str(key)))  # nosec B113 (local dict, not the HTTP library)
    if old:
        if old[0]!=body: raise HTTPException(409,'Idempotency key reused')
        return old[1]
def save(uid,operation,key,body,result):
    requests[(uid,operation,str(key))]=(body,result.copy()); return result
def conflicts(selection, ignore_id=None):
    for hold in holds.values():
        if hold['id'] == ignore_id or hold['status'] not in ('HELD', 'CONFIRMED'):
            continue
        other = hold['selection']
        if other['session_id'] != selection['session_id']:
            continue
        if (
            other['side'] == selection['side']
            or 'FULL' in (other['side'], selection['side'])
            or other['ball'] != selection['ball']
            or other['format'] != selection['format']
        ):
            return True
    return False

def priced_session(body):
    data = sample_availability(body.ground_id, body.match_date, body.area, body.ball, body.format)
    session = next((item for item in data['sessions'] if item['id'] == body.session_id), None)
    side_flag = {'TEAM_A': 'team_a', 'TEAM_B': 'team_b', 'FULL': 'full_ground'}[body.side]
    if not session or not session[side_flag]:
        raise HTTPException(409, 'Session unavailable')
    start = datetime.fromisoformat(f'{body.match_date}T{session["start"]}').replace(tzinfo=ZoneInfo('Asia/Kolkata')).timestamp()
    if start <= time.time():
        raise HTTPException(409, 'Session already started')
    return session, start

@router.post('/quotes')
def quote(body:Selection,ctx=Depends(u.current)):
    if body.side != 'FULL':
        raise HTTPException(422, 'Only full-ground bookings are available')
    if store.enabled():
        actor(ctx); s, start = priced_session(body); return store.PG.quote(ctx, body, s, start)
    with u.lock:
        uid=actor(ctx)
        s, start = priced_session(body)
        price=s['price_minor'][body.side]; key=str(uuid.uuid4())
        q=dict(id=key,owner=uid,selection=body.model_dump(mode='json'),start=s['start'],end=s['end'],starts_at=start,expires_at=min(start,time.time()+300),price_minor=price,tax_minor=0,total_minor=price,currency='INR',policy='Demo only: no money collected; no real refund entitlement.',development_only=True)
        quotes[key]=q; return public(q)
@router.post('/holds')
def hold(body:HoldRequest,ctx=Depends(u.current)):
    if store.enabled():
        actor(ctx); return store.PG.hold(ctx, body.quote_id)  # idempotent per quote in the database
    with u.lock:
        uid=actor(ctx); expire(); payload=body.model_dump(mode='json'); old=replay(uid,'hold',body.request_id,payload)
        if old is not None:return old
        q=own(quotes,body.quote_id,uid)
        if q.get('reschedule_for'): raise HTTPException(409, 'Use the reschedule endpoint')
        if q['expires_at']<=time.time():raise HTTPException(409,'Quote expired')
        if any(h['quote_id']==q['id'] for h in holds.values()):raise HTTPException(409,'Quote already used')
        if sum(h['owner']==uid and h['status']=='HELD' for h in holds.values())>=2:raise HTTPException(409,'Hold limit')
        s=q['selection']
        if conflicts(s): raise HTTPException(409, 'Conflicting reservation')
        key=str(uuid.uuid4()); h=dict(id=key,owner=uid,quote_id=q['id'],selection=s,status='HELD',expires_at=min(q['starts_at'],time.time()+600),total_minor=q['total_minor'],currency='INR',development_only=True,booking_reference=None)
        holds[key]=h; return save(uid,'hold',body.request_id,payload,public(h))
@router.get('/holds/{hold_id}')
def status(hold_id:uuid.UUID,ctx=Depends(u.current)):
    if store.enabled():
        actor(ctx); return store.PG.get(ctx, hold_id)
    with u.lock:
        uid=actor(ctx);expire();return public(own(holds,hold_id,uid))
@router.post('/holds/{hold_id}/simulate-payment')
def pay(hold_id:uuid.UUID,body:Payment,ctx=Depends(u.current)):
    if store.enabled():
        actor(ctx); return store.PG.simulate_payment(ctx, hold_id, body.request_id, body.outcome)
    with u.lock:
        uid=actor(ctx);expire();h=own(holds,hold_id,uid); payload=body.model_dump(mode='json'); op='pay:'+str(hold_id);old=replay(uid,op,body.request_id,payload)
        if old is not None:return old
        if h['status']!='HELD':raise HTTPException(409,'Hold not active')
        if body.outcome=='SUCCESS': mark_paid(h)
        else: h['status']='PAYMENT_FAILED'
        return save(uid,op,body.request_id,payload,public(h))
def mark_paid(h,provider='simulated',payment_id=None):
    # Single confirmation path for the simulator and the Razorpay sandbox; caller holds u.lock.
    h['status']='CONFIRMED'
    h['booking_reference']='DEMO-'+h['id']
    h['revision'] = 0
    h['payment_provider'] = provider
    h['payment_id'] = payment_id
    h['transactions'] = [{
        'id': str(uuid.uuid4()), 'kind': 'PAYMENT', 'amount_minor': h['total_minor'],
        'created_at': time.time(),
    }]


HoldNotPayable = store.HoldNotPayable


def confirm_paid(hold_id, provider, provider_payment_id, amount_minor, *, owner=None, provider_order_id=None):
    """Confirm a hold after a captured payment. Idempotent on (provider, provider_payment_id):
    a replay returns the hold unchanged. Raises HoldNotPayable (409) when the caller must refund
    (hold expired/released, already paid by another payment, amount differs) and 404 for an
    unknown hold. Returns the public hold dict.

    Database store: `owner` (the hold owner's user id, from server-side state such as the
    checkout token, never from the client) and `provider_order_id` are required; the capture
    runs as that user through finance.tx_create_payment_order + tx_record_capture."""
    if store.enabled():
        if not owner or not provider_order_id:
            raise ValueError('owner and provider_order_id are required with the database store')
        from app.identity_store import POSTGRES
        with POSTGRES.bound_user(owner) as c:
            return store.PG.capture(c, hold_id, provider, provider_order_id, provider_payment_id, amount_minor)
    with u.lock:
        expire()
        h = holds.get(str(hold_id))
        if not h:
            raise HTTPException(404, 'Not found')
        if h['status'] == 'CONFIRMED' and (h.get('payment_provider'), h.get('payment_id')) == (provider, provider_payment_id):
            return public(h)
        if h['status'] != 'HELD':
            raise HoldNotPayable(h['status'])
        if amount_minor != h['total_minor']:
            raise HoldNotPayable('amount mismatch')
        mark_paid(h, provider=provider, payment_id=provider_payment_id)
        return public(h)

