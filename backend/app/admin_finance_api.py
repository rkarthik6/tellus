"""Admin web phase 7, finance (ADM-051 to ADM-065). Read-only; see backend/database/admin_finance.sql.

Invoices, credit notes, tax summary and per-owner commission earnings are served by
app/finance_documents_api.py (migration 0032). Nothing here moves money: live refunds, payouts
and settlements are not authorised, and finance configuration is maker-checker by PostgreSQL login.
"""
import uuid
from datetime import date
from typing import Literal

from fastapi import APIRouter, Depends, Query

from app.admin_access import AdminScope, require
from app.admin_partner_api import Limit, Offset, Search, call
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin/finance', tags=['admin finance'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

View = Depends(require('finance:view'))
StatusCode = Query(default=None, pattern=r'^[A-Z_]{2,30}$')
From = Query(default=None, alias='from')
To = Query(default=None, alias='to')


@router.get('/overview')
def overview(date_from: date | None = From, date_to: date | None = To, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_overview(:f, :t)', f=date_from, t=date_to)


@router.get('/payments')
def payments(view: Literal['ALL', 'PAID', 'FAILED', 'PENDING'] = 'ALL', q: str | None = Search,
             date_from: date | None = From, date_to: date | None = To, limit_: int = Limit, offset: int = Offset,
             scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_payments(:v, :q, :f, :t, :l, :o)',
                v=view, q=q, f=date_from, t=date_to, l=limit_, o=offset)


@router.get('/payments/{order_id}')
def payment(order_id: uuid.UUID, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_payment(:id)', not_found='Payment not found', id=order_id)


@router.get('/refunds')
def refunds(status: str | None = StatusCode, date_from: date | None = From, date_to: date | None = To,
            limit_: int = Limit, offset: int = Offset, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_refunds(:s, :f, :t, :l, :o)', s=status, f=date_from, t=date_to, l=limit_, o=offset)


@router.get('/refunds/{refund_id}')
def refund(refund_id: uuid.UUID, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_refund(:id)', not_found='Refund not found', id=refund_id)


@router.get('/approvals')
def approvals(kind: Literal['REFUND', 'SETTLEMENT', 'PAYOUT_CHANGE'] = 'REFUND', scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_approvals(:k)', k=kind)


@router.get('/config')
def config(scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_config()')


@router.get('/settlements')
def settlements(status: str | None = StatusCode, limit_: int = Limit, offset: int = Offset, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_settlements(:s, :l, :o)', s=status, l=limit_, o=offset)


@router.get('/settlements/{settlement_id}')
def settlement(settlement_id: uuid.UUID, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_settlement(:id)', not_found='Settlement not found', id=settlement_id)


@router.get('/reconciliation')
def reconciliation(limit_: int = Limit, offset: int = Offset, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_reconciliation(NULL, :l, :o)', l=limit_, o=offset)


@router.get('/reconciliation/{run_id}')
def reconciliation_run(run_id: uuid.UUID, limit_: int = Limit, offset: int = Offset, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_reconciliation(:r, :l, :o)', not_found='Reconciliation run not found',
                r=run_id, l=limit_, o=offset)


@router.get('/ledger')
def ledger(organization_id: uuid.UUID | None = Query(default=None, alias='organizationId'),
           date_from: date | None = From, date_to: date | None = To, scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_ledger(:g, :f, :t)', g=organization_id, f=date_from, t=date_to)


@router.get('/owners')
def owners(scope: AdminScope = View):
    return call(scope, 'SELECT operations.admin_fin_owners()')
