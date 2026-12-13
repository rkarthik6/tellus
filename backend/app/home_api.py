"""Authenticated development catalogue; never represents live inventory."""
import time
from app.ground_catalogue import CITIES, City, today, visible_catalogue
from app.master_data import DEFAULT_CITY
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict
from app.user_api import current, selected_city, set_selected_city

router = APIRouter(prefix='/api/v1')
class CitySelection(BaseModel):
    model_config = ConfigDict(extra='forbid')
    city: City

def selected(ctx):
    return selected_city(ctx) or DEFAULT_CITY

@router.get('/cities')
def cities(ctx=Depends(current)):
    return {'cities': CITIES, 'selected_city': selected(ctx)}

@router.patch('/users/me/selected-city')
def select_city(body: CitySelection, ctx=Depends(current)):
    set_selected_city(ctx, body.city)
    return {'selected_city':body.city}

def with_ratings(ctx, grounds):
    from app.customer_reviews_api import ratings_for  # visible reviews only (0041); empty without PostgreSQL
    ratings = ratings_for(ctx, [g['id'] for g in grounds])
    return [{**g, 'rating': ratings.get(g['id'])} for g in grounds]

@router.get('/home')
def home(city: City | None = None, ctx=Depends(current)):
    city = city or selected(ctx)
    return {'development_only':True,'city':city,
        'banners':[{'id':'leather','title':'Ready to play?','subtitle':'Explore leather-ball cricket','ball_type':'LEATHER'}, {'id':'tennis','title':'Make every over count','subtitle':'Explore tennis-ball cricket','ball_type':'TENNIS'}],
        'featured_grounds': with_ratings(ctx, visible_catalogue(city, today(), ctx=ctx)[:2]),
        'services':[{'id':i,'title':t,'status':'COMING_SOON'} for i,t in [('tournaments','Cricket tournaments'),('nets','Practice nets'),('equipment','Bat & glove services')]]}


@router.get('/owner/onboarding-info')
def onboarding(ctx=Depends(current)):
    return {'title':'List your cricket ground','required_fields':['name','phone','ground_name','ground_location'],'status':'NOT_OPEN','development_only':True}
