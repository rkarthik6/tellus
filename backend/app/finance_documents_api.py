"""Finance Increment 4 APIs: specimen invoices, credit/debit notes, GST and commission reports.

Three audiences, each reaching PostgreSQL only through SECURITY DEFINER gateways (finance_r16.sql):
  * admin web  /api/v1/admin/finance/...   finance:view, checked in the database (operations.admin_finance_*)
  * customers  /api/v1/bookings/{id}/documents...   own bookings only (finance.tx_customer_*)
  * owners     /api/v1/owner/organizations/{org}/documents...   active members only (finance.tx_owner_*)

Downloads are audited in finance.document_events (and operations.audit_logs for admins). Every PDF
is a specimen: statutory issuance is locked off in the database.
"""
import uuid
from datetime import date
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import Response
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app import invoice_pdf
from app import user_api as u
from app.admin_access import AdminScope, require
from app.admin_partner_api import call
from app.identity_store import POSTGRES
from app.rate_limit import limit

admin_router = APIRouter(prefix='/api/v1/admin/finance', tags=['admin finance documents'],
                         dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])
user_router = APIRouter(prefix='/api/v1', tags=['finance documents'])

DocKind = Literal['CUSTOMER_BOOKING', 'PLATFORM_COMMISSION', 'CREDIT_NOTE', 'DEBIT_NOTE']
Limit = Query(default=25, ge=1, le=100, alias='limit')
Offset = Query(default=0, ge=0, le=100_000)
NOT_FOUND = 'Document not found.'


def _pdf(doc: dict) -> Response:
    name = (doc.get('number') or str(doc['id'])).replace('/', '-')
    return Response(invoice_pdf.render(doc), media_type='application/pdf',
                    headers={'Content-Disposition': f'attachment; filename="{name}-SPECIMEN.pdf"', 'Cache-Control': 'no-store'})


# ---------- admin web ----------

@admin_router.get('/documents')
def admin_documents(organization_id: uuid.UUID = Query(alias='organizationId'), kind: DocKind | None = None,
                    date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
                    limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('finance:view'))):
    return call(scope, 'SELECT operations.admin_finance_documents(:o, :k, :f, :t, :l, :off)',
                o=organization_id, k=kind, f=date_from, t=date_to, l=limit_, off=offset)


@admin_router.get('/documents/{document_id}')
def admin_document(document_id: uuid.UUID, organization_id: uuid.UUID = Query(alias='organizationId'),
                   scope: AdminScope = Depends(require('finance:view'))):
    return call(scope, 'SELECT operations.admin_finance_document(:o, :d, false)', NOT_FOUND, o=organization_id, d=document_id)


@admin_router.get('/documents/{document_id}/pdf')
def admin_document_pdf(document_id: uuid.UUID, organization_id: uuid.UUID = Query(alias='organizationId'),
                       scope: AdminScope = Depends(require('finance:view'))):
    return _pdf(call(scope, 'SELECT operations.admin_finance_document(:o, :d, true)', NOT_FOUND, o=organization_id, d=document_id))


@admin_router.get('/tax-summary')
def admin_tax_summary(organization_id: uuid.UUID = Query(alias='organizationId'),
                      date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
                      scope: AdminScope = Depends(require('finance:view'))):
    return call(scope, 'SELECT operations.admin_finance_tax_summary(:o, :f, :t)', o=organization_id, f=date_from, t=date_to)


@admin_router.get('/commissions')
def admin_commissions(organization_id: uuid.UUID = Query(alias='organizationId'),
                      date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
                      limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('finance:view'))):
    return call(scope, 'SELECT operations.admin_finance_commissions(:o, :f, :t, :l, :off)',
                o=organization_id, f=date_from, t=date_to, l=limit_, off=offset)


# ---------- customers and owners (mobile session) ----------

def _bound(ctx, sql: str, **params):
    """Run a tx_* gateway in a transaction bound to the caller's mobile session (401 if not live)."""
    try:
        with POSTGRES.bound(ctx[0]) as (c, _):
            return c.execute(text(sql), params).scalar_one()
    except DBAPIError as e:
        state = getattr(e.orig, 'sqlstate', None)
        if state == '42501':
            raise HTTPException(403, 'You do not have permission to do this.') from None
        if state == '22023':
            raise HTTPException(422, 'Some filters are not valid.') from None
        raise


def _found(doc):
    if doc is None:
        raise HTTPException(404, NOT_FOUND)
    return doc


@user_router.get('/bookings/{booking_id}/documents')
def customer_documents(booking_id: uuid.UUID, ctx=Depends(u.current)):
    return {'bookingId': str(booking_id), 'items': _found(_bound(ctx, 'SELECT finance.tx_customer_documents(:b)', b=booking_id))}


@user_router.get('/bookings/{booking_id}/documents/{document_id}/pdf')
def customer_document_pdf(booking_id: uuid.UUID, document_id: uuid.UUID, ctx=Depends(u.current)):
    return _pdf(_found(_bound(ctx, 'SELECT finance.tx_customer_document(:b, :d)', b=booking_id, d=document_id)))


@user_router.get('/owner/organizations/{organization_id}/documents')
def owner_documents(organization_id: uuid.UUID, date_from: date | None = Query(default=None, alias='from'),
                    date_to: date | None = Query(default=None, alias='to'), limit_: int = Limit, offset: int = Offset,
                    ctx=Depends(u.current)):
    return _bound(ctx, 'SELECT finance.tx_owner_documents(:o, :f, :t, :l, :off)',
                  o=organization_id, f=date_from, t=date_to, l=limit_, off=offset)


@user_router.get('/owner/organizations/{organization_id}/documents/{document_id}/pdf')
def owner_document_pdf(organization_id: uuid.UUID, document_id: uuid.UUID, ctx=Depends(u.current)):
    return _pdf(_found(_bound(ctx, 'SELECT finance.tx_owner_document(:o, :d)', o=organization_id, d=document_id)))
