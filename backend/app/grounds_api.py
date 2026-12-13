"""Ground discovery: owner-approved live grounds (0047) plus the demo catalogue in tests; never a booking authority.
Live grounds have no GPS distance yet (distance_km is null): a distance filter excludes them, distance sorting puts them last."""
from datetime import date, timedelta
from typing import Literal, Annotated
from fastapi import APIRouter, Depends, HTTPException, Query
from app.user_api import current
from app.ground_catalogue import AREAS, CITIES, City, today, visible_catalogue
from app.home_api import selected
from app.customer_reviews_api import ratings_for
from app.ground_directory import demo_enabled
router = APIRouter(prefix='/api/v1')

@router.get('/grounds/filters')
def filters(city: City|None=None, ctx=Depends(current)):
    return dict(city=city or selected(ctx),cities=CITIES,areas=AREAS,development_only=True,distance_basis='synthetic city reference, not GPS')

@router.get('/grounds')
def grounds(city: City|None=None, area: str|None=None, q: Annotated[str,Query(max_length=100)]='', match_date: date|None=None, slot: Literal['ALL','MORNING','AFTERNOON','EVENING']='ALL', open_only: bool=False, ball: Literal['TENNIS','LEATHER']|None=None, min_price: Annotated[int,Query(ge=0,le=100000000)]=0,max_price: Annotated[int,Query(ge=0,le=100000000)]=100000000, distance: Annotated[float|None,Query(gt=0,le=100)]=None, opponent_needed: bool=False, sort: Literal['NAME','PRICE_ASC','PRICE_DESC','DISTANCE','AVAILABILITY']='NAME', page: Annotated[int,Query(ge=1,le=10000)]=1, page_size: Annotated[int,Query(ge=1,le=100)]=20, ctx=Depends(current)):
    city=city or selected(ctx)
    current_date=today(); day=match_date or current_date
    if day<current_date or day>current_date+timedelta(days=90) or min_price>max_price or (area and area not in AREAS): raise HTTPException(422,'Invalid filter range or area')
    items=[]
    for g in visible_catalogue(city, day, ball, ctx):
        count=g['sample_open_slots'] if slot=='ALL' else g['slots'][slot]
        if area and g['area']!=area or q.strip().casefold() not in ' '.join((g['name'],g['city'],g['area'])).casefold() or ball and ball not in g['ball_types'] or not min_price<=g['price_minor']<=max_price or distance is not None and (g['distance_km'] is None or g['distance_km']>distance) or opponent_needed and not g['opponent_needed'] or (open_only or slot!='ALL') and not count: continue
        items.append({**g,'matching_slots':count})
    keys={'NAME':lambda g:g['name'],'PRICE_ASC':lambda g:g['price_minor'],'PRICE_DESC':lambda g:-g['price_minor'],'DISTANCE':lambda g:(g['distance_km'] is None, g['distance_km'] or 0),'AVAILABILITY':lambda g:-g['matching_slots']}
    items.sort(key=lambda g:(keys[sort](g),g['id']))
    start=(page-1)*page_size
    shown=items[start:start+page_size]
    ratings=ratings_for(ctx,[g['id'] for g in shown])  # visible reviews only (0041); empty without PostgreSQL
    shown=[{**g,'rating':ratings.get(g['id'])} for g in shown]
    return dict(items=shown,total=len(items),page=page,page_size=page_size,has_more=start+page_size<len(items),city=city,match_date=day,development_only=demo_enabled(),distance_basis='synthetic city reference, not GPS')
