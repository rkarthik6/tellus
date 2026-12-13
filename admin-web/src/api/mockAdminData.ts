/**
 * SIMULATED /api/v1/admin data endpoints — local development only.
 *
 * Deterministic fictional customers and bookings. Enforces the same rules as the database
 * gateways (backend/database/admin_access.sql): permission per endpoint, masked contacts in
 * lists, money only with finance:view, literal search, limit 1–100.
 */
import type { Permission } from '../permissions/roles';
import type { AdminAuthApi } from '../types/auth';
import {
  BOOKING_STATUSES,
  type AdminDataApi,
  type BookingStatus,
  type CustomerBooking,
  type CustomerDetail,
  type CustomerStatus,
  type CustomerSummary,
  type DashboardMetrics,
} from '../types/admin';
import { ApiError } from './errors';
import { createMockBookingOps } from './mockBookingOps';
import { createMockMarketing, createMockSupport } from './mockEngagement';
import { createMockFinance } from './mockFinance';
import { createMockBookings } from './mockBookings';
import { createMockInsights } from './mockInsights';
import { createMockPartners } from './mockPartners';
import { createMockPlatform } from './mockPlatform';
import { createMockReports } from './mockReports';
import { createMockSecurity } from './mockSecurity';

const FIRST = ['Aarav', 'Diya', 'Ishaan', 'Kavya', 'Rohan', 'Sneha', 'Vihaan', 'Ananya', 'Arjun', 'Priya', 'Karthik', 'Meera', 'Nikhil', 'Pooja', 'Sanjay', 'Tara'];
const LAST = ['Iyer', 'Reddy', 'Nair', 'Sharma', 'Menon', 'Rao', 'Pillai', 'Gupta', 'Das', 'Kulkarni'];
const GROUNDS = ['Sample Willow Park', 'Sample Riverside Oval', 'Sample Lakeview Nets', 'Sample Hilltop Turf'];
const FORMATS = ['T10', 'T20', 'ODI'];
const DAY = 86_400_000;

export function maskEmail(email: string | null): string | null {
  if (!email || !email.includes('@')) return null;
  const [local, domain] = email.split('@') as [string, string];
  return `${local.slice(0, 2)}${'•'.repeat(Math.max(local.length - 2, 3))}@${domain}`;
}

export function maskPhone(phone: string | null): string | null {
  if (!phone) return null;
  return `${phone.slice(0, 3)}${'•'.repeat(Math.max(phone.length - 7, 3))}${phone.slice(-4)}`;
}

export interface MockCustomer extends Omit<CustomerDetail, 'bookingSummary' | 'recentBookings' | 'devices'> {
  bookings: CustomerBooking[];
  activeDevices: number;
  lastSeenAt: string | null;
}

/** Small seeded PRNG so the simulated data is identical on every load. */
function rng(seed: number) {
  let s = seed;
  return () => {
    s = (s * 1_103_515_245 + 12_345) % 2_147_483_648;
    return s / 2_147_483_648;
  };
}

function iso(ms: number) {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function buildMockCustomers(now = Date.now(), count = 64): MockCustomer[] {
  const rand = rng(2026);
  const pick = <T,>(xs: T[]) => xs[Math.floor(rand() * xs.length)]!;
  const customers: MockCustomer[] = [];
  for (let i = 0; i < count; i++) {
    const first = FIRST[i % FIRST.length]!;
    const last = pick(LAST);
    const createdAt = now - Math.floor(rand() * 120 * DAY) - i * 3_600_000;
    const status: CustomerStatus = i % 17 === 5 ? 'SUSPENDED' : i % 23 === 7 ? 'DELETED' : i % 29 === 11 ? 'INACTIVE' : 'ACTIVE';
    const bookings: CustomerBooking[] = [];
    const n = Math.floor(rand() * 7);
    for (let b = 0; b < n; b++) {
      const created = createdAt + Math.floor(rand() * Math.max(now - createdAt, DAY));
      const starts = created + Math.floor(rand() * 10 * DAY) + 2 * 3_600_000;
      const statusRoll = rand();
      const bs: BookingStatus =
        starts > now ? (statusRoll < 0.8 ? 'CONFIRMED' : 'PENDING_PAYMENT') : statusRoll < 0.6 ? 'COMPLETED' : statusRoll < 0.8 ? 'CANCELLED' : 'EXPIRED';
      bookings.push({
        id: `00000000-0000-4000-9000-${String(i * 7 + b + 1).padStart(12, '0')}`,
        status: bs,
        totalMinor: (12 + Math.floor(rand() * 30)) * 10_000,
        createdAt: iso(created),
        startsAt: iso(starts),
        endsAt: iso(starts + 3 * 3_600_000),
        groundName: pick(GROUNDS),
        format: pick(FORMATS),
      });
    }
    bookings.sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    customers.push({
      id: `00000000-0000-4000-8000-${String(i + 1).padStart(12, '0')}`,
      displayName: `${first} ${last}`,
      email: `${first}.${last}${i}@example.test`.toLowerCase(),
      phone: i % 4 === 3 ? null : `+919${String(800_000_000 + i * 7_919).padStart(9, '0')}`,
      status,
      createdAt: iso(createdAt),
      roles: ['CUSTOMER'],
      bookings,
      activeDevices: status === 'ACTIVE' ? 1 + (i % 2) : 0,
      lastSeenAt: status === 'ACTIVE' ? iso(now - Math.floor(rand() * 5 * DAY)) : null,
    });
  }
  return customers.sort((a, b) => b.createdAt.localeCompare(a.createdAt) || a.id.localeCompare(b.id));
}

const istDate = (ms: number) => new Date(ms + 5.5 * 3_600_000).toISOString().slice(0, 10);

export function createMockAdminData(auth: AdminAuthApi, now: () => number = Date.now): AdminDataApi {
  let data: MockCustomer[] | null = null;
  const customers = () => (data ??= buildMockCustomers(now()));

  async function requirePermission(token: string, permission: Permission): Promise<Permission[]> {
    const profile = await auth.me(token);
    if (!profile.permissions.includes(permission)) throw new ApiError(403, 'You do not have permission to do this.');
    return profile.permissions;
  }

  const { summaries, ...bookingsApi } = createMockBookings(customers, requirePermission, now);
  const partnersApi = createMockPartners(requirePermission, now);

  return {
    ...bookingsApi,
    ...createMockInsights(customers, summaries, requirePermission, now),
    ...createMockBookingOps(summaries, requirePermission, now),
    ...createMockReports(summaries, requirePermission, now),
    ...createMockSecurity(auth, requirePermission, now),
    ...createMockFinance(summaries, requirePermission, now),
    ...partnersApi,
    ...createMockMarketing(requirePermission, now, partnersApi),
    ...createMockSupport(requirePermission, now, { summaries, groundsApi: partnersApi, me: (token) => auth.me(token) }),
    ...createMockPlatform(requirePermission, now),
    async dashboard(token): Promise<DashboardMetrics> {
      const permissions = await requirePermission(token, 'dashboard:view');
      const all = customers();
      const bookings = all.flatMap((c) => c.bookings);
      const t = now();
      const today = istDate(t);
      const byStatus = Object.fromEntries(BOOKING_STATUSES.map((s) => [s, bookings.filter((b) => b.status === s).length])) as Record<BookingStatus, number>;
      const last14Days = Array.from({ length: 14 }, (_, i) => {
        const date = istDate(t - (13 - i) * DAY);
        return { date, count: bookings.filter((b) => istDate(Date.parse(b.createdAt)) === date).length };
      });
      const confirmed = bookings.filter((b) => b.status === 'CONFIRMED' || b.status === 'COMPLETED').reduce((s, b) => s + b.totalMinor, 0);
      const refunded = bookings.filter((b) => b.status === 'CANCELLED').reduce((s, b) => s + Math.round(b.totalMinor * 0.9), 0);
      return {
        generatedAt: iso(t),
        customers: {
          total: all.filter((c) => c.status !== 'DELETED').length,
          active: all.filter((c) => c.status === 'ACTIVE').length,
          suspended: all.filter((c) => c.status === 'SUSPENDED').length,
          newLast7Days: all.filter((c) => Date.parse(c.createdAt) >= t - 7 * DAY).length,
        },
        bookings: {
          today: bookings.filter((b) => istDate(Date.parse(b.createdAt)) === today).length,
          upcoming: bookings.filter((b) => b.status === 'CONFIRMED' && b.startsAt && Date.parse(b.startsAt) > t).length,
          byStatus,
          last14Days,
        },
        venues: { grounds: GROUNDS.length, organizations: 3 },
        money: permissions.includes('finance:view')
          ? { currency: 'INR', confirmedBookingMinor: confirmed, capturedMinor: confirmed + refunded, refundedMinor: refunded }
          : null,
      };
    },

    async customers(token, query) {
      await requirePermission(token, 'users:view');
      const limit = Math.min(Math.max(query.limit ?? 25, 1), 100);
      const offset = Math.max(query.offset ?? 0, 0);
      const q = query.q?.trim().toLowerCase() ?? '';
      if (q.length > 100) throw new ApiError(422, 'Some filters are not valid.');
      const matches = customers().filter(
        (c) =>
          (!query.status || c.status === query.status) &&
          (!q || c.displayName.toLowerCase().includes(q) || (c.email ?? '').includes(q) || (c.phone ?? '').includes(q) || c.id === q),
      );
      const items: CustomerSummary[] = matches.slice(offset, offset + limit).map((c) => ({
        id: c.id,
        displayName: c.displayName,
        email: maskEmail(c.email),
        phone: maskPhone(c.phone),
        status: c.status,
        createdAt: c.createdAt,
        bookings: c.bookings.length,
        lastBookingAt: c.bookings[0]?.createdAt ?? null,
      }));
      return { total: matches.length, limit, offset, items };
    },

    async customer(token, id) {
      await requirePermission(token, 'users:view');
      const c = customers().find((x) => x.id === id);
      if (!c) throw new ApiError(404, 'Customer not found');
      const byStatus: Partial<Record<BookingStatus, number>> = {};
      for (const b of c.bookings) byStatus[b.status] = (byStatus[b.status] ?? 0) + 1;
      return {
        id: c.id,
        displayName: c.displayName,
        email: c.email,
        phone: c.phone,
        status: c.status,
        createdAt: c.createdAt,
        roles: c.roles,
        devices: { active: c.activeDevices, lastSeenAt: c.lastSeenAt },
        bookingSummary: {
          total: c.bookings.length,
          byStatus,
          confirmedMinor: c.bookings.filter((b) => b.status === 'CONFIRMED' || b.status === 'COMPLETED').reduce((s, b) => s + b.totalMinor, 0),
        },
        recentBookings: c.bookings.slice(0, 10),
      };
    },
  };
}
