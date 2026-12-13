from datetime import date, timedelta
from typing import Literal, get_args
from fastapi import APIRouter, Depends, HTTPException
from app.user_api import current
from app.customer_reviews_api import ratings_for
from app.ground_catalogue import CITIES, ground_by_id, session_indexes, today, visible_catalogue
from app.master_data import FACILITY_TYPES, BallType, DemoFormat
router=APIRouter(prefix='/api/v1/grounds')
def find(ground_id, day, source=None):
    """A catalogue ground by id: raw (with live session indexes), or as `source` lists it. 404 if unknown."""
    if source is None:
        g = ground_by_id(ground_id, day)
        if g is None: raise HTTPException(404,'Ground not found')
        return g
    for city in CITIES:
        for g in source(city,day):
            if g['id']==ground_id: return g
    raise HTTPException(404,'Ground not found')
@router.get('/{ground_id}')
def detail(ground_id: str, ctx=Depends(current)):
    raw = find(ground_id, today())
    g = find(ground_id, today(), lambda city, day: visible_catalogue(city, day, ctx=ctx) if city == raw['city'] else ())
    rating = ratings_for(ctx, [ground_id]).get(ground_id)
    if raw.get('live'):
        # Owner-approved ground (0047). Pictures stay illustrations until ground photos are supported.
        formats = [f for f in get_args(DemoFormat) if f in raw['formats']]
        return {**g, 'rating': rating, 'description': raw['location'] or raw['name'], 'facilities': raw['facilities'],
                'playing_areas': [{'id': 'pitch-1', 'name': raw['area_name'] or 'Main pitch'}], 'formats': formats,
                'gallery': ['field', 'pitch', 'pavilion'], 'development_only': False}
    return {**g,'rating':rating,'description':'Fictional cricket venue for development','facilities':list(FACILITY_TYPES.values()),'playing_areas':[{'id':'pitch-1','name':'Main pitch'}],'formats':list(get_args(DemoFormat)),'gallery':['field','pitch','pavilion'],'development_only':True}

def sample_availability(ground_id: str, match_date: date, area: Literal['pitch-1']='pitch-1', ball: BallType='TENNIS', format: DemoFormat='T20'):
    current_date = today()
    if not current_date<=match_date<=current_date+timedelta(days=90): raise HTTPException(422,'Date outside search horizon')
    g=find(ground_id,match_date)
    if ball not in g['ball_types']: raise HTTPException(422,'Unsupported ball')
    if g.get('live') and format not in g['formats']: raise HTTPException(422,'Unsupported format')
    sessions=[]
    for period,base in [('MORNING',6),('AFTERNOON',12),('EVENING',18)]:
        for i in session_indexes(g, period):
            # Four non-overlapping 90-minute illustrative sessions per period.
            start=base*60+i*90; end=start+90
            # Full-ground bookings only (2026-12-03): team_a/team_b stay in the contract but are never offered.
            price=g['price_minor']; half=(price+1)//2
            sessions.append(dict(id=f'{ground_id}:{match_date}:{period}:{i}',period=period,start=f'{start//60:02}:{start%60:02}',end=f'{end//60:02}:{end%60:02}',team_a=False,team_b=False,full_ground=True,price_minor={'TEAM_A':half,'TEAM_B':price-half,'FULL':price}))
    return dict(ground_id=ground_id,match_date=match_date,area=area,ball=ball,format=format,timezone='Asia/Kolkata',currency='INR',sessions=sessions,development_only=not g.get('live'),booking_enabled=False)

@router.get('/{ground_id}/availability')
def availability(
    ground_id: str, match_date: date, area: Literal['pitch-1'] = 'pitch-1',
    ball: BallType = 'TENNIS', format: DemoFormat = 'T20',
    ctx=Depends(current),
):
    from app import booking_api as booking
    from app.user_api import lock

    from app import booking_store as store

    data = sample_availability(ground_id, match_date, area, ball, format)
    if booking.enabled() and store.enabled():
        taken = store.PG.occupancy(ctx, [ground_id], match_date)
        for session in data['sessions']:
            start, end = store.period_of(ground_id, session['id'])
            for side, flag in [('TEAM_A', 'team_a'), ('TEAM_B', 'team_b'), ('FULL', 'full_ground')]:
                session[flag] = session[flag] and store.bookable(start, end) and store.side_open(
                    taken.get(session['id'], []), side, ball, format)
    elif booking.enabled():
        with lock:
            booking.expire()
            for session in data['sessions']:
                for side, flag in [('TEAM_A', 'team_a'), ('TEAM_B', 'team_b'), ('FULL', 'full_ground')]:
                    selection = dict(session_id=session['id'], side=side, ball=ball, format=format)
                    session[flag] = session[flag] and not booking.conflicts(selection)
    return data
