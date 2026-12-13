/** Shapes returned by /api/v1/admin/* data endpoints (backend/database/admin_access.sql). */
import type { AdminBookingOpsApi } from './bookingOps';
import type { AdminMarketingApi, AdminSupportApi } from './engagement';
import type { AdminFinanceApi } from './finance';
import type { AdminPartnersApi } from './partners';
import type { AdminPlatformApi } from './platform';
import type { AdminReportsApi } from './reports';
import type { AdminSecurityApi } from './security';

export type BookingStatus = 'PENDING_PAYMENT' | 'CONFIRMED' | 'COMPLETED' | 'CANCELLED' | 'EXPIRED';
export type CustomerStatus = 'ACTIVE' | 'INACTIVE' | 'SUSPENDED' | 'DELETED';

export const BOOKING_STATUSES: BookingStatus[] = ['PENDING_PAYMENT', 'CONFIRMED', 'COMPLETED', 'CANCELLED', 'EXPIRED'];
export const CUSTOMER_STATUSES: CustomerStatus[] = ['ACTIVE', 'INACTIVE', 'SUSPENDED', 'DELETED'];

export interface DashboardMetrics {
  generatedAt: string;
  customers: { total: number; active: number; suspended: number; newLast7Days: number };
  bookings: {
    today: number;
    upcoming: number;
    byStatus: Record<BookingStatus, number>;
    last14Days: { date: string; count: number }[];
  };
  venues: { grounds: number; organizations: number };
  /** Null unless the admin holds finance:view. Amounts are integer paise. */
  money: { currency: 'INR'; confirmedBookingMinor: number; capturedMinor: number; refundedMinor: number } | null;
}

export interface CustomerSummary {
  id: string;
  displayName: string;
  /** Masked, e.g. "as•••••@example.com". */
  email: string | null;
  /** Masked, e.g. "+91••••••1234". */
  phone: string | null;
  status: CustomerStatus;
  createdAt: string;
  bookings: number;
  lastBookingAt: string | null;
}

export interface Page<T> {
  total: number;
  limit: number;
  offset: number;
  items: T[];
}

export interface CustomerQuery {
  q?: string;
  status?: CustomerStatus | null;
  limit?: number;
  offset?: number;
}

export interface CustomerBooking {
  id: string;
  status: BookingStatus;
  totalMinor: number;
  createdAt: string;
  startsAt: string | null;
  endsAt: string | null;
  groundName: string | null;
  format: string | null;
}

export interface CustomerDetail {
  id: string;
  displayName: string;
  /** Unmasked. Every view is written to the audit log. */
  email: string | null;
  phone: string | null;
  status: CustomerStatus;
  createdAt: string;
  roles: string[];
  devices: { active: number; lastSeenAt: string | null };
  bookingSummary: { total: number; byStatus: Partial<Record<BookingStatus, number>>; confirmedMinor: number };
  recentBookings: CustomerBooking[];
}

/** Contract for /api/v1/admin data endpoints. Implemented by the live and simulated adapters. */
export interface AdminDataApi extends AdminBookingsApi, AdminBookingOpsApi, AdminFinanceApi, AdminInsightsApi, AdminMarketingApi, AdminPartnersApi, AdminPlatformApi, AdminReportsApi, AdminSecurityApi, AdminSupportApi {
  dashboard(token: string): Promise<DashboardMetrics>;
  customers(token: string, query: CustomerQuery): Promise<Page<CustomerSummary>>;
  customer(token: string, id: string): Promise<CustomerDetail>;
}

// ---------- bookings (slice 5.2) ----------

export type BookingView = 'ALL' | 'UPCOMING' | 'COMPLETED' | 'CANCELLED';
export type BookingSide = 'TEAM_A' | 'TEAM_B' | 'FULL';

export interface BookingSummary {
  id: string;
  status: BookingStatus;
  totalMinor: number;
  createdAt: string;
  customer: { id: string; displayName: string };
  startsAt: string;
  endsAt: string;
  /** The match has finished. CONFIRMED + matchEnded means the completion job hasn't run yet. */
  matchEnded: boolean;
  ground: { id: string | null; name: string | null; city: string | null };
  area: { id: string; name: string };
  side: BookingSide | null;
  teamName: string | null;
  ballType: string;
  format: string;
}

export interface BookingQuery {
  view?: BookingView;
  q?: string;
  status?: BookingStatus | null;
  /** Match start date in India time, YYYY-MM-DD. */
  from?: string | null;
  to?: string | null;
  limit?: number;
  offset?: number;
}

export interface BookingDetail extends Omit<BookingSummary, 'customer'> {
  customer: { id: string; displayName: string; email: string | null; phone: string | null; status: CustomerStatus };
  sessionId: string;
  hold: { id: string; status: string; expiresAt: string } | null;
  price: {
    lines: { description: string; amountMinor: number }[];
    snapshot: { version: number; totalMinor: number; policyVersion: number | null; cancellationPolicy: unknown } | null;
  };
  statusHistory: { status: string; changedAt: string; actor: string }[];
  cancellation: { requestedAt: string; refundMinor: number; reason: string | null } | null;
  reschedules: { id: string; status: string; from: { startsAt: string; endsAt: string } | null; to: { startsAt: string; endsAt: string } | null }[];
  payment: {
    orders: {
      id: string;
      status: string;
      amountMinor: number;
      /** Null without finance:view. */
      providerOrderId: string | null;
      attempts: { status: string; amountMinor: number; providerPaymentId: string | null }[];
    }[];
    capturedMinor: number;
    refundedMinor: number;
    /** Null without finance:view. */
    refunds: { id: string; amountMinor: number; status: string | null; updatedAt: string | null }[] | null;
    financeDetail: boolean;
  } | null;
}

export interface ExpiredHold {
  id: string;
  /** LAPSED: past expiry but not yet swept to EXPIRED. */
  status: 'EXPIRED' | 'LAPSED';
  expiresAt: string;
  customer: { id: string; displayName: string };
  ground: { id: string | null; name: string | null };
  area: { id: string; name: string };
  startsAt: string;
  endsAt: string;
  side: BookingSide | null;
  format: string;
  totalMinor: number;
  teamName: string | null;
  booking: { id: string; status: BookingStatus } | null;
}

export interface HoldQuery {
  from?: string | null;
  to?: string | null;
  limit?: number;
  offset?: number;
}

export interface MatchSession {
  id: string;
  bookingId: string;
  active: boolean;
  startsAt: string;
  endsAt: string;
  ballType: string;
  format: string;
  ground: { id: string | null; name: string | null; city: string | null };
  area: { id: string; name: string };
  resources: { required: number; allocated: number };
  sides: { side: 'TEAM_A' | 'TEAM_B'; holder: { bookingId: string; status: BookingStatus; customerName: string; teamName: string | null } | null }[];
  bookings: BookingSummary[];
}

export interface AdminBookingsApi {
  bookings(token: string, query: BookingQuery): Promise<Page<BookingSummary>>;
  booking(token: string, id: string): Promise<BookingDetail>;
  expiredHolds(token: string, query: HoldQuery): Promise<Page<ExpiredHold> & { lapsed: number }>;
  matchSession(token: string, bookingId: string): Promise<MatchSession>;
}

// ---------- insights and customer follow-ups (slice 5.8, backend/database/admin_insights.sql) ----------

/** India dates, YYYY-MM-DD. Both optional: the server defaults to the last 30 days and allows at most 366. */
export interface DateRange {
  from?: string | null;
  to?: string | null;
}

export interface BookingAnalytics {
  from: string;
  to: string;
  totals: {
    created: number;
    paid: number;
    cancelled: number;
    expired: number;
    /** Paid ÷ created, 0–1. Null when nothing was created. */
    paymentRate: number | null;
    /** Cancelled ÷ paid, 0–1. Null when nothing was paid. */
    cancellationRate: number | null;
  };
  daily: { date: string; created: number; paid: number; cancelled: number }[];
  byStatus: Record<BookingStatus, number>;
  /** Top 10 grounds by paid bookings. */
  byGround: { id: string | null; name: string; city: string | null; created: number; paid: number }[];
  /** Paid bookings only, below. */
  byFormat: Record<string, number>;
  byBallType: Record<string, number>;
  bySide: Record<string, number>;
  byStartHour: { hour: number; count: number }[];
  leadTime: { bucket: string; count: number }[];
}

export interface RevenueAnalytics {
  from: string;
  to: string;
  currency: 'INR';
  basis: string;
  totals: { bookedMinor: number; refundedMinor: number; netMinor: number; paidBookings: number; averageBookingMinor: number | null };
  daily: { date: string; bookedMinor: number; refundedMinor: number }[];
  byGround: { id: string | null; name: string; city: string | null; bookings: number; bookedMinor: number }[];
  /** All time. The provider tables store no dates yet. */
  provider: { capturedMinor: number; refundedMinor: number };
}

export type PendingActionKey =
  | 'ownerApplications'
  | 'awaitingCompletion'
  | 'lapsedHolds'
  | 'refundsAwaitingProvider'
  | 'deletionRequests'
  | 'securityEvents'
  | 'adminLockouts';

export interface PendingAction {
  key: PendingActionKey;
  permission: string;
  severity: 'LOW' | 'MEDIUM' | 'HIGH';
  label: string;
  count: number;
}

export interface PendingActions {
  generatedAt: string;
  /** Only the items the admin holds the permission for. */
  items: PendingAction[];
}

export interface CustomerBookingsPage extends Page<BookingSummary> {
  customer: { id: string; displayName: string };
}

export interface CustomerTransaction {
  kind: 'PAYMENT' | 'REFUND';
  id: string;
  bookingId: string;
  amountMinor: number;
  status: string;
  /** Provider order id (payments) or provider event id (refunds). */
  reference: string | null;
  at: string | null;
}

export interface CustomerTransactionsPage extends Page<CustomerTransaction> {
  customer: { id: string; displayName: string };
  totals: { paidMinor: number; refundedMinor: number };
}

export type DeletionStatus = 'PENDING' | 'IN_PROGRESS' | 'COMPLETED' | 'REJECTED';
export const DELETION_STATUSES: DeletionStatus[] = ['PENDING', 'IN_PROGRESS', 'COMPLETED', 'REJECTED'];

export interface DeletionRequest {
  id: string;
  status: DeletionStatus;
  requestedAt: string;
  scheduledAt: string | null;
  completedAt: string | null;
  customer: { id: string; displayName: string; status: CustomerStatus };
  actions: number;
}

export type ActivityKind = 'SIGN_IN' | 'SIGN_OUT' | 'BOOKING' | 'PRIVACY' | 'ADMIN_VIEW';
export const ACTIVITY_KINDS: ActivityKind[] = ['SIGN_IN', 'SIGN_OUT', 'BOOKING', 'PRIVACY', 'ADMIN_VIEW'];

export interface ActivityEntry {
  kind: ActivityKind;
  at: string;
  summary: string;
  customer: { id: string; displayName: string };
  ref: { type: 'booking'; id: string } | null;
}

export interface ActivityQuery extends DateRange {
  customer?: string | null;
  kind?: ActivityKind | null;
  limit?: number;
  offset?: number;
}

export interface AdminInsightsApi {
  bookingAnalytics(token: string, range: DateRange): Promise<BookingAnalytics>;
  revenueAnalytics(token: string, range: DateRange): Promise<RevenueAnalytics>;
  pendingActions(token: string): Promise<PendingActions>;
  customerBookings(token: string, id: string, query: { status?: BookingStatus | null; limit?: number; offset?: number }): Promise<CustomerBookingsPage>;
  customerTransactions(token: string, id: string, query: { limit?: number; offset?: number }): Promise<CustomerTransactionsPage>;
  deletionRequests(token: string, query: { status?: DeletionStatus | null; limit?: number; offset?: number }): Promise<Page<DeletionRequest> & { open: number }>;
  customerActivity(token: string, query: ActivityQuery): Promise<Page<ActivityEntry> & { from: string; to: string }>;
}
