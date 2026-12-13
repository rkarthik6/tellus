"""Admin web: marketing and content (ADM-075–082, migration 0037) and customer support (ADM-083–089, migration 0038).

Every endpoint calls one gateway in backend/database/admin_marketing.sql or admin_support_desk.sql. As in
app/admin_access.py, the permission named in `require` documents the endpoint; PostgreSQL makes the only check.
Nothing here reaches customers: the mobile app reads none of these tables, campaigns are drafts only, coupons
are not redeemable, push notifications are read-only, and payment disputes never trigger a refund.
"""
import uuid
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import AwareDatetime, BaseModel, Field

from app.admin_access import AdminScope, require
from app.admin_partner_api import Limit, Offset, Search, call
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin', tags=['admin marketing and support'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

M = '/marketing'


# ---------- promotions, banners and coupons (ADM-075, 077, 078) ----------

class NewPromotion(BaseModel):
    organization_id: uuid.UUID = Field(alias='organizationId')
    title: str = Field(min_length=1, max_length=80)
    kind: Literal['OFFER', 'BANNER']
    starts_at: AwareDatetime = Field(alias='startsAt')
    ends_at: AwareDatetime = Field(alias='endsAt')


class EndRequest(BaseModel):
    reason: str | None = Field(default=None, max_length=300)


class NewCoupon(BaseModel):
    promotion_id: uuid.UUID = Field(alias='promotionId')
    code: str = Field(min_length=1, max_length=20)
    discount_bps: int = Field(alias='discountBps')
    usage_limit: int = Field(alias='usageLimit')


@router.get(M + '/owners')
def marketing_owners(q: str | None = Search, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_owners(:q)', q=q)


@router.get(M + '/promotions')
def promotions(kind: Literal['OFFER', 'BANNER'] | None = None, state: Literal['SCHEDULED', 'LIVE', 'ENDED'] | None = None,
               limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_promotions(:k, :s, :l, :o)', k=kind, s=state, l=limit_, o=offset)


@router.post(M + '/promotions')
def create_promotion(body: NewPromotion, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_promotion_create(:org, :t, :k, :s, :e)',
                org=body.organization_id, t=body.title, k=body.kind, s=body.starts_at, e=body.ends_at)


@router.post(M + '/promotions/{promotion_id}/end')
def end_promotion(promotion_id: uuid.UUID, body: EndRequest, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_promotion_end(:id, :r)', id=promotion_id, r=body.reason)


@router.get(M + '/coupons')
def coupons(limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_coupons(:l, :o)', l=limit_, o=offset)


@router.post(M + '/coupons')
def create_coupon(body: NewCoupon, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_coupon_create(:p, :c, :d, :u)',
                p=body.promotion_id, c=body.code, d=body.discount_bps, u=body.usage_limit)


# ---------- announcements (shown on ADM-075) ----------

class NewAnnouncement(BaseModel):
    title: str = Field(min_length=1, max_length=80)
    body: str = Field(min_length=1, max_length=500)
    starts_at: AwareDatetime = Field(alias='startsAt')
    ends_at: AwareDatetime = Field(alias='endsAt')


@router.get(M + '/announcements')
def announcements(scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_announcements()')


@router.post(M + '/announcements')
def create_announcement(body: NewAnnouncement, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_announcement_create(:t, :b, :s, :e)', t=body.title, b=body.body, s=body.starts_at, e=body.ends_at)


@router.post(M + '/announcements/{announcement_id}/end')
def end_announcement(announcement_id: uuid.UUID, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_announcement_end(:id)', id=announcement_id)


# ---------- featured grounds (ADM-076) ----------

class NewFeatured(BaseModel):
    ground_id: uuid.UUID = Field(alias='groundId')
    position: int
    headline: str | None = Field(default=None, max_length=120)
    starts_at: AwareDatetime = Field(alias='startsAt')
    ends_at: AwareDatetime | None = Field(default=None, alias='endsAt')


class FeaturedChange(BaseModel):
    version: int
    position: int
    headline: str | None = Field(default=None, max_length=120)
    ends_at: AwareDatetime | None = Field(default=None, alias='endsAt')


class Versioned(BaseModel):
    version: int


@router.get(M + '/featured')
def featured(current: bool = True, scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_featured(:c)', c=current)


@router.post(M + '/featured')
def add_featured(body: NewFeatured, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_featured_save(NULL, NULL, :g, :p, :h, :s, :e)',
                g=body.ground_id, p=body.position, h=body.headline, s=body.starts_at, e=body.ends_at)


@router.put(M + '/featured/{entry_id}')
def change_featured(entry_id: uuid.UUID, body: FeaturedChange, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_featured_save(:id, :v, NULL, :p, :h, NULL, :e)',
                id=entry_id, v=body.version, p=body.position, h=body.headline, e=body.ends_at)


@router.post(M + '/featured/{entry_id}/end')
def end_featured(entry_id: uuid.UUID, body: Versioned, scope: AdminScope = Depends(require('marketing:manage'))):
    return call(scope, 'SELECT operations.mkt_featured_end(:id, :v)', id=entry_id, v=body.version)


# ---------- campaigns (ADM-079): drafts only ----------

class Campaign(BaseModel):
    version: int | None = None
    name: str = Field(min_length=1, max_length=80)
    channel: Literal['PUSH', 'EMAIL', 'SMS', 'WHATSAPP']
    audience: Literal['ALL_CUSTOMERS', 'RECENT_BOOKERS', 'LAPSED_CUSTOMERS', 'CITY']
    city_id: uuid.UUID | None = Field(default=None, alias='cityId')
    title: str = Field(min_length=1, max_length=80)
    body: str = Field(min_length=1, max_length=1000)
    planned_for: AwareDatetime | None = Field(default=None, alias='plannedFor')
    status: Literal['DRAFT', 'ARCHIVED'] = 'DRAFT'


def _campaign(scope: AdminScope, campaign_id: uuid.UUID | None, body: Campaign):
    return call(scope, 'SELECT operations.mkt_campaign_save(:id, :v, :n, :ch, :a, :c, :t, :b, :p, :s)',
                id=campaign_id, v=body.version, n=body.name, ch=body.channel, a=body.audience, c=body.city_id,
                t=body.title, b=body.body, p=body.planned_for, s=body.status)


@router.get(M + '/campaigns')
def campaigns(status: Literal['DRAFT', 'ARCHIVED'] | None = None, scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_campaigns(:s)', s=status)


@router.post(M + '/campaigns')
def create_campaign(body: Campaign, scope: AdminScope = Depends(require('marketing:manage'))):
    return _campaign(scope, None, body)


@router.put(M + '/campaigns/{campaign_id}')
def change_campaign(campaign_id: uuid.UUID, body: Campaign, scope: AdminScope = Depends(require('marketing:manage'))):
    return _campaign(scope, campaign_id, body)


# ---------- FAQs (ADM-081) ----------

class Faq(BaseModel):
    version: int | None = None
    audience: Literal['CUSTOMER', 'OWNER']
    category: str = Field(min_length=1, max_length=40)
    question: str = Field(min_length=1, max_length=200)
    answer: str = Field(min_length=1, max_length=2000)
    position: int
    status: Literal['DRAFT', 'PUBLISHED', 'ARCHIVED'] = 'DRAFT'


def _faq(scope: AdminScope, faq_id: uuid.UUID | None, body: Faq):
    return call(scope, 'SELECT operations.mkt_faq_save(:id, :v, :a, :c, :q, :ans, :p, :s)',
                id=faq_id, v=body.version, a=body.audience, c=body.category, q=body.question, ans=body.answer,
                p=body.position, s=body.status)


@router.get(M + '/faqs')
def faqs(audience: Literal['CUSTOMER', 'OWNER'] | None = None, status: Literal['DRAFT', 'PUBLISHED', 'ARCHIVED'] | None = None,
         scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_faqs(:a, :s)', a=audience, s=status)


@router.post(M + '/faqs')
def create_faq(body: Faq, scope: AdminScope = Depends(require('marketing:manage'))):
    return _faq(scope, None, body)


@router.put(M + '/faqs/{faq_id}')
def change_faq(faq_id: uuid.UUID, body: Faq, scope: AdminScope = Depends(require('marketing:manage'))):
    return _faq(scope, faq_id, body)


# ---------- terms and privacy (ADM-082), push notifications (ADM-080): read-only ----------

NotificationStatus = Literal['PENDING', 'SENDING', 'UNKNOWN', 'ACCEPTED', 'SENT', 'DELIVERED', 'READ', 'FAILED', 'SKIPPED']


@router.get(M + '/legal-documents')
def legal_documents(scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.mkt_legal_documents()')


@router.get(M + '/notifications')
def notifications(status: NotificationStatus | None = None, channel: str | None = Query(default=None, pattern='^[A-Z_]{2,20}$'),
                  q: str | None = Search, limit_: int = Limit, offset: int = Offset,
                  scope: AdminScope = Depends(require('marketing:view'))):
    return call(scope, 'SELECT operations.admin_notifications(:s, :c, :q, :l, :o)', s=status, c=channel, q=q, l=limit_, o=offset)


# ---------- support desk (ADM-083–089), migration 0038 ----------

S = '/support'
Category = Literal['GENERAL', 'BOOKING_DISPUTE', 'PAYMENT_DISPUTE', 'GROUND_COMPLAINT']
TicketStatus = Literal['OPEN', 'IN_PROGRESS', 'WAITING_ON_CUSTOMER', 'RESOLVED', 'CLOSED']
Priority = Literal['LOW', 'NORMAL', 'HIGH', 'URGENT']


class NewTicket(BaseModel):
    category: Category
    subject: str = Field(min_length=1, max_length=120)
    priority: Priority = 'NORMAL'
    customer_id: uuid.UUID | None = Field(default=None, alias='customerId')
    # A booking id, or its reference as shown to customers ('DEMO-' + id).
    booking_id: str | None = Field(default=None, alias='bookingId', max_length=60)
    ground_id: uuid.UUID | None = Field(default=None, alias='groundId')
    payment_order_id: uuid.UUID | None = Field(default=None, alias='paymentOrderId')
    disputed_minor: int | None = Field(default=None, alias='disputedMinor', ge=0, le=10_000_000_00)
    body: str = Field(min_length=1, max_length=4000)


class TicketChange(BaseModel):
    version: int
    status: TicketStatus
    priority: Priority
    assignee_id: uuid.UUID | None = Field(default=None, alias='assigneeId')
    resolution: str | None = Field(default=None, max_length=1000)


class NewMessage(BaseModel):
    kind: Literal['NOTE', 'CUSTOMER', 'REPLY']
    body: str = Field(min_length=1, max_length=4000)


class Moderation(BaseModel):
    action: Literal['HIDE', 'RESTORE']
    reason: str = Field(min_length=1, max_length=300)


def _booking_ref(raw: str | None) -> uuid.UUID | None:
    value = (raw or '').strip()
    if not value:
        return None
    if value.upper().startswith('DEMO-'):
        value = value[5:]
    try:
        return uuid.UUID(value)
    except ValueError:
        raise HTTPException(422, 'Enter a booking ID or its DEMO- reference') from None


@router.get(S + '/dashboard')
def support_dashboard(scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_dashboard()')


@router.get(S + '/tickets')
def support_tickets(category: Category | None = None, view: Literal['OPEN', 'DONE'] | None = None, q: str | None = Search,
                    limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_tickets(:c, :v, :q, :l, :o)', c=category, v=view, q=q, l=limit_, o=offset)


@router.get(S + '/assignees')
def support_assignees(scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_assignees()')


@router.get(S + '/tickets/{ticket_id}')
def support_ticket(ticket_id: uuid.UUID, scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_ticket(:id)', id=ticket_id)


@router.post(S + '/tickets')
def create_ticket(body: NewTicket, scope: AdminScope = Depends(require('support:manage'))):
    return call(scope, 'SELECT operations.support_ticket_create(:c, :s, :p, :cu, :b, :g, :pay, :d, :body)',
                c=body.category, s=body.subject, p=body.priority, cu=body.customer_id, b=_booking_ref(body.booking_id),
                g=body.ground_id, pay=body.payment_order_id, d=body.disputed_minor, body=body.body)


@router.put(S + '/tickets/{ticket_id}')
def change_ticket(ticket_id: uuid.UUID, body: TicketChange, scope: AdminScope = Depends(require('support:manage'))):
    return call(scope, 'SELECT operations.support_ticket_update(:id, :v, :s, :p, :a, :r)',
                id=ticket_id, v=body.version, s=body.status, p=body.priority, a=body.assignee_id, r=body.resolution)


@router.post(S + '/tickets/{ticket_id}/messages')
def add_message(ticket_id: uuid.UUID, body: NewMessage, scope: AdminScope = Depends(require('support:manage'))):
    return call(scope, 'SELECT operations.support_message_add(:id, :k, :b)', id=ticket_id, k=body.kind, b=body.body)


class TicketFlags(BaseModel):
    """Escalation and dispute recommendation (0042). Recorded only: nothing is refunded."""
    version: int = Field(ge=1)
    escalated: bool
    recommendation: Literal['NO_ACTION', 'REFUND_FULL', 'REFUND_PARTIAL', 'RESCHEDULE', 'GOODWILL', 'OWNER_ACTION'] | None = None
    recommended_minor: int | None = Field(default=None, ge=0, le=10_000_000_00, alias='recommendedMinor')


@router.get(S + '/queues/{queue}')
def support_queue(queue: Literal['OVERDUE', 'ESCALATED'], limit_: int = Limit, offset: int = Offset,
                  scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_queue(:q, :l, :o)', q=queue, l=limit_, o=offset)


@router.put(S + '/tickets/{ticket_id}/flags')
def flag_ticket(ticket_id: uuid.UUID, body: TicketFlags, scope: AdminScope = Depends(require('support:manage'))):
    return call(scope, 'SELECT operations.support_ticket_flag(:id, :v, :e, :r, :m)', id=ticket_id, v=body.version,
                e=body.escalated, r=body.recommendation, m=body.recommended_minor)


@router.get(S + '/reviews')
def support_reviews(view: Literal['VISIBLE', 'HIDDEN'] | None = None, rating: int | None = Query(default=None, ge=1, le=5),
                    limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('support:view'))):
    return call(scope, 'SELECT operations.support_reviews(:v, :r, :l, :o)', v=view, r=rating, l=limit_, o=offset)


@router.post(S + '/reviews/{organization_id}/{review_id}/moderate')
def moderate_review(organization_id: uuid.UUID, review_id: uuid.UUID, body: Moderation,
                    scope: AdminScope = Depends(require('support:manage'))):
    return call(scope, 'SELECT operations.support_review_moderate(:org, :id, :a, :r)', org=organization_id, id=review_id, a=body.action, r=body.reason)
