import type { Page } from '../types/admin';
import type { AdminReportsApi, Report, ReportExport } from '../types/reports';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

/** HTTP adapter for reports (backend/app/admin_reports_api.py). */
export function createLiveReports(call: Call): AdminReportsApi {
  return {
    report: (token, kind, r) => call<Report>('GET', `/reports/${kind}`, { token, query: { from: r.from, to: r.to } }),
    exportReport: (token, kind, r) => call<Report & { exportId: string }>('POST', `/reports/${kind}/export`, { token, body: { from: r.from ?? null, to: r.to ?? null } }),
    reportExports: (token, q) => call<Page<ReportExport>>('GET', '/reports/exports', { token, query: { limit: q.limit, offset: q.offset } }),
  };
}
