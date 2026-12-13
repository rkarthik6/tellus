/**
 * SIMULATED finance (ADM-051–065), for local development only. Read-only, like the real gateways.
 *
 * Orders, payments and refunds are derived from the simulated bookings. Settlements, reconciliation,
 * approvals and the ledger are empty or minimal, matching a platform where live money movement is off.
 * Mirrors backend/database/admin_finance.sql: every call needs finance:view; decisions are disabled.
 */
import type { Permission } from '../permissions/roles';
import type { BookingSummary, Page } from '../types/admin';
import type { AdminFinanceApi, FinanceConfig, PaymentDetail, PaymentOrder, RefundDetail, RefundRow } from '../types/finance';
import { ApiError } from './errors';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const DAY = 86_400_000;
const istDate = (ms: number) => new Date(ms + 5.5 * 3_600_000).toISOString().slice(0, 10);
const OWNERS = [
  { id: 'org-sample-1', name: 'Sample Willow Sports' },
  { id: 'org-sample-2', name: 'Sample Boundary Line' },
];

function page<T>(items: T[], q: { limit?: number; offset?: number }): Page<T> {
  const limit = Math.min(Math.max(q.limit ?? 25, 1), 100);
  const offset = Math.max(q.offset ?? 0, 0);
  return { total: items.length, limit, offset, items: items.slice(offset, offset + limit) };
}

function range(from: string | null | undefined, to: string | null | undefined, now: number) {
  const t = to ?? istDate(now);
  const f = from ?? istDate(Date.parse(t) - 29 * DAY);
  if (t < f) throw new ApiError(422, 'invalid date range');
  if ((Date.parse(t) - Date.parse(f)) / DAY + 1 > 366) throw new ApiError(422, 'date range too long');
  return { from: f, to: t };
}

export function createMockFinance(summaries: () => BookingSummary[], requirePermission: RequirePermission, now: () => number): AdminFinanceApi {
  const view = (token: string) => requirePermission(token, 'finance:view');

  function orders(): PaymentOrder[] {
    return summaries().map((b, i) => {
      const paid = b.status === 'CONFIRMED' || b.status === 'COMPLETED' || b.status === 'CANCELLED';
      const outcome = paid ? 'PAID' : b.status === 'EXPIRED' ? 'FAILED' : 'PENDING';
      const refunded = b.status === 'CANCELLED' ? Math.round(b.totalMinor / 2) : 0;
      return {
        id: `ord-${b.id}`,
        status: paid ? 'CAPTURED' : 'CREATED',
        outcome,
        amountMinor: b.totalMinor,
        providerOrderId: `order_SIM${String(i).padStart(6, '0')}`,
        createdAt: b.createdAt,
        booking: { id: b.id, status: b.status },
        customer: b.customer,
        ground: { id: b.ground.id, name: b.ground.name },
        owner: OWNERS[i % 2]!,
        capturedMinor: paid ? b.totalMinor : 0,
        refundedMinor: refunded,
        attempts: paid ? 1 : 0,
        failedAttempts: 0,
      };
    });
  }

  function refundRows(): RefundRow[] {
    return orders()
      .filter((o) => o.refundedMinor > 0)
      .map((o, i) => ({
        id: `rf-${o.booking.id}`,
        amountMinor: o.refundedMinor,
        status: i % 3 === 0 ? 'RECORDED' : 'SKIPPED',
        updatedAt: i % 3 === 0 ? null : o.createdAt,
        requestedAt: o.createdAt,
        reason: 'Sample: plans changed',
        paymentId: `pay-${o.booking.id}`,
        orderId: o.id,
        booking: o.booking,
        customer: o.customer,
        ground: o.ground.name,
      }));
  }

  const inRange = (iso: string, r: { from: string; to: string }) => {
    const d = istDate(Date.parse(iso));
    return d >= r.from && d <= r.to;
  };

  const config: FinanceConfig = {
    editable: false,
    agreements: [],
    legacyRules: [],
    taxRates: [],
    withholding: [],
    placeOfSupply: [],
    switches: [{ code: 'LIVE_PAYMENTS', enabled: false, approvalReference: null, changedBy: null, changedAt: null }],
  };

  return {
    async financeOverview(token, q) {
      await view(token);
      const r = range(q.from, q.to, now());
      const o = orders().filter((x) => inRange(x.createdAt, r));
      const days: string[] = [];
      for (let t = Date.parse(r.from); istDate(t) <= r.to; t += DAY) days.push(istDate(t));
      const byStatus: Record<string, number> = {};
      for (const rf of refundRows()) byStatus[rf.status] = (byStatus[rf.status] ?? 0) + 1;
      const sum = (f: (x: PaymentOrder) => number, xs = o) => xs.reduce((s, x) => s + f(x), 0);
      const grounds = new Map<string, number>();
      for (const x of o) if (x.ground.name) grounds.set(x.ground.name, (grounds.get(x.ground.name) ?? 0) + x.capturedMinor);
      return {
        ...r,
        currency: 'INR',
        totals: {
          orders: o.length,
          orderedMinor: sum((x) => x.amountMinor),
          capturedMinor: sum((x) => x.capturedMinor),
          refundedMinor: sum((x) => x.refundedMinor),
          netMinor: sum((x) => x.capturedMinor - x.refundedMinor),
          paid: o.filter((x) => x.outcome === 'PAID').length,
          failed: o.filter((x) => x.outcome === 'FAILED').length,
          pending: o.filter((x) => x.outcome === 'PENDING').length,
        },
        refundsByStatus: byStatus,
        openRefundRequests: 0,
        settlements: { count: 0, amountMinor: 0 },
        byDay: days.map((d) => {
          const day = o.filter((x) => istDate(Date.parse(x.createdAt)) === d);
          return { date: d, capturedMinor: sum((x) => x.capturedMinor, day), refundedMinor: sum((x) => x.refundedMinor, day) };
        }),
        topGrounds: [...grounds].sort((a, b) => b[1] - a[1]).slice(0, 5).map(([name, capturedMinor]) => ({ name, capturedMinor })),
      };
    },
    async payments(token, q) {
      await view(token);
      if (q.from && q.to && q.to < q.from) throw new ApiError(422, 'invalid date range');
      const s = q.q?.trim().toLowerCase();
      if (s && s.length > 100) throw new ApiError(422, 'search too long');
      const items = orders()
        .filter((o) => !q.view || q.view === 'ALL' || o.outcome === q.view)
        .filter((o) => !q.from || istDate(Date.parse(o.createdAt)) >= q.from)
        .filter((o) => !q.to || istDate(Date.parse(o.createdAt)) <= q.to)
        .filter((o) => !s || o.id === s || o.booking.id === s || [o.customer.displayName, o.ground.name ?? '', o.owner.name ?? ''].some((v) => v.toLowerCase().includes(s)))
        .sort((a, b) => b.createdAt.localeCompare(a.createdAt));
      return { ...page(items, q), sumMinor: items.reduce((t, x) => t + x.amountMinor, 0) };
    },
    async payment(token, pid) {
      await view(token);
      const o = orders().find((x) => x.id === pid);
      if (!o) throw new ApiError(404, 'Payment not found');
      const detail: PaymentDetail = {
        ...o,
        attemptList: o.attempts ? [{ id: `att-${o.id}`, status: 'CAPTURED', amountMinor: o.amountMinor, providerPaymentId: `pay_SIM${o.id.slice(-6)}` }] : [],
        payments: o.capturedMinor
          ? [{ id: `pay-${o.booking.id}`, capturedMinor: o.capturedMinor, refundedMinor: o.refundedMinor, currency: 'INR', allocatedMinor: o.capturedMinor, events: [] }]
          : [],
        refunds: refundRows().filter((r) => r.orderId === o.id),
      };
      return detail;
    },
    async refunds(token, q) {
      await view(token);
      if (q.status && !/^[A-Z_]{2,30}$/.test(q.status)) throw new ApiError(422, 'invalid status filter');
      const all = refundRows();
      const byStatus: Record<string, number> = {};
      for (const r of all) byStatus[r.status] = (byStatus[r.status] ?? 0) + 1;
      const items = all.filter((r) => !q.status || r.status === q.status);
      return { ...page(items, q), sumMinor: items.reduce((t, x) => t + x.amountMinor, 0), byStatus };
    },
    async refund(token, rid) {
      await view(token);
      const r = refundRows().find((x) => x.id === rid);
      if (!r) throw new ApiError(404, 'Refund not found');
      const detail: RefundDetail = {
        ...r,
        events: r.status === 'RECORDED' ? [] : [{ status: r.status, at: r.updatedAt!, providerEventId: null }],
        payment: { id: r.paymentId, capturedMinor: r.amountMinor * 2, refundedMinor: r.amountMinor, currency: 'INR' },
      };
      return detail;
    },
    async approvals(token, kind) {
      await view(token);
      return {
        kind,
        decisionsEnabled: false,
        disabledReason: 'Live refunds, payouts and settlements are not authorised. Decisions open when their release gates are met.',
        waiting: [],
        decided: [],
      };
    },
    async financeConfig(token) {
      await view(token);
      return config;
    },
    async settlements(token, q) {
      await view(token);
      return { ...page([], q), sumMinor: 0 };
    },
    async settlement(token) {
      await view(token);
      throw new ApiError(404, 'Settlement not found');
    },
    async reconciliationRuns(token, q) {
      await view(token);
      return page([], q);
    },
    async reconciliationItems(token) {
      await view(token);
      throw new ApiError(404, 'Reconciliation run not found');
    },
    async ledger(token, q) {
      await view(token);
      const r = range(q.from, q.to, now());
      return { ...r, organizationId: q.organizationId ?? null, journals: 0, trialBalance: [], balanced: true, recent: [], periods: [] };
    },
    async financeOwners(token) {
      await view(token);
      return OWNERS;
    },
    async financeDocuments(token, q) {
      await view(token);
      const r = range(q.from, q.to, now());
      return { ...page([], q), organizationId: q.organizationId, ...r };
    },
    async financeDocument(token) {
      await view(token);
      throw new ApiError(404, 'Document not found');
    },
    async taxSummary(token, q) {
      await view(token);
      const r = range(q.from, q.to, now());
      return { organizationId: q.organizationId, ...r, currency: 'INR', basis: 'Specimen documents issued in the period. Not a GST return.', rows: [] };
    },
    async commissionEarnings(token, q) {
      await view(token);
      const r = range(q.from, q.to, now());
      return {
        ...page([], q),
        organizationId: q.organizationId,
        ...r,
        totals: { grossMinor: 0, commissionMinor: 0, commissionTaxMinor: 0, tcsMinor: 0, tdsMinor: 0, ownerNetMinor: 0 },
      };
    },
  };
}
