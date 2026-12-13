/**
 * SIMULATED reports (ADM-090–098), for local development only. Built from the simulated bookings.
 * Mirrors backend/database/admin_reports.sql: reports:view to read; finance:view for money columns and the
 * revenue report; reports:export to export, which records an entry in the export history.
 */
import type { Permission } from '../permissions/roles';
import type { BookingSummary, Page } from '../types/admin';
import type { AdminReportsApi, Report, ReportExport, ReportKind } from '../types/reports';
import { ApiError } from './errors';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const DAY = 86_400_000;
const istDate = (ms: number) => new Date(ms + 5.5 * 3_600_000).toISOString().slice(0, 10);
const col = (key: string, label: string, type: Report['columns'][number]['type']) => ({ key, label, type });

export function createMockReports(summaries: () => BookingSummary[], requirePermission: RequirePermission, now: () => number): AdminReportsApi {
  const history: ReportExport[] = [];

  function build(kind: ReportKind, from: string | null | undefined, to: string | null | undefined, money: boolean): Report {
    const t = to ?? istDate(now());
    const f = from ?? istDate(Date.parse(t) - 29 * DAY);
    if (t < f) throw new ApiError(422, 'invalid date range');
    const days: string[] = [];
    for (let d = Date.parse(f); istDate(d) <= t; d += DAY) days.push(istDate(d));
    const b = summaries().filter((x) => {
      const d = istDate(Date.parse(x.createdAt));
      return d >= f && d <= t;
    });
    const base = { kind, from: f, to: t, moneyShown: money, basis: 'Simulated bookings created in the period.' };
    const live = (x: BookingSummary) => x.status === 'CONFIRMED' || x.status === 'COMPLETED';
    if (kind === 'BOOKINGS' || kind === 'REVENUE' || kind === 'CUSTOMER_ACQUISITION') {
      const rows = days.map((d): Record<string, string | number> => {
        const day = b.filter((x) => istDate(Date.parse(x.createdAt)) === d);
        if (kind === 'BOOKINGS')
          return { date: d, total: day.length, confirmed: day.filter(live).length, cancelled: day.filter((x) => x.status === 'CANCELLED').length, expired: day.filter((x) => x.status === 'EXPIRED').length, pending: day.filter((x) => x.status === 'PENDING_PAYMENT').length };
        if (kind === 'REVENUE') {
          const captured = day.filter((x) => live(x) || x.status === 'CANCELLED').reduce((s, x) => s + x.totalMinor, 0);
          const refunded = day.filter((x) => x.status === 'CANCELLED').reduce((s, x) => s + Math.round(x.totalMinor / 2), 0);
          return { date: d, paid: day.filter(live).length, capturedMinor: captured, refundedMinor: refunded, netMinor: captured - refunded };
        }
        const customers = new Set(day.map((x) => x.customer.id));
        return { date: d, signups: Math.min(customers.size, 2), firstBookings: customers.size, repeatBookings: day.length - customers.size };
      });
      const columns =
        kind === 'BOOKINGS'
          ? [col('date', 'Day', 'text'), col('total', 'Bookings', 'count'), col('confirmed', 'Confirmed or completed', 'count'), col('cancelled', 'Cancelled', 'count'), col('expired', 'Expired', 'count'), col('pending', 'Awaiting payment', 'count')]
          : kind === 'REVENUE'
            ? [col('date', 'Day', 'text'), col('paid', 'Paid bookings', 'count'), col('capturedMinor', 'Captured', 'money'), col('refundedMinor', 'Refunded', 'money'), col('netMinor', 'Net', 'money')]
            : [col('date', 'Day', 'text'), col('signups', 'New customers', 'count'), col('firstBookings', 'First bookings', 'count'), col('repeatBookings', 'Repeat bookings', 'count')];
      const valueKey = kind === 'BOOKINGS' ? 'total' : kind === 'REVENUE' ? 'netMinor' : 'signups';
      return { ...base, columns, rows, chart: { label: columns.find((c) => c.key === valueKey)!.label + ' per day', valueKey, labelKey: 'date', type: kind === 'REVENUE' ? 'money' : 'count' } };
    }
    if (kind === 'CANCELLATIONS') {
      const n = b.filter((x) => x.status === 'CANCELLED');
      const rows = n.length ? [{ reason: 'Sample: plans changed', cancellations: n.length, share: 100, ...(money ? { refundMinor: n.reduce((s, x) => s + Math.round(x.totalMinor / 2), 0), averageRefundMinor: Math.round(n.reduce((s, x) => s + x.totalMinor / 2, 0) / n.length) } : {}) }] : [];
      return {
        ...base,
        columns: [col('reason', 'Reason', 'text'), col('cancellations', 'Cancellations', 'count'), col('share', 'Share', 'percent'), ...(money ? [col('refundMinor', 'Refunded', 'money'), col('averageRefundMinor', 'Average refund', 'money')] : [])],
        rows,
        chart: { label: 'Cancellations by reason', valueKey: 'cancellations', labelKey: 'reason', type: 'count', bar: true },
      };
    }
    if (kind === 'OCCUPANCY') {
      const groups = new Map<string, BookingSummary[]>();
      for (const x of summaries().filter(live)) groups.set(x.ground.name ?? 'Unknown', [...(groups.get(x.ground.name ?? 'Unknown') ?? []), x]);
      const open = days.length * 14;
      const rows = [...groups].map(([name, xs]) => {
        const hours = xs.reduce((s, x) => s + (Date.parse(x.endsAt) - Date.parse(x.startsAt)) / 3_600_000, 0);
        return { name, openHours: open, bookedHours: Math.round(hours * 10) / 10, occupancy: Math.round((1000 * hours) / open) / 10, bookings: xs.length };
      });
      return {
        ...base,
        basis: 'Simulated confirmed bookings against 14 open hours a day.',
        columns: [col('name', 'Ground', 'text'), col('openHours', 'Open hours', 'hours'), col('bookedHours', 'Booked hours', 'hours'), col('occupancy', 'Occupancy', 'percent'), col('bookings', 'Bookings', 'count')],
        rows,
        chart: { label: 'Occupancy', valueKey: 'occupancy', labelKey: 'name', type: 'percent', bar: true },
      };
    }
    const key = (x: BookingSummary) => (kind === 'GROUND_PERFORMANCE' ? (x.ground.name ?? 'Unknown ground') : kind === 'CITY' ? (x.ground.city ?? 'No city') : 'Sample owner');
    const groups = new Map<string, BookingSummary[]>();
    for (const x of b) groups.set(key(x), [...(groups.get(key(x)) ?? []), x]);
    const rows = [...groups]
      .map(([name, xs]) => ({
        name,
        grounds: new Set(xs.map((x) => x.ground.id)).size,
        bookings: xs.length,
        confirmed: xs.filter(live).length,
        cancelRate: Math.round((1000 * xs.filter((x) => x.status === 'CANCELLED').length) / xs.length) / 10,
        customers: new Set(xs.map((x) => x.customer.id)).size,
        ...(money ? { netMinor: xs.filter(live).reduce((s, x) => s + x.totalMinor, 0) } : {}),
      }))
      .sort((p, q) => q.bookings - p.bookings);
    return {
      ...base,
      columns: [col('name', kind === 'GROUND_PERFORMANCE' ? 'Ground' : kind === 'CITY' ? 'City' : 'Owner', 'text'), col('grounds', 'Grounds', 'count'), col('bookings', 'Bookings', 'count'), col('confirmed', 'Confirmed or completed', 'count'), col('cancelRate', 'Cancelled', 'percent'), col('customers', 'Customers', 'count'), ...(money ? [col('netMinor', 'Net revenue', 'money')] : [])],
      rows,
      chart: { label: 'Bookings', valueKey: 'bookings', labelKey: 'name', type: 'count', bar: true },
    };
  }

  return {
    async report(token, kind, r) {
      const perms = await requirePermission(token, 'reports:view');
      const money = perms.includes('finance:view');
      if (kind === 'REVENUE' && !money) throw new ApiError(403, 'You do not have permission to do this.');
      return build(kind, r.from, r.to, money);
    },
    async exportReport(token, kind, r) {
      const perms = await requirePermission(token, 'reports:export');
      if (!perms.includes('reports:view')) throw new ApiError(403, 'You do not have permission to do this.');
      const money = perms.includes('finance:view');
      if (kind === 'REVENUE' && !money) throw new ApiError(403, 'You do not have permission to do this.');
      const data = build(kind, r.from, r.to, money);
      const exportId = `export-${history.length + 1}`;
      history.unshift({ id: exportId, report: kind, status: 'COMPLETED', requestedBy: { id: 'me', displayName: 'You (simulated)' }, exportedAt: new Date(now()).toISOString(), from: data.from, to: data.to, rows: data.rows.length });
      return { ...data, exportId };
    },
    async reportExports(token, q): Promise<Page<ReportExport>> {
      await requirePermission(token, 'reports:view');
      const limit = Math.min(Math.max(q.limit ?? 25, 1), 100);
      const offset = Math.max(q.offset ?? 0, 0);
      return { total: history.length, limit, offset, items: history.slice(offset, offset + limit) };
    },
  };
}
