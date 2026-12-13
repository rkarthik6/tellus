import type {
  ActivityEntry,
  AdminDataApi,
  BookingAnalytics,
  CustomerBookingsPage,
  CustomerTransactionsPage,
  DeletionRequest,
  PendingActions,
  RevenueAnalytics,
  BookingDetail, BookingSummary, CustomerDetail, CustomerSummary, DashboardMetrics, ExpiredHold, MatchSession, Page,
} from '../types/admin';
import { createHttp } from './http';
import { createLiveBookingOps } from './liveBookingOps';
import { createLiveMarketing, createLiveSupport } from './liveEngagement';
import { createLiveFinance } from './liveFinance';
import { createLivePartners } from './livePartners';
import { createLivePlatform } from './livePlatform';
import { createLiveReports } from './liveReports';
import { createLiveSecurity } from './liveSecurity';

/** HTTP adapter for /api/v1/admin data endpoints (backend/app/admin_data_api.py). */
export function createLiveAdminData(baseUrl: string): AdminDataApi {
  const call = createHttp(baseUrl, '/api/v1/admin');
  return {
    ...createLiveBookingOps(call),
    ...createLiveMarketing(call),
    ...createLiveSupport(call),
    ...createLiveFinance(call),
    ...createLivePartners(call),
    ...createLivePlatform(call),
    ...createLiveReports(call),
    ...createLiveSecurity(call),
    dashboard: (token) => call<DashboardMetrics>('GET', '/dashboard', { token }),
    customers: (token, query) =>
      call<Page<CustomerSummary>>('GET', '/users', {
        token,
        query: { q: query.q?.trim(), status: query.status, limit: query.limit, offset: query.offset },
      }),
    customer: (token, id) => call<CustomerDetail>('GET', `/users/${encodeURIComponent(id)}`, { token }),
    bookings: (token, query) =>
      call<Page<BookingSummary>>('GET', '/bookings', {
        token,
        query: { view: query.view, q: query.q?.trim(), status: query.status, from: query.from, to: query.to, limit: query.limit, offset: query.offset },
      }),
    booking: (token, id) => call<BookingDetail>('GET', `/bookings/${encodeURIComponent(id)}`, { token }),
    expiredHolds: (token, query) =>
      call<Page<ExpiredHold> & { lapsed: number }>('GET', '/bookings/expired-holds', {
        token,
        query: { from: query.from, to: query.to, limit: query.limit, offset: query.offset },
      }),
    matchSession: (token, bookingId) => call<MatchSession>('GET', `/bookings/${encodeURIComponent(bookingId)}/session`, { token }),
    bookingAnalytics: (token, r) => call<BookingAnalytics>('GET', '/analytics/bookings', { token, query: { from: r.from, to: r.to } }),
    revenueAnalytics: (token, r) => call<RevenueAnalytics>('GET', '/analytics/revenue', { token, query: { from: r.from, to: r.to } }),
    pendingActions: (token) => call<PendingActions>('GET', '/pending-actions', { token }),
    customerBookings: (token, id, q) =>
      call<CustomerBookingsPage>('GET', `/users/${encodeURIComponent(id)}/bookings`, {
        token,
        query: { status: q.status, limit: q.limit, offset: q.offset },
      }),
    customerTransactions: (token, id, q) =>
      call<CustomerTransactionsPage>('GET', `/users/${encodeURIComponent(id)}/transactions`, { token, query: { limit: q.limit, offset: q.offset } }),
    deletionRequests: (token, q) =>
      call<Page<DeletionRequest> & { open: number }>('GET', '/deletion-requests', {
        token,
        query: { status: q.status, limit: q.limit, offset: q.offset },
      }),
    customerActivity: (token, q) =>
      call<Page<ActivityEntry> & { from: string; to: string }>('GET', '/customer-activity', {
        token,
        query: { customer: q.customer, kind: q.kind, from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
  };
}
