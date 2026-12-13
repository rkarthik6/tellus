import type { Page } from '../types/admin';
import type { AdminBookingOpsApi, ConflictReport, ManualBooking, RescheduleEntry } from '../types/bookingOps';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

/** HTTP adapter for the phase 6 monitors (backend/app/admin_data_api.py, migration 0035). */
export function createLiveBookingOps(call: Call): AdminBookingOpsApi {
  return {
    reschedules: (token, q) =>
      call<Page<RescheduleEntry>>('GET', '/bookings/reschedules', { token, query: { q: q.q?.trim(), limit: q.limit, offset: q.offset } }),
    manualBookings: (token, q) =>
      call<Page<ManualBooking>>('GET', '/bookings/manual', { token, query: { q: q.q?.trim(), limit: q.limit, offset: q.offset } }),
    bookingConflicts: (token) => call<ConflictReport>('GET', '/bookings/conflicts', { token }),
  };
}
