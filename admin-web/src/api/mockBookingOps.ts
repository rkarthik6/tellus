/**
 * SIMULATED phase 6 monitors (ADM-047–049), for local development only.
 *
 * Derived from the simulated bookings so links resolve. Mirrors backend/database/admin_booking_ops.sql:
 * - every endpoint needs bookings:view;
 * - reschedules stay on the same ground; manual bookings carry a staff-entered label;
 * - the conflict report always returns the same six checks.
 */
import type { Permission } from '../permissions/roles';
import type { BookingSummary, Page } from '../types/admin';
import type { AdminBookingOpsApi, ConflictCheck, ManualBooking, RescheduleEntry, SlotRef } from '../types/bookingOps';
import { ApiError } from './errors';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const DAY = 86_400_000;
const STAFF = ['Sample Ground Manager', 'Sample Front Desk'];
const WALK_INS = ['Walk-in: Ravi (phone)', 'Corporate team, paid at counter', 'Walk-in: school coach', 'Phone booking: Meera'];
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');

function page<T>(items: T[], q: { limit?: number; offset?: number }): Page<T> {
  const limit = Math.min(Math.max(q.limit ?? 25, 1), 100);
  const offset = Math.max(q.offset ?? 0, 0);
  return { total: items.length, limit, offset, items: items.slice(offset, offset + limit) };
}

function matches(b: BookingSummary, q: string | undefined, extra = ''): boolean {
  const s = q?.trim().toLowerCase();
  if (!s) return true;
  if (s.length > 100) throw new ApiError(422, 'search too long');
  return [b.customer.displayName, b.teamName ?? '', b.ground.name ?? '', extra].some((v) => v.toLowerCase().includes(s)) || b.id === s;
}

function slot(b: BookingSummary, shiftMs: number): SlotRef {
  return {
    id: `${b.ground.id}|${shiftMs}`,
    startsAt: iso(Date.parse(b.startsAt) + shiftMs),
    endsAt: iso(Date.parse(b.endsAt) + shiftMs),
    area: b.area,
    ground: { id: b.ground.id, name: b.ground.name },
  };
}

export function createMockBookingOps(summaries: () => BookingSummary[], requirePermission: RequirePermission, now: () => number): AdminBookingOpsApi {
  const rescheduled = () => summaries().filter((b, i) => b.status === 'CONFIRMED' && i % 5 === 0);
  const manual = (): ManualBooking[] =>
    summaries()
      .filter((_, i) => i % 7 === 3)
      .map((b, i) => ({ ...b, customerLabel: WALK_INS[i % WALK_INS.length]!, staff: { id: `staff-${i % 2}`, displayName: STAFF[i % 2]! } }));

  return {
    async reschedules(token, q) {
      await requirePermission(token, 'bookings:view');
      const items: RescheduleEntry[] = rescheduled()
        .filter((b) => matches(b, q.q))
        .map((b) => ({
          id: `rs-${b.id}`,
          status: 'COMPLETED',
          booking: { id: b.id, status: b.status, teamName: b.teamName, totalMinor: b.totalMinor, customer: b.customer },
          from: slot(b, -DAY),
          to: slot(b, 0),
        }))
        .sort((x, y) => y.to!.startsAt.localeCompare(x.to!.startsAt));
      return page(items, q);
    },
    async manualBookings(token, q) {
      await requirePermission(token, 'bookings:view');
      const items = manual()
        .filter((b) => matches(b, q.q, b.customerLabel))
        .sort((x, y) => y.startsAt.localeCompare(x.startsAt));
      return page(items, q);
    },
    async bookingConflicts(token) {
      await requirePermission(token, 'bookings:view');
      const t = now();
      const upcomingLive = summaries().filter((b) => (b.status === 'CONFIRMED' || b.status === 'PENDING_PAYMENT') && Date.parse(b.endsAt) > t);
      const overlap = upcomingLive.slice(0, 1).map((b) => ({ ...b, detail: 'Sample: outfield re-turfing' }));
      const unpaid = summaries().filter((b) => b.status === 'PENDING_PAYMENT' && Date.parse(b.startsAt) <= t).slice(0, 50);
      const check = (code: ConflictCheck['code'], severity: ConflictCheck['severity'], title: string, help: string, items: ConflictCheck['items'], count = items.length): ConflictCheck =>
        ({ code, severity, title, help, count, items });
      return {
        checkedAt: iso(t),
        checks: [
          check('CLOSURE_OVERLAP', 'HIGH', 'Booking overlaps an active closure', 'The ground or area was closed after this booking was made. Contact the customer or release the closure.', overlap),
          check('INACTIVE_GROUND', 'HIGH', 'Upcoming booking on an inactive ground', 'Customers can still turn up for these. Reactivate the ground or contact the customer.', []),
          check('RIGHTS_MISSING', 'HIGH', 'Confirmed booking holds no side', 'The slot is not reserved for this booking, so someone else could book it. Escalate to engineering.', []),
          check('RIGHTS_STALE', 'MEDIUM', 'Ended booking still blocks the slot', 'A cancelled or expired booking still holds a side, so customers cannot book it. Escalate to engineering.', []),
          check('UNPAID_PAST_START', 'MEDIUM', 'Unpaid booking whose match has started', 'Payment never completed and the hold was not swept. These expire when the hold sweeper runs.', unpaid),
          check('LAPSED_HOLDS', 'LOW', 'Holds past expiry, not yet swept', 'Listed on Expired booking holds (ADM-046). They release when the sweeper runs.', [], 2),
        ],
      };
    },
  };
}
