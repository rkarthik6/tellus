/** Phase 6 monitors, ADM-047–049 (backend/database/admin_booking_ops.sql). Read-only. */
import type { BookingStatus, BookingSummary, Page } from './admin';

export interface SlotRef {
  id: string;
  startsAt: string;
  endsAt: string;
  area: { id: string; name: string };
  ground: { id: string | null; name: string | null };
}

export interface RescheduleEntry {
  id: string;
  status: string;
  booking: { id: string; status: BookingStatus; teamName: string | null; totalMinor: number; customer: { id: string; displayName: string } };
  from: SlotRef | null;
  to: SlotRef | null;
}

export interface ManualBooking extends BookingSummary {
  /** What ground staff typed for the walk-in or phone customer. */
  customerLabel: string;
  staff: { id: string; displayName: string };
}

export type ConflictCode = 'CLOSURE_OVERLAP' | 'INACTIVE_GROUND' | 'RIGHTS_MISSING' | 'RIGHTS_STALE' | 'UNPAID_PAST_START' | 'LAPSED_HOLDS';

export interface ConflictCheck {
  code: ConflictCode;
  severity: 'HIGH' | 'MEDIUM' | 'LOW';
  title: string;
  help: string;
  count: number;
  /** Up to 50 bookings; `detail` explains why this one is listed. */
  items: (BookingSummary & { detail?: string })[];
}

export interface ConflictReport {
  checkedAt: string;
  checks: ConflictCheck[];
}

export interface SearchPage {
  q?: string;
  limit?: number;
  offset?: number;
}

export interface AdminBookingOpsApi {
  reschedules(token: string, query: SearchPage): Promise<Page<RescheduleEntry>>;
  manualBookings(token: string, query: SearchPage): Promise<Page<ManualBooking>>;
  bookingConflicts(token: string): Promise<ConflictReport>;
}
