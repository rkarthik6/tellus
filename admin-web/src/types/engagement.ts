/**
 * Phase 9 marketing and content (ADM-075–082, backend/database/admin_marketing.sql, migration 0037).
 *
 * Nothing here reaches customers: the mobile app reads none of these tables, coupons are not redeemable,
 * campaigns are drafts only and push notifications are read-only.
 */
import type { Page } from './admin';

export type WindowState = 'SCHEDULED' | 'LIVE' | 'ENDED';
export type PromotionKind = 'OFFER' | 'BANNER';
export type PromotionState = WindowState | 'CANCELLED';

export interface Owner {
  id: string;
  name: string;
}

export interface Promotion {
  id: string;
  owner: Owner;
  title: string;
  kind: PromotionKind;
  status: string;
  state: PromotionState;
  startsAt: string;
  endsAt: string;
  /** Banner images are not uploaded yet; always false today. */
  hasBanner: boolean;
  coupons: number;
}

export interface NewPromotion {
  organizationId: string;
  title: string;
  kind: PromotionKind;
  startsAt: string;
  endsAt: string;
}

export interface Coupon {
  id: string;
  code: string;
  discountBps: number;
  usageLimit: number;
  /** Always false: redemption waits for the payments release gate. */
  redeemable: false;
  redemptions: number;
  promotion: Promotion;
}

export interface NewCoupon {
  promotionId: string;
  code: string;
  discountBps: number;
  usageLimit: number;
}

export interface Announcement {
  id: string;
  title: string;
  body: string;
  startsAt: string;
  endsAt: string;
  /** WITHDRAWN only in the response to withdrawing a scheduled announcement. */
  state: WindowState | 'WITHDRAWN';
}

export interface NewAnnouncement {
  title: string;
  body: string;
  startsAt: string;
  endsAt: string;
}

export interface FeaturedGround {
  id: string;
  version: number;
  position: number;
  headline: string | null;
  ground: { id: string; name: string; active: boolean };
  owner: Owner;
  startsAt: string;
  endsAt: string | null;
  state: WindowState;
  updatedAt: string;
  updatedBy: string | null;
}

export interface NewFeatured {
  groundId: string;
  position: number;
  headline: string | null;
  startsAt: string;
  endsAt: string | null;
}

export interface FeaturedChange {
  version: number;
  position: number;
  headline: string | null;
  endsAt: string | null;
}

export type CampaignChannel = 'PUSH' | 'EMAIL' | 'SMS' | 'WHATSAPP';
export type CampaignAudience = 'ALL_CUSTOMERS' | 'RECENT_BOOKERS' | 'LAPSED_CUSTOMERS' | 'CITY';
export type CampaignStatus = 'DRAFT' | 'ARCHIVED';

export interface Campaign {
  id: string;
  version: number;
  name: string;
  channel: CampaignChannel;
  audience: CampaignAudience;
  city: { id: string; name: string } | null;
  title: string;
  body: string;
  plannedFor: string | null;
  status: CampaignStatus;
  createdAt: string;
  updatedAt: string;
  updatedBy: string | null;
}

export interface CampaignInput {
  version?: number | null;
  name: string;
  channel: CampaignChannel;
  audience: CampaignAudience;
  cityId: string | null;
  title: string;
  body: string;
  plannedFor: string | null;
  status: CampaignStatus;
}

export type FaqAudience = 'CUSTOMER' | 'OWNER';
export type FaqStatus = 'DRAFT' | 'PUBLISHED' | 'ARCHIVED';

export interface Faq {
  id: string;
  version: number;
  audience: FaqAudience;
  category: string;
  question: string;
  answer: string;
  position: number;
  status: FaqStatus;
  updatedAt: string;
  updatedBy: string | null;
}

export interface FaqInput {
  version?: number | null;
  audience: FaqAudience;
  category: string;
  question: string;
  answer: string;
  position: number;
  status: FaqStatus;
}

export interface LegalDocument {
  id: string;
  kind: string;
  version: string;
  effectiveAt: string;
  state: 'CURRENT' | 'UPCOMING' | 'SUPERSEDED';
  acceptances: number;
  file: { mimeType: string | null; sizeBytes: number | null; scanStatus: string | null };
}

export const DELIVERY_STATUSES = ['PENDING', 'SENDING', 'UNKNOWN', 'ACCEPTED', 'SENT', 'DELIVERED', 'READ', 'FAILED', 'SKIPPED'] as const;
export type DeliveryStatus = (typeof DELIVERY_STATUSES)[number];

export interface Delivery {
  id: string;
  channel: string;
  status: DeliveryStatus;
  /** UNKNOWN: the provider call may or may not have gone out. Shown as "needs review", not failed. */
  needsReview: boolean;
  attempts: number;
  errorCode: string | null;
  /** Estimated, not billed. 115000 micros = ₹0.115. */
  estimatedCostMicros: number | null;
  /** Masked by iam.mask_phone. */
  recipient: string | null;
  createdAt: string;
  updatedAt: string;
  sentAt: string | null;
  deliveredAt: string | null;
  readAt: string | null;
  nextAttemptAt: string | null;
  notification: {
    id: string;
    eventType: string;
    title: string;
    body: string;
    createdAt: string;
    /** 'DEMO-' + booking id. */
    bookingRef: string | null;
    customer: { id: string; displayName: string };
  };
}

export interface DeliveryPage extends Page<Delivery> {
  counts: Record<DeliveryStatus, number>;
  estimatedCostMicros: number;
}

export interface Managed<T> {
  canManage: boolean;
  items: T[];
}

export interface AdminMarketingApi {
  marketingOwners(token: string, q: string): Promise<(Owner & { grounds: number })[]>;
  promotions(token: string, query: { kind?: PromotionKind | null; state?: WindowState | null; limit?: number; offset?: number }): Promise<Page<Promotion> & { canManage: boolean }>;
  createPromotion(token: string, input: NewPromotion): Promise<Promotion>;
  endPromotion(token: string, id: string, reason: string | null): Promise<Promotion>;
  coupons(token: string, query: { limit?: number; offset?: number }): Promise<Page<Coupon> & { canManage: boolean; redeemable: false }>;
  createCoupon(token: string, input: NewCoupon): Promise<Coupon>;
  announcements(token: string): Promise<Managed<Announcement>>;
  createAnnouncement(token: string, input: NewAnnouncement): Promise<Announcement>;
  endAnnouncement(token: string, id: string): Promise<Announcement>;
  featuredGrounds(token: string, current: boolean): Promise<Managed<FeaturedGround>>;
  addFeatured(token: string, input: NewFeatured): Promise<FeaturedGround>;
  changeFeatured(token: string, id: string, input: FeaturedChange): Promise<FeaturedGround>;
  endFeatured(token: string, id: string, version: number): Promise<FeaturedGround>;
  campaigns(token: string, status: CampaignStatus | null): Promise<Managed<Campaign> & { sendingEnabled: false; cities: { id: string; name: string }[] }>;
  saveCampaign(token: string, id: string | null, input: CampaignInput): Promise<Campaign>;
  faqs(token: string, query: { audience?: FaqAudience | null; status?: FaqStatus | null }): Promise<Managed<Faq>>;
  saveFaq(token: string, id: string | null, input: FaqInput): Promise<Faq>;
  legalDocuments(token: string): Promise<LegalDocument[]>;
  notifications(token: string, query: { status?: DeliveryStatus | null; channel?: string | null; q?: string; limit?: number; offset?: number }): Promise<DeliveryPage>;
}

// ---------- phase 10: customer support (ADM-083–089, backend/database/admin_support_desk.sql, migration 0038) ----------

export const TICKET_CATEGORIES = ['GENERAL', 'BOOKING_DISPUTE', 'PAYMENT_DISPUTE', 'GROUND_COMPLAINT'] as const;
export type TicketCategory = (typeof TICKET_CATEGORIES)[number];
export const TICKET_STATUSES = ['OPEN', 'IN_PROGRESS', 'WAITING_ON_CUSTOMER', 'RESOLVED', 'CLOSED'] as const;
export type TicketStatus = (typeof TICKET_STATUSES)[number];
export const TICKET_PRIORITIES = ['URGENT', 'HIGH', 'NORMAL', 'LOW'] as const;
export type TicketPriority = (typeof TICKET_PRIORITIES)[number];
export type MessageKind = 'NOTE' | 'CUSTOMER' | 'REPLY' | 'EVENT' | 'OWNER';
/** 0042: how the request arrived. APP requests are visible to the customer (no NOTE or EVENT messages). */
export type TicketChannel = 'ADMIN' | 'APP';
export const RECOMMENDATIONS = ['NO_ACTION', 'REFUND_FULL', 'REFUND_PARTIAL', 'RESCHEDULE', 'GOODWILL', 'OWNER_ACTION'] as const;
export type Recommendation = (typeof RECOMMENDATIONS)[number];
/** SLA targets by priority (hours): first response URGENT 1, HIGH 4, NORMAL 24, LOW 72; resolution 24, 72, 120, 240. */
export interface TicketSla {
  firstResponseDueAt: string;
  firstResponseAt: string | null;
  firstResponseBreached: boolean;
  resolutionDueAt: string;
  resolutionBreached: boolean;
  /** Open and past a target. */
  overdue: boolean;
}

export interface SupportBookingRef {
  id: string;
  /** 'DEMO-' + booking id, as customers see it. */
  ref: string;
  status: string;
  totalMinor: number;
  startsAt: string | null;
  endsAt: string | null;
  ground: { id: string | null; name: string | null };
}

export interface Ticket {
  id: string;
  /** SUP-000123 */
  ref: string;
  version: number;
  category: TicketCategory;
  subject: string;
  status: TicketStatus;
  priority: TicketPriority;
  customer: { id: string; displayName: string } | null;
  booking: SupportBookingRef | null;
  ground: { id: string; name: string } | null;
  /** Read-only view of the disputed payment order. A dispute never refunds. */
  payment: { id: string; amountMinor: number; status: string; providerOrderId: string } | null;
  disputedMinor: number | null;
  resolution: string | null;
  assignedTo: { id: string; displayName: string } | null;
  createdAt: string;
  updatedAt: string;
  resolvedAt: string | null;
  createdBy: string | null;
  /** Messages other than status events. */
  messages: number;
  channel: TicketChannel;
  /** Set for APP requests: BOOKING, PAYMENT, GROUND, ACCOUNT or OTHER. */
  topic: string | null;
  sla: TicketSla;
  escalated: boolean;
  escalatedAt: string | null;
  /** Recorded for the finance maker-checker flow; nothing is refunded from support. */
  recommendation: Recommendation | null;
  recommendedMinor: number | null;
}

export interface TicketFlags {
  version: number;
  escalated: boolean;
  recommendation: Recommendation | null;
  /** Only with REFUND_PARTIAL. */
  recommendedMinor: number | null;
}

export interface TicketMessage {
  id: string;
  kind: MessageKind;
  body: string;
  author: { id: string; displayName: string };
  createdAt: string;
}

export interface TicketDetail extends Ticket {
  canManage: boolean;
  /** Masked. */
  contact: { email: string | null; phone: string | null } | null;
  thread: TicketMessage[];
}

export interface NewTicket {
  category: TicketCategory;
  subject: string;
  priority: TicketPriority;
  customerId?: string | null;
  /** Booking id or its DEMO- reference. */
  bookingId?: string | null;
  groundId?: string | null;
  paymentOrderId?: string | null;
  disputedMinor?: number | null;
  /** What the customer reported. */
  body: string;
}

export interface TicketChange {
  version: number;
  status: TicketStatus;
  priority: TicketPriority;
  assigneeId: string | null;
  resolution: string | null;
}

export interface SupportDashboard {
  canManage: boolean;
  byCategory: Record<TicketCategory, { open: number; urgent: number; resolved7d: number }>;
  byStatus: Record<TicketStatus, number>;
  unassigned: number;
  mine: number;
  oldestOpenAt: string | null;
  medianResolutionHours: number | null;
  hiddenReviews: number;
  overdue: number;
  escalated: number;
  fromApp: number;
  recent: Ticket[];
}

export interface Review {
  id: string;
  organizationId: string;
  rating: number;
  body: string | null;
  status: string;
  hidden: boolean;
  customer: { id: string; displayName: string } | null;
  booking: SupportBookingRef | null;
  bookedAt: string | null;
  lastModeration: { action: 'HIDDEN' | 'RESTORED'; reason: string; at: string; by: string | null } | null;
}

export interface TicketQuery {
  category?: TicketCategory | null;
  view?: 'OPEN' | 'DONE' | null;
  /** 0042 queues; when set, category/view/q are ignored. */
  queue?: 'OVERDUE' | 'ESCALATED' | null;
  q?: string;
  limit?: number;
  offset?: number;
}

export interface AdminSupportApi {
  supportDashboard(token: string): Promise<SupportDashboard>;
  supportTickets(token: string, query: TicketQuery): Promise<Page<Ticket> & { canManage: boolean }>;
  supportTicket(token: string, id: string): Promise<TicketDetail>;
  supportAssignees(token: string): Promise<{ id: string; displayName: string }[]>;
  createTicket(token: string, input: NewTicket): Promise<Ticket>;
  updateTicket(token: string, id: string, change: TicketChange): Promise<Ticket>;
  addTicketMessage(token: string, id: string, kind: Exclude<MessageKind, 'EVENT' | 'OWNER'>, body: string): Promise<TicketMessage>;
  flagTicket(token: string, id: string, flags: TicketFlags): Promise<Ticket>;
  supportReviews(token: string, query: { view?: 'VISIBLE' | 'HIDDEN' | null; rating?: number | null; limit?: number; offset?: number }): Promise<Page<Review> & { canManage: boolean }>;
  moderateReview(token: string, review: { organizationId: string; id: string }, action: 'HIDE' | 'RESTORE', reason: string): Promise<Review>;
}
