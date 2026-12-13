/** Ground owners (ADM-020–028) and grounds (ADM-029–040): backend/database/admin_partners.sql (0028). */
import type { Page } from './admin';

export type OwnerStatus = 'APPROVED' | 'SUSPENDED' | 'UNVERIFIED';
export type ApplicationStatus = 'PENDING' | 'APPROVED' | 'REJECTED' | 'SUSPENDED';
export type ApplicationDecision = 'APPROVED' | 'REJECTED' | 'SUSPENDED';
export type GroundVerification = 'PENDING' | 'APPROVED' | 'REJECTED' | 'UNREVIEWED';
export type GroundView = 'ALL' | 'PENDING' | 'INACTIVE' | 'IMAGES';
export type ClosureView = 'UPCOMING' | 'PAST' | 'RELEASED' | 'ALL';

export const OWNER_STATUSES: OwnerStatus[] = ['APPROVED', 'SUSPENDED', 'UNVERIFIED'];
export const APPLICATION_STATUSES: ApplicationStatus[] = ['PENDING', 'APPROVED', 'REJECTED', 'SUSPENDED'];
export const GROUND_VERIFICATIONS: GroundVerification[] = ['PENDING', 'APPROVED', 'REJECTED', 'UNREVIEWED'];
export const CLOSURE_VIEWS: ClosureView[] = ['UPCOMING', 'PAST', 'RELEASED', 'ALL'];

export interface PersonRef {
  id: string;
  displayName: string;
}

export interface OwnerSummary {
  id: string;
  name: string;
  status: OwnerStatus | 'PENDING' | 'REJECTED';
  contactName: string | null;
  /** Masked in lists. */
  phone: string | null;
  city: string | null;
  applicationId: string | null;
  submittedAt: string | null;
  reviewedAt: string | null;
  grounds: number;
  activeGrounds: number;
  /** PitchGo's own organisation (0047): no commission, GST registration or payout account is needed. */
  platformOwned: boolean;
}

export interface StatusEvent {
  status: string;
  at: string;
  by: string | null;
}

export interface OwnerDetail extends OwnerSummary {
  contacts: { name: string; phone: string }[];
  settings: { timezone: string; currency: string } | null;
  addresses: Record<string, unknown>[];
  members: { id: string; userId: string; displayName: string; status: string; roles: string[] }[];
  groundList: GroundSummary[];
  history: StatusEvent[];
  payoutAccounts: { id: string; maskedAccount: string; status: string }[];
}

export interface ApplicationSummary {
  id: string;
  ownerId: string;
  businessName: string;
  status: ApplicationStatus;
  contactName: string | null;
  phone: string | null;
  city: string | null;
  submittedAt: string;
  reviewedAt: string | null;
  reason: string | null;
  submittedBy: PersonRef;
  reviewedBy: PersonRef | null;
  documents: number;
  platformOwned: boolean;
}

export interface ApplicationDetail extends ApplicationSummary {
  selfSubmitted: boolean;
  canDecide: boolean;
  history: StatusEvent[];
  documentList: { id: string; type: string; typeName: string; fileId: string }[];
}

export interface PayoutAccount {
  id: string;
  owner: { id: string; name: string };
  maskedAccount: string;
  status: string;
}

export interface GroundSummary {
  id: string;
  name: string;
  owner: { id: string; name: string };
  city: string | null;
  location: string | null;
  active: boolean;
  verification: GroundVerification;
  source: 'CATALOGUE' | 'OWNER';
  areas: number;
  fullMinor: number | null;
  facilities: string[];
  imageLabels: string[];
  updatedAt: string | null;
}

export interface GroundArea {
  id: string;
  name: string;
  sortOrder: number | null;
  retired: boolean;
  resources: number;
  priceMinor: number | null;
  formats: string[];
  upcomingBookings: number;
}

export interface DayHours {
  weekday: number;
  opens: number | null;
  closes: number | null;
}

export interface Closure {
  id: string;
  ground: { id: string; name: string };
  area: { id: string; name: string };
  startsAt: string;
  endsAt: string;
  kind: 'MAINTENANCE' | 'MANUAL';
  reason: string | null;
  releasedAt: string | null;
  createdBy: PersonRef | null;
}

export interface GroundDetail extends GroundSummary {
  areaList: GroundArea[];
  hours: DayHours[];
  verifications: { status: 'APPROVED' | 'REJECTED'; reason: string | null; at: string; by: string | null }[];
  closures: Closure[];
  canVerify: boolean;
  canManage: boolean;
}

export interface CalendarEntry {
  kind: 'BOOKING' | 'CLOSURE';
  id: string;
  status: string;
  startsAt: string;
  endsAt: string;
  label: string | null;
}

export interface GroundCalendar {
  ground: { id: string; name: string };
  day: string;
  areas: { id: string; name: string; opens: number | null; closes: number | null; entries: CalendarEntry[] }[];
}

export interface PriceRow {
  id: string;
  name: string;
  owner: string;
  fullMinor: number | null;
  deviationPercent: number | null;
  outlier: boolean;
}

export interface ListQuery {
  q?: string | null;
  limit?: number;
  offset?: number;
}

export type HoursChange = { weekday: number; closed: true } | { weekday: number; opens: number; closes: number };

export interface AdminPartnersApi {
  owners(token: string, query: ListQuery & { status?: OwnerStatus | null }): Promise<Page<OwnerSummary>>;
  owner(token: string, id: string): Promise<OwnerDetail>;
  applications(token: string, query: ListQuery & { status?: ApplicationStatus | null }): Promise<Page<ApplicationSummary>>;
  application(token: string, id: string): Promise<ApplicationDetail>;
  /** platformOwned: approve as PitchGo-owned (only with APPROVED). */
  decideApplication(token: string, id: string, decision: ApplicationDecision, reason: string | null, platformOwned?: boolean): Promise<ApplicationSummary>;
  setOwnerPlatform(token: string, id: string, platformOwned: boolean, reason: string | null): Promise<OwnerSummary>;
  payoutAccounts(token: string, query: ListQuery): Promise<Page<PayoutAccount>>;
  grounds(token: string, query: ListQuery & { view: GroundView; verification?: GroundVerification | null }): Promise<Page<GroundSummary>>;
  ground(token: string, id: string): Promise<GroundDetail>;
  verifyGround(token: string, id: string, decision: 'APPROVED' | 'REJECTED', reason: string | null): Promise<GroundSummary>;
  setGroundActive(token: string, id: string, active: boolean, reason: string | null): Promise<GroundSummary>;
  removeGroundImage(token: string, id: string, label: string, reason: string): Promise<GroundSummary>;
  setGroundFacilities(token: string, id: string, labels: string[]): Promise<GroundSummary>;
  renameArea(token: string, groundId: string, areaId: string, name: string): Promise<GroundDetail>;
  setGroundHours(token: string, id: string, hours: HoursChange[]): Promise<GroundDetail>;
  closures(token: string, query: ListQuery & { view: ClosureView; ground?: string | null }): Promise<Page<Closure>>;
  createClosure(token: string, groundId: string, startsAt: string, endsAt: string, reason: string): Promise<Closure[]>;
  releaseClosure(token: string, id: string): Promise<Closure>;
  groundCalendar(token: string, id: string, day: string): Promise<GroundCalendar>;
  pricing(token: string, query: ListQuery & { flag: 'ALL' | 'OUTLIERS' }): Promise<Page<PriceRow> & { medianMinor: number | null }>;
}
