/** Phase 11 reports, ADM-090–098 (backend/database/admin_reports.sql). */
import type { Page } from './admin';

export type ReportKind = 'BOOKINGS' | 'REVENUE' | 'GROUND_PERFORMANCE' | 'OWNER_PERFORMANCE' | 'CUSTOMER_ACQUISITION' | 'OCCUPANCY' | 'CANCELLATIONS' | 'CITY';
export type ReportColumnType = 'text' | 'count' | 'money' | 'percent' | 'hours';

export interface Report {
  kind: ReportKind;
  from: string;
  to: string;
  basis: string;
  /** False without finance:view: money columns are left out. */
  moneyShown: boolean;
  columns: { key: string; label: string; type: ReportColumnType }[];
  rows: Record<string, string | number | null>[];
  chart: { label: string; valueKey: string; labelKey: string; type: ReportColumnType; bar?: boolean } | null;
}

export interface ReportExport {
  id: string;
  report: ReportKind;
  status: string;
  requestedBy: { id: string; displayName: string | null };
  exportedAt: string | null;
  from: string | null;
  to: string | null;
  rows: number | null;
}

export interface AdminReportsApi {
  report(token: string, kind: ReportKind, range: { from?: string | null; to?: string | null }): Promise<Report>;
  exportReport(token: string, kind: ReportKind, range: { from?: string | null; to?: string | null }): Promise<Report & { exportId: string }>;
  reportExports(token: string, q: { limit?: number; offset?: number }): Promise<Page<ReportExport>>;
}
