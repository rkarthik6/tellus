"""Customer support from the app, and owner replies to ground complaints (migration 0042, CR-022, item 15).

operations.cx_* gateways act for the bound mobile session: customers see only requests they opened in the app, and
only the customer-visible thread (no internal notes or staff names). operations.owner_* gateways need an approved
organisation and cover GROUND_COMPLAINT requests about that organisation's grounds. Disputes record a request; they
never refund or move money.
"""
import uuid
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, ConfigDict, Field

from app.customer_reviews_api import call, ground_ref, with_ground
from app.user_api import current

router = APIRouter(prefix='/api/v1')


class NewRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    topic: Literal['BOOKING', 'PAYMENT', 'GROUND', 'ACCOUNT', 'OTHER']
    subject: str = Field(min_length=3, max_length=120)
    body: str = Field(min_length=10, max_length=4000)
    booking_id: uuid.UUID | None = None
    ground_id: str | None = Field(default=None, max_length=40)


class Reply(BaseModel):
    model_config = ConfigDict(extra='forbid')
    body: str = Field(min_length=1, max_length=4000)


def public(ticket: dict) -> dict:
    """Swap the database ground id for the catalogue id the app uses."""
    ground = ticket.get('ground')
    if ground:
        ticket = {**ticket, 'ground': {'id': with_ground({'groundId': ground['id']})['groundId'], 'name': ground['name']}}
    return ticket


@router.post('/support/requests', status_code=201)
def open_request(body: NewRequest, ctx=Depends(current)):
    org = ground = None
    if body.ground_id:
        org, ground = ground_ref(body.ground_id)
    return public(call(ctx, 'SELECT operations.cx_ticket_open(:t, :s, :b, :k, :o, :g)', t=body.topic, s=body.subject,
                       b=body.body, k=body.booking_id, o=org, g=ground))


@router.get('/support/requests')
def my_requests(ctx=Depends(current)):
    return [public(t) for t in call(ctx, 'SELECT operations.cx_tickets()')]


@router.get('/support/requests/{ticket_id}')
def my_request(ticket_id: uuid.UUID, ctx=Depends(current)):
    return public(call(ctx, 'SELECT operations.cx_ticket(:id)', id=ticket_id))


@router.post('/support/requests/{ticket_id}/messages')
def reply(ticket_id: uuid.UUID, body: Reply, ctx=Depends(current)):
    return public(call(ctx, 'SELECT operations.cx_ticket_reply(:id, :b)', id=ticket_id, b=body.body))


@router.get('/owner/complaints')
def owner_complaints(view: Literal['OPEN', 'DONE'] | None = None, limit: Annotated[int, Query(ge=1, le=50)] = 20,
                     offset: Annotated[int, Query(ge=0, le=100000)] = 0, ctx=Depends(current)):
    page = call(ctx, 'SELECT operations.owner_complaints(:v, :l, :o)', v=view, l=limit, o=offset)
    return {**page, 'items': [public(t) for t in page['items']]}


@router.post('/owner/complaints/{ticket_id}/messages')
def owner_reply(ticket_id: uuid.UUID, body: Reply, ctx=Depends(current)):
    return public(call(ctx, 'SELECT operations.owner_complaint_reply(:id, :b)', id=ticket_id, b=body.body))
