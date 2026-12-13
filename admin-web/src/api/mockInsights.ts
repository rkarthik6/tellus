/**
 * SIMULATED insights and customer follow-ups — local development only.
 *
 * Read from the same fictional customers and bookings as the other simulated pages. Mirrors
 * backend/database/admin_insights.sql: one permission per endpoint, pending-action items only for
 * permissions held, date ranges default to the last 30 days and allow at most 366, revenue dated
 * by booking creation, refunds by cancellation.
 */
import type { Permission } from '../permissions/roles';
import {
  ACTIVITY_KINDS,
  BOOKING_STATUSES,
  DELETION_STATUSES,
  type ActivityEntry,
  type AdminInsightsApi,
  type BookingStatus,
  type BookingSummary,
  type CustomerTransaction,
  type DateRange,
  type DeletionRequest,
  type PendingAction,
} from '../types/admin';
import { ApiError } from './errors';
import type { MockCustomer } from './mockAdminData';

const MIN = 60_000;
const DAY = 86_400_000;
const IST = 330 * MIN;
const istDate = (ms: number) => new Date(ms + IST).toISOString().slice(0, 10);
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
const addDays = (date: string, n: number) => new Date(Date.parse(date) + n * DAY).toISOString().slice(0, 10);
const daysBetween = (a: string, b: string) => Math.round((Date.parse(b) - Date.parse(a)) / DAY);
const PAID: BookingStatus[] = ['CONFIRMED', 'COMPLETED', 'CANCELLED'];
const LEAD = [
  ['Same day', 0, 0],
  ['1-2 days', 1, 2],
  ['3-7 days', 3, 7],
  ['8-14 days', 8, 14],
  ['15+ days', 15, 100_000],
] as const;

function page<T>(items: T[], q: { limit?: number; offset?: number }, defaultLimit = 25) {
  const limit = Math.min(Math.max(q.limit ?? defaultLimit, 1), 100);
  const offset = Math.max(q.offset ?? 0, 0);
  return { total: items.length, limit, offset, items: items.slice(offset, offset + limit) };
}

function countBy<T>(xs: T[], key: (x: T) => string): Record<string, number> {
  const out: Record<string, number> = {};
  for (const x of xs) out[key(x)] = (out[key(x)] ?? 0) + 1;
  return out;
}

/** The mock booking detail's timeline, reused so activity matches the booking page. */
function timeline(b: BookingSummary): { status: string; at: number }[] {
  const created = Date.parse(b.createdAt);
  const out = [{ status: 'PENDING_PAYMENT', at: created }];
  if (PAID.includes(b.status)) out.push({ status: 'CONFIRMED', at: created + 2 * MIN });
  if (b.status === 'CANCELLED') out.push({ status: 'CANCELLED', at: created + 26 * 60 * MIN });
  if (b.status === 'EXPIRED') out.push({ status: 'EXPIRED', at: created + 10 * MIN });
  if (b.status === 'COMPLETED') out.push({ status: 'COMPLETED', at: Date.parse(b.endsAt) });
  return out;
}

export function createMockInsights(
  customers: () => MockCustomer[],
  bookings: () => BookingSummary[],
  requirePermission: (token: string, p: Permission) => Promise<Permission[]>,
  now: () => number,
): AdminInsightsApi {
  function range(r: DateRange): { from: string; to: string; days: string[] } {
    const to = r.to ?? istDate(now());
    const from = r.from ?? addDays(to, -29);
    const n = daysBetween(from, to) + 1;
    if (n < 1 || n > 366) throw new ApiError(422, 'Some filters are not valid.');
    return { from, to, days: Array.from({ length: n }, (_, i) => addDays(from, i)) };
  }
  const inRange = (ms: number, r: { from: string; to: string }) => istDate(ms) >= r.from && istDate(ms) <= r.to;

  const refundOf = (b: BookingSummary) => (b.status === 'CANCELLED' ? Math.round(b.totalMinor * 0.9) : 0);
  const cancelledAt = (b: BookingSummary) => Date.parse(b.createdAt) + 26 * 60 * MIN;

  /** Deleted customers have a completed request; a few active ones have one waiting. */
  function deletions(): DeletionRequest[] {
    return customers()
      .map((c, i): DeletionRequest | null => {
        const status = c.status === 'DELETED' ? 'COMPLETED' : c.status === 'ACTIVE' && i % 19 === 3 ? 'PENDING' : null;
        if (!status) return null;
        const requested = Date.parse(c.createdAt) + 20 * DAY;
        return {
          id: `00000000-0000-4000-a000-${String(i + 1).padStart(12, '0')}`,
          status,
          requestedAt: iso(Math.min(requested, now() - DAY)),
          scheduledAt: iso(Math.min(requested, now() - DAY) + 30 * DAY),
          completedAt: status === 'COMPLETED' ? iso(Math.min(requested, now() - DAY) + DAY) : null,
          customer: { id: c.id, displayName: c.displayName, status: c.status },
          actions: status === 'COMPLETED' ? 4 : 0,
        };
      })
      .filter((d): d is DeletionRequest => d !== null)
      .sort((a, b) => b.requestedAt.localeCompare(a.requestedAt));
  }

  function findCustomer(id: string) {
    const c = customers().find((x) => x.id === id);
    if (!c) throw new ApiError(404, 'Customer not found');
    return c;
  }

  return {
    async bookingAnalytics(token, r) {
      await requirePermission(token, 'dashboard:view');
      const rg = range(r);
      const b = bookings().filter((x) => inRange(Date.parse(x.createdAt), rg));
      const paid = b.filter((x) => PAID.includes(x.status));
      const cancelled = b.filter((x) => x.status === 'CANCELLED').length;
      const grounds = new Map<string, { id: string | null; name: string; city: string | null; created: number; paid: number }>();
      for (const x of b) {
        const g = grounds.get(x.ground.name ?? '') ?? { id: x.ground.id, name: x.ground.name ?? 'Unknown ground', city: x.ground.city, created: 0, paid: 0 };
        g.created += 1;
        if (PAID.includes(x.status)) g.paid += 1;
        grounds.set(x.ground.name ?? '', g);
      }
      const startHour = (x: BookingSummary) => new Date(Date.parse(x.startsAt) + IST).getUTCHours();
      const lead = (x: BookingSummary) => daysBetween(istDate(Date.parse(x.createdAt)), istDate(Date.parse(x.startsAt)));
      return {
        from: rg.from,
        to: rg.to,
        totals: {
          created: b.length,
          paid: paid.length,
          cancelled,
          expired: b.filter((x) => x.status === 'EXPIRED').length,
          paymentRate: b.length ? Math.round((paid.length / b.length) * 1e4) / 1e4 : null,
          cancellationRate: paid.length ? Math.round((cancelled / paid.length) * 1e4) / 1e4 : null,
        },
        daily: rg.days.map((date) => {
          const day = b.filter((x) => istDate(Date.parse(x.createdAt)) === date);
          return {
            date,
            created: day.length,
            paid: day.filter((x) => PAID.includes(x.status)).length,
            cancelled: day.filter((x) => x.status === 'CANCELLED').length,
          };
        }),
        byStatus: Object.fromEntries(BOOKING_STATUSES.map((s) => [s, b.filter((x) => x.status === s).length])) as Record<BookingStatus, number>,
        byGround: [...grounds.values()].sort((x, y) => y.paid - x.paid || x.name.localeCompare(y.name)).slice(0, 10),
        byFormat: countBy(paid, (x) => x.format),
        byBallType: countBy(paid, (x) => x.ballType),
        bySide: countBy(paid, (x) => x.side ?? 'UNKNOWN'),
        byStartHour: Array.from({ length: 24 }, (_, hour) => ({ hour, count: paid.filter((x) => startHour(x) === hour).length })),
        leadTime: LEAD.map(([bucket, lo, hi]) => ({ bucket, count: paid.filter((x) => lead(x) >= lo && lead(x) <= hi).length })),
      };
    },

    async revenueAnalytics(token, r) {
      await requirePermission(token, 'finance:view');
      const rg = range(r);
      const all = bookings().filter((x) => PAID.includes(x.status));
      const b = all.filter((x) => inRange(Date.parse(x.createdAt), rg));
      const refunds = all.filter((x) => x.status === 'CANCELLED' && inRange(cancelledAt(x), rg));
      const booked = b.reduce((s, x) => s + x.totalMinor, 0);
      const refunded = refunds.reduce((s, x) => s + refundOf(x), 0);
      const grounds = new Map<string, { id: string | null; name: string; city: string | null; bookings: number; bookedMinor: number }>();
      for (const x of b) {
        const g = grounds.get(x.ground.name ?? '') ?? { id: x.ground.id, name: x.ground.name ?? 'Unknown ground', city: x.ground.city, bookings: 0, bookedMinor: 0 };
        g.bookings += 1;
        g.bookedMinor += x.totalMinor;
        grounds.set(x.ground.name ?? '', g);
      }
      return {
        from: rg.from,
        to: rg.to,
        currency: 'INR',
        basis: 'Paid bookings by the date they were made; refunds by the date the cancellation was requested.',
        totals: {
          bookedMinor: booked,
          refundedMinor: refunded,
          netMinor: booked - refunded,
          paidBookings: b.length,
          averageBookingMinor: b.length ? Math.round(booked / b.length) : null,
        },
        daily: rg.days.map((date) => ({
          date,
          bookedMinor: b.filter((x) => istDate(Date.parse(x.createdAt)) === date).reduce((s, x) => s + x.totalMinor, 0),
          refundedMinor: refunds.filter((x) => istDate(cancelledAt(x)) === date).reduce((s, x) => s + refundOf(x), 0),
        })),
        byGround: [...grounds.values()].sort((x, y) => y.bookedMinor - x.bookedMinor || x.name.localeCompare(y.name)).slice(0, 10),
        provider: {
          capturedMinor: all.reduce((s, x) => s + x.totalMinor, 0),
          refundedMinor: all.reduce((s, x) => s + refundOf(x), 0),
        },
      };
    },

    async pendingActions(token) {
      const perms = await requirePermission(token, 'dashboard:view');
      const t = now();
      const b = bookings();
      const items: PendingAction[] = [];
      const add = (p: Permission, item: Omit<PendingAction, 'permission'>) => perms.includes(p) && items.push({ ...item, permission: p });
      add('owners:view', { key: 'ownerApplications', severity: 'MEDIUM', label: 'Owner applications waiting for review', count: 3 });
      add('bookings:view', {
        key: 'awaitingCompletion',
        severity: 'LOW',
        label: 'Confirmed bookings whose match has ended (completion job not running)',
        count: b.filter((x) => x.status === 'CONFIRMED' && x.matchEnded).length,
      });
      add('bookings:view', {
        key: 'lapsedHolds',
        severity: 'LOW',
        label: 'Holds past expiry, not yet swept',
        count: b.filter((x) => x.status === 'PENDING_PAYMENT' && Date.parse(x.createdAt) + 10 * MIN <= t).length,
      });
      add('finance:view', { key: 'refundsAwaitingProvider', severity: 'MEDIUM', label: 'Refunds not yet confirmed by the payment provider', count: 0 });
      add('users:manage', {
        key: 'deletionRequests',
        severity: 'HIGH',
        label: 'Account deletion requests not yet processed',
        count: deletions().filter((d) => d.status === 'PENDING' || d.status === 'IN_PROGRESS').length,
      });
      add('security:view', { key: 'securityEvents', severity: 'HIGH', label: 'High or critical security events in the last 24 hours', count: 0 });
      add('security:view', { key: 'adminLockouts', severity: 'MEDIUM', label: 'Admin sign-in lockouts in the last 24 hours', count: 1 });
      return { generatedAt: iso(t), items };
    },

    async customerBookings(token, id, q) {
      await requirePermission(token, 'users:view');
      if (q.status && !BOOKING_STATUSES.includes(q.status)) throw new ApiError(422, 'Some filters are not valid.');
      const c = findCustomer(id);
      const mine = bookings()
        .filter((x) => x.customer.id === id && (!q.status || x.status === q.status))
        .sort((x, y) => y.startsAt.localeCompare(x.startsAt) || y.createdAt.localeCompare(x.createdAt));
      return { customer: { id: c.id, displayName: c.displayName }, ...page(mine, q) };
    },

    async customerTransactions(token, id, q) {
      await requirePermission(token, 'finance:view');
      const c = findCustomer(id);
      const paid = bookings().filter((x) => x.customer.id === id && PAID.includes(x.status));
      const tx: CustomerTransaction[] = [
        ...paid.map((x): CustomerTransaction => ({
          kind: 'PAYMENT',
          id: `o-${x.id}`,
          bookingId: x.id,
          amountMinor: x.totalMinor,
          status: 'CAPTURED',
          reference: `order_SIM${x.id.slice(-8)}`,
          at: x.createdAt,
        })),
        ...paid
          .filter((x) => x.status === 'CANCELLED')
          .map((x): CustomerTransaction => ({
            kind: 'REFUND',
            id: `r-${x.id}`,
            bookingId: x.id,
            amountMinor: refundOf(x),
            status: 'PROCESSED',
            reference: `evt_SIM${x.id.slice(-8)}`,
            at: iso(cancelledAt(x)),
          })),
      ].sort((a, b) => (b.at ?? '').localeCompare(a.at ?? '') || a.id.localeCompare(b.id));
      return {
        customer: { id: c.id, displayName: c.displayName },
        totals: {
          paidMinor: tx.filter((x) => x.kind === 'PAYMENT').reduce((s, x) => s + x.amountMinor, 0),
          refundedMinor: tx.filter((x) => x.kind === 'REFUND').reduce((s, x) => s + x.amountMinor, 0),
        },
        ...page(tx, q),
      };
    },

    async deletionRequests(token, q) {
      await requirePermission(token, 'users:manage');
      if (q.status && !DELETION_STATUSES.includes(q.status)) throw new ApiError(422, 'Some filters are not valid.');
      const all = deletions().filter((d) => !q.status || d.status === q.status);
      return { open: all.filter((d) => d.status === 'PENDING' || d.status === 'IN_PROGRESS').length, ...page(all, q) };
    },

    async customerActivity(token, q) {
      await requirePermission(token, 'audit:view');
      if (q.kind && !ACTIVITY_KINDS.includes(q.kind)) throw new ApiError(422, 'Some filters are not valid.');
      const rg = range(q);
      const names = new Map(customers().map((c) => [c.id, c.displayName]));
      const entries: { kind: ActivityEntry['kind']; at: number; summary: string; customerId: string; ref: ActivityEntry['ref'] }[] = [];
      for (const c of customers()) {
        entries.push({ kind: 'SIGN_IN', at: Date.parse(c.createdAt), summary: 'Signed in on Android (app 1.0)', customerId: c.id, ref: null });
        if (c.lastSeenAt) entries.push({ kind: 'SIGN_IN', at: Date.parse(c.lastSeenAt), summary: 'Signed in on Android (app 1.0)', customerId: c.id, ref: null });
        if (c.status !== 'ACTIVE') entries.push({ kind: 'SIGN_OUT', at: Date.parse(c.createdAt) + DAY, summary: 'Session ended on Android', customerId: c.id, ref: null });
      }
      for (const d of deletions()) {
        entries.push({ kind: 'PRIVACY', at: Date.parse(d.requestedAt), summary: `Deletion request ${d.status.toLowerCase().replace('_', ' ')}`, customerId: d.customer.id, ref: null });
      }
      for (const b of bookings()) {
        for (const h of timeline(b)) {
          const by = h.status === 'EXPIRED' || h.status === 'COMPLETED' ? ' (system)' : '';
          entries.push({
            kind: 'BOOKING',
            at: h.at,
            summary: `Booking ${h.status.toLowerCase().replace('_', ' ')}${by}`,
            customerId: b.customer.id,
            ref: { type: 'booking', id: b.id },
          });
        }
      }
      const matches = entries
        .filter((e) => (!q.customer || e.customerId === q.customer) && (!q.kind || e.kind === q.kind) && e.at <= now() && inRange(e.at, rg))
        .sort((a, b) => b.at - a.at || a.kind.localeCompare(b.kind))
        .map(
          (e): ActivityEntry => ({
            kind: e.kind,
            at: iso(e.at),
            summary: e.summary,
            customer: { id: e.customerId, displayName: names.get(e.customerId) ?? 'Unknown' },
            ref: e.ref,
          }),
        );
      return { from: rg.from, to: rg.to, ...page(matches, q, 50) };
    },
  };
}
