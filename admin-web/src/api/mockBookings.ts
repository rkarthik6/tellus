/**
 * SIMULATED /api/v1/admin/bookings — local development only.
 *
 * Built from the same fictional customers as mockAdminData, so the customer pages and the
 * booking pages agree. Mirrors backend/database/admin_bookings.sql: bookings:view on every
 * endpoint, provider references and refunds only with finance:view, COMPLETED view includes
 * confirmed matches that have ended, LAPSED holds are past expiry but not yet swept.
 */
import type { Permission } from '../permissions/roles';
import type {
  AdminBookingsApi,
  BookingDetail,
  BookingSide,
  BookingStatus,
  BookingSummary,
  CustomerBooking,
  CustomerStatus,
  ExpiredHold,
  MatchSession,
} from '../types/admin';
import { ApiError } from './errors';
import { maskEmail, maskPhone } from './mockAdminData';

interface Owner {
  id: string;
  displayName: string;
  email: string | null;
  phone: string | null;
  status: CustomerStatus;
  bookings: CustomerBooking[];
}

interface Row {
  summary: BookingSummary;
  owner: Owner;
  sessionId: string;
}

const MIN = 60_000;
const FULL_ONLY_SINCE = Date.parse('2026-12-03T00:00:00+05:30');
const SIDES: BookingSide[] = ['TEAM_A', 'TEAM_B', 'FULL'];
const TEAMS = ['Sample Strikers', 'Sample Royals', 'Sample Warriors', 'Sample Titans', 'Sample Chargers'];
const istDate = (iso: string) => new Date(Date.parse(iso) + 330 * MIN).toISOString().slice(0, 10);
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');

function validRange(from?: string | null, to?: string | null) {
  if (from && to && to < from) throw new ApiError(422, 'Some filters are not valid.');
}

export function createMockBookings(
  owners: () => Owner[],
  requirePermission: (token: string, p: Permission) => Promise<Permission[]>,
  now: () => number,
): AdminBookingsApi & { summaries: () => BookingSummary[] } {
  let rows: Row[] | null = null;

  function all(): Row[] {
    if (rows) return rows;
    const t = now();
    rows = owners().flatMap((o, i) =>
      o.bookings.map((b, j) => {
        const n = i * 7 + j;
        const summary: BookingSummary = {
          id: b.id,
          status: b.status,
          totalMinor: b.totalMinor,
          createdAt: b.createdAt,
          customer: { id: o.id, displayName: o.displayName },
          startsAt: b.startsAt!,
          endsAt: b.endsAt!,
          matchEnded: Date.parse(b.endsAt!) <= t,
          ground: { id: `g-${b.groundName}`, name: b.groundName, city: 'Bengaluru' },
          area: { id: `a-${b.groundName}`, name: 'Main square' },
          // Full ground only since 2026-12-03; older team-side bookings stay as history.
          side: Date.parse(b.createdAt) >= FULL_ONLY_SINCE ? 'FULL' : SIDES[n % 3]!,
          teamName: TEAMS[n % TEAMS.length]!,
          ballType: n % 2 ? 'LEATHER' : 'TENNIS',
          format: b.format ?? 'T20',
        };
        return { summary, owner: o, sessionId: `${summary.ground.id}|${summary.startsAt}` };
      }),
    );
    return rows;
  }

  function find(id: string): Row {
    const r = all().find((x) => x.summary.id === id);
    if (!r) throw new ApiError(404, 'Booking not found');
    return r;
  }

  const holdsSide = (r: Row, side: 'TEAM_A' | 'TEAM_B') =>
    ['PENDING_PAYMENT', 'CONFIRMED', 'COMPLETED'].includes(r.summary.status) && (r.summary.side === side || r.summary.side === 'FULL');

  return {
    /** Not an endpoint: lets the simulated insights read the same bookings. */
    summaries: () => all().map((r) => r.summary),

    async bookings(token, query) {
      await requirePermission(token, 'bookings:view');
      validRange(query.from, query.to);
      const view = query.view ?? 'ALL';
      const q = query.q?.trim().toLowerCase() ?? '';
      if (q.length > 100) throw new ApiError(422, 'Some filters are not valid.');
      const t = now();
      const limit = Math.min(Math.max(query.limit ?? 25, 1), 100);
      const offset = Math.max(query.offset ?? 0, 0);
      const matches = all()
        .map((r) => r.summary)
        .filter((b) => {
          const start = Date.parse(b.startsAt);
          const inView =
            view === 'ALL' ||
            (view === 'UPCOMING' && b.status === 'CONFIRMED' && start > t) ||
            (view === 'COMPLETED' && (b.status === 'COMPLETED' || (b.status === 'CONFIRMED' && b.matchEnded))) ||
            (view === 'CANCELLED' && b.status === 'CANCELLED');
          const day = istDate(b.startsAt);
          return (
            inView &&
            (!query.status || b.status === query.status) &&
            (!query.from || day >= query.from) &&
            (!query.to || day <= query.to) &&
            (!q || b.id === q || b.customer.displayName.toLowerCase().includes(q) || (b.teamName ?? '').toLowerCase().includes(q) || (b.ground.name ?? '').toLowerCase().includes(q))
          );
        })
        .sort((a, b) =>
          view === 'UPCOMING' ? a.startsAt.localeCompare(b.startsAt) : b.startsAt.localeCompare(a.startsAt) || b.createdAt.localeCompare(a.createdAt),
        );
      return { total: matches.length, limit, offset, items: matches.slice(offset, offset + limit) };
    },

    async booking(token, id): Promise<BookingDetail> {
      const perms = await requirePermission(token, 'bookings:view');
      const money = perms.includes('finance:view');
      const { summary: b, owner } = find(id);
      const created = Date.parse(b.createdAt);
      const paid = b.status !== 'EXPIRED' && b.status !== 'PENDING_PAYMENT';
      const history: BookingDetail['statusHistory'] = [{ status: 'PENDING_PAYMENT', changedAt: b.createdAt, actor: 'Customer' }];
      if (paid) history.push({ status: 'CONFIRMED', changedAt: iso(created + 2 * MIN), actor: 'Customer' });
      if (b.status === 'CANCELLED') history.push({ status: 'CANCELLED', changedAt: iso(created + 26 * 60 * MIN), actor: 'Customer' });
      if (b.status === 'EXPIRED') history.push({ status: 'EXPIRED', changedAt: iso(created + 10 * MIN), actor: 'System' });
      if (b.status === 'COMPLETED') history.push({ status: 'COMPLETED', changedAt: b.endsAt, actor: 'System' });
      const refund = b.status === 'CANCELLED' ? Math.round(b.totalMinor * 0.9) : 0;
      return {
        ...b,
        customer: { id: owner.id, displayName: owner.displayName, email: maskEmail(owner.email), phone: maskPhone(owner.phone), status: owner.status },
        sessionId: `${b.ground.id}|${b.startsAt}`,
        hold: {
          id: `h-${b.id}`,
          status: paid ? 'CONSUMED' : b.status === 'EXPIRED' ? 'EXPIRED' : 'ACTIVE',
          expiresAt: iso(created + 10 * MIN),
        },
        price: {
          lines: [{ description: `Ground fee (${b.side === 'FULL' ? 'full ground' : b.side === 'TEAM_A' ? 'Team A' : 'Team B'})`, amountMinor: b.totalMinor }],
          snapshot: { version: 1, totalMinor: b.totalMinor, policyVersion: 1, cancellationPolicy: { simulated: true } },
        },
        statusHistory: history,
        cancellation: b.status === 'CANCELLED' ? { requestedAt: history.at(-1)!.changedAt, refundMinor: refund, reason: 'Change of plans' } : null,
        reschedules: [],
        payment: paid
          ? {
              orders: [
                {
                  id: `o-${b.id}`,
                  status: 'CAPTURED',
                  amountMinor: b.totalMinor,
                  providerOrderId: money ? `order_SIM${b.id.slice(-8)}` : null,
                  attempts: [{ status: 'CAPTURED', amountMinor: b.totalMinor, providerPaymentId: money ? `pay_SIM${b.id.slice(-8)}` : null }],
                },
              ],
              capturedMinor: b.totalMinor,
              refundedMinor: refund,
              refunds: money ? (refund ? [{ id: `r-${b.id}`, amountMinor: refund, status: 'PROCESSED', updatedAt: history.at(-1)!.changedAt }] : []) : null,
              financeDetail: money,
            }
          : null,
      };
    },

    async expiredHolds(token, query) {
      await requirePermission(token, 'bookings:view');
      validRange(query.from, query.to);
      const t = now();
      const limit = Math.min(Math.max(query.limit ?? 25, 1), 100);
      const offset = Math.max(query.offset ?? 0, 0);
      const items: ExpiredHold[] = all()
        .filter(({ summary: b }) => b.status === 'EXPIRED' || (b.status === 'PENDING_PAYMENT' && Date.parse(b.createdAt) + 10 * MIN <= t))
        .map(({ summary: b }): ExpiredHold => ({
          id: `h-${b.id}`,
          status: b.status === 'EXPIRED' ? 'EXPIRED' : 'LAPSED',
          expiresAt: iso(Date.parse(b.createdAt) + 10 * MIN),
          customer: b.customer,
          ground: { id: b.ground.id, name: b.ground.name },
          area: b.area,
          startsAt: b.startsAt,
          endsAt: b.endsAt,
          side: b.side,
          format: b.format,
          totalMinor: b.totalMinor,
          teamName: b.teamName,
          booking: { id: b.id, status: b.status as BookingStatus },
        }))
        .filter((h) => (!query.from || istDate(h.expiresAt) >= query.from) && (!query.to || istDate(h.expiresAt) <= query.to))
        .sort((a, b) => b.expiresAt.localeCompare(a.expiresAt));
      return { total: items.length, limit, offset, lapsed: items.filter((h) => h.status === 'LAPSED').length, items: items.slice(offset, offset + limit) };
    },

    async matchSession(token, bookingId): Promise<MatchSession> {
      await requirePermission(token, 'bookings:view');
      const row = find(bookingId);
      const same = all().filter((r) => r.sessionId === row.sessionId);
      const holder = (side: 'TEAM_A' | 'TEAM_B') => {
        const r = same.find((x) => holdsSide(x, side));
        return r ? { bookingId: r.summary.id, status: r.summary.status, customerName: r.summary.customer.displayName, teamName: r.summary.teamName } : null;
      };
      const b = row.summary;
      return {
        id: row.sessionId,
        bookingId,
        active: true,
        startsAt: b.startsAt,
        endsAt: b.endsAt,
        ballType: b.ballType,
        format: b.format,
        ground: b.ground,
        area: b.area,
        resources: { required: 1, allocated: same.some((x) => holdsSide(x, 'TEAM_A') || holdsSide(x, 'TEAM_B')) ? 1 : 0 },
        sides: [
          { side: 'TEAM_A', holder: holder('TEAM_A') },
          { side: 'TEAM_B', holder: holder('TEAM_B') },
        ],
        bookings: same.map((x) => x.summary).sort((x, y) => x.createdAt.localeCompare(y.createdAt)),
      };
    },
  };
}
