"""Admin web phase 11, reports (ADM-090 to ADM-098). See backend/database/admin_reports.sql.

Reports need reports:view; money columns need finance:view too (the revenue report requires it).
Exporting needs reports:export: it returns the data for a CSV download and records the export.
"""
from datetime import date
from typing import Literal

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, ConfigDict, Field

from app.admin_access import AdminScope, require
from app.admin_partner_api import Limit, Offset, call
from app.rate_limit import limit

router = APIRouter(prefix='/api/v1/admin/reports', tags=['admin reports'],
                   dependencies=[Depends(limit('admin_data', 'PITCHGO_RATE_ADMIN_DATA', '300/60'))])

Kind = Literal['BOOKINGS', 'REVENUE', 'GROUND_PERFORMANCE', 'OWNER_PERFORMANCE', 'CUSTOMER_ACQUISITION',
               'OCCUPANCY', 'CANCELLATIONS', 'CITY']


class ExportRange(BaseModel):
    model_config = ConfigDict(extra='forbid', populate_by_name=True)
    from_: date | None = Field(default=None, alias='from')
    to: date | None = None


@router.get('/exports')
def exports(limit_: int = Limit, offset: int = Offset, scope: AdminScope = Depends(require('reports:view'))):
    return call(scope, 'SELECT operations.admin_report_exports(:l, :o)', l=limit_, o=offset)


@router.get('/{kind}')
def report(kind: Kind, date_from: date | None = Query(default=None, alias='from'), date_to: date | None = Query(default=None, alias='to'),
           scope: AdminScope = Depends(require('reports:view'))):
    return call(scope, 'SELECT operations.admin_report(:k, :f, :t)', k=kind, f=date_from, t=date_to)


@router.post('/{kind}/export')
def export(kind: Kind, body: ExportRange, scope: AdminScope = Depends(require('reports:export'))):
    return call(scope, 'SELECT operations.platform_report_export(:k, :f, :t)', k=kind, f=body.from_, t=body.to)
