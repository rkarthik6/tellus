"""Customer reviews, ratings and favourites (migration 0041, CR-020, item 13).

The engagement.cx_* / owner_* gateways resolve the caller from the bound mobile session and enforce every rule
(own completed booking, one review per booking, 1-5 rating, 5-500 characters, hidden reviews excluded). This module
validates shapes, maps catalogue ground ids (demo-<city>-<n>) to database ids and maps SQLSTATEs to HTTP.

Needs the PostgreSQL identity and booking stores (PITCHGO_IDENTITY_STORE=postgres, PITCHGO_BOOKING_STORE=postgres);
otherwise 503, because the in-memory simulators keep no reviews.
"""
import json
import uuid
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query, Response
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app import booking_store
from app.booking_store import GROUNDS, demo_uuid
from app.user_api import current

router = APIRouter(prefix='/api/v1')
GROUND_BY_ID = {demo_uuid('ground', g): g for g in GROUNDS}
_ERRORS = {'42501': 403, 'P0002': 404, '55000': 409, '23505': 409, '22023': 422}


class ReviewBody(BaseModel):
    model_config = ConfigDict(extra='forbid')
    rating: int = Field(ge=1, le=5)
    body: str = Field(min_length=5, max_length=500)


class ResponseBody(BaseModel):
    model_config = ConfigDict(extra='forbid')
    body: str = Field(min_length=2, max_length=500)


def ground_ref(ground_id: str) -> tuple[uuid.UUID, uuid.UUID]:
    """(organization id, ground id) of a catalogue ground: a demo id or a live owner ground (0047)."""
    from app.ground_directory import ref
    found = ref(ground_id)
    if found is None:
        raise HTTPException(404, 'Ground not found')
    return found[0], found[1]


def catalogue_id(ground_uuid) -> str | None:
    """The id the app uses: demo-<city>-<n> for demo grounds, otherwise the ground UUID itself."""
    if not ground_uuid:
        return None
    value = uuid.UUID(str(ground_uuid))
    return GROUND_BY_ID.get(value) or str(value)


def _rejected(exc: DBAPIError) -> HTTPException:
    state = getattr(exc.orig, 'sqlstate', None)
    message = getattr(getattr(exc.orig, 'diag', None), 'message_primary', None) or ''
    if state not in _ERRORS:
        raise exc
    if state == '42501' and message in ('actor required', 'inactive actor'):
        return HTTPException(401, 'Invalid session')
    if state == '23505':
        message = 'Conflict'
    return HTTPException(_ERRORS[state], message or 'Request rejected')


def call(ctx, sql: str, **params):
    if not booking_store.enabled():
        raise HTTPException(503, "This feature needs the PostgreSQL booking store")
    from app.identity_store import POSTGRES
    try:
        with POSTGRES.bound(ctx[0]) as (c, _):
            value = c.execute(text(sql), params).scalar_one()
    except DBAPIError as exc:
        raise _rejected(exc) from None
    return json.loads(value) if isinstance(value, str) else value


def with_ground(item: dict) -> dict:
    """Replace the database ground id with the catalogue id the app uses."""
    if item and 'groundId' in item:
        item = {**item, 'groundId': catalogue_id(item['groundId'])}
    return item


def ratings_for(ctx, ground_ids: list[str]) -> dict[str, dict]:
    """{catalogue ground id: {'average': float|None, 'reviews': int}}; empty when reviews are unavailable."""
    if not ground_ids or not booking_store.enabled():
        return {}
    from app.ground_directory import ref
    refs = [r for g in ground_ids if (r := ref(g, fresh=False)) is not None]
    if not refs:
        return {}
    try:
        rows = call(ctx, 'SELECT engagement.cx_ground_ratings(CAST(:o AS uuid[]), CAST(:g AS uuid[]))',
                    o=[str(r[0]) for r in refs], g=[str(r[1]) for r in refs])
    except HTTPException:
        return {}
    return {catalogue_id(r['groundId']): {'average': float(r['average']) if r['average'] is not None else None,
                                          'reviews': r['reviews']} for r in rows}


# ---------- favourites ----------

@router.get('/favourites')
def favourites(ctx=Depends(current)):
    return [with_ground(f) for f in call(ctx, 'SELECT engagement.cx_favourites()') if catalogue_id(f['groundId'])]


@router.put('/favourites/{ground_id}')
def add_favourite(ground_id: str, ctx=Depends(current)):
    o, g = ground_ref(ground_id)
    return with_ground(call(ctx, 'SELECT engagement.cx_favourite_set(:o, :g, true)', o=o, g=g))


@router.delete('/favourites/{ground_id}', status_code=204)
def remove_favourite(ground_id: str, ctx=Depends(current)):
    o, g = ground_ref(ground_id)
    call(ctx, 'SELECT engagement.cx_favourite_set(:o, :g, false)', o=o, g=g)
    return Response(status_code=204)


# ---------- reviews ----------

@router.get('/reviews/reviewable')
def reviewable(ctx=Depends(current)):
    out = []
    for b in call(ctx, 'SELECT engagement.cx_reviewable()'):
        out.append({**with_ground(b), 'review': with_ground(b['review']) if b.get('review') else None})
    return out


@router.put('/bookings/{booking_id}/review')
def submit_review(booking_id: uuid.UUID, body: ReviewBody, ctx=Depends(current)):
    return with_ground(call(ctx, 'SELECT engagement.cx_review_submit(:b, :r, :t)', b=booking_id, r=body.rating, t=body.body))


@router.get('/grounds/{ground_id}/reviews')
def ground_reviews(ground_id: str, limit: Annotated[int, Query(ge=1, le=50)] = 20,
                   offset: Annotated[int, Query(ge=0, le=100000)] = 0, ctx=Depends(current)):
    o, g = ground_ref(ground_id)
    page = call(ctx, 'SELECT engagement.cx_ground_reviews(:o, :g, :l, :f)', o=o, g=g, l=limit, f=offset)
    return {**page, 'groundId': ground_id, 'items': [with_ground(i) for i in page['items']]}


# ---------- owner responses ----------

@router.get('/owner/reviews')
def owner_reviews(limit: Annotated[int, Query(ge=1, le=50)] = 20, offset: Annotated[int, Query(ge=0, le=100000)] = 0,
                  ctx=Depends(current)):
    page = call(ctx, 'SELECT engagement.owner_reviews(:l, :f)', l=limit, f=offset)
    return {**page, 'items': [with_ground(i) for i in page['items']]}


@router.put('/owner/reviews/{review_id}/response')
def respond(review_id: uuid.UUID, body: ResponseBody, ctx=Depends(current)):
    return with_ground(call(ctx, 'SELECT engagement.owner_review_respond(:r, :t)', r=review_id, t=body.body))
