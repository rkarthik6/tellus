/**
 * SIMULATED marketing and content endpoints (ADM-075–082), for local development only.
 *
 * Mirrors backend/database/admin_marketing.sql:
 * - reads need marketing:view, writes marketing:manage;
 * - promotions end now when live and are cancelled when scheduled; ended ones are final;
 * - coupons are never redeemable and only belong to an offer that has not ended;
 * - announcements end now when live and are withdrawn when scheduled;
 * - a ground is featured at most once at any time; edits need the current version;
 * - campaigns are DRAFT or ARCHIVED only (nothing is sent);
 * - push deliveries are read-only, phones masked, UNKNOWN flagged as needs review.
 */
import type { Permission } from '../permissions/roles';
import type { BookingSummary, Page } from '../types/admin';
import type { AdminPartnersApi } from '../types/partners';
import type {
  AdminMarketingApi,
  AdminSupportApi,
  Announcement,
  Campaign,
  Coupon,
  Delivery,
  DeliveryStatus,
  Faq,
  FeaturedGround,
  LegalDocument,
  MessageKind,
  Owner,
  Promotion,
  Review,
  SupportBookingRef,
  SupportDashboard,
  Ticket,
  TicketCategory,
  TicketMessage,
  TicketPriority,
  TicketSla,
  TicketStatus,
  WindowState,
} from '../types/engagement';
import { DELIVERY_STATUSES, TICKET_CATEGORIES, TICKET_PRIORITIES, TICKET_STATUSES } from '../types/engagement';
import { ApiError } from './errors';
import { maskPhone } from './mockAdminData';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;
type GroundsApi = Pick<AdminPartnersApi, 'grounds' | 'ground'>;

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const ME = 'Kiran Marketing';
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
const uid = (n: number, kind: number) => `00000000-0000-4000-${(9000 + kind).toString()}-${n.toString(16).padStart(12, '0')}`;

function page<T>(all: T[], limit = 25, offset = 0): Page<T> {
  if (limit < 1 || limit > 100 || offset < 0) throw new ApiError(422, 'Some details are not valid.');
  return { total: all.length, limit, offset, items: all.slice(offset, offset + limit) };
}

function text(v: string | null | undefined, lo: number, hi: number, what: string): string {
  const t = v?.trim() ?? '';
  if (t.length < lo || t.length > hi) throw new ApiError(422, `${what} must be ${lo} to ${hi} characters`);
  return t;
}

export function windowState(startsAt: string, endsAt: string | null, at: number): WindowState {
  const s = Date.parse(startsAt);
  const e = endsAt ? Date.parse(endsAt) : null;
  if (e !== null && (e <= at || e <= s)) return 'ENDED';
  return s > at ? 'SCHEDULED' : 'LIVE';
}

interface StoredPromotion extends Omit<Promotion, 'state' | 'coupons'> {}

export function createMockMarketing(requirePermission: RequirePermission, now: () => number = Date.now, groundsApi?: GroundsApi): AdminMarketingApi {
  const t0 = now();
  let seq = 100;
  const nextId = (kind: number) => uid(++seq, kind);
  const can = async (token: string, p: Permission) => (await requirePermission(token, 'marketing:view')).includes(p);

  const owners: Owner[] = [
    { id: uid(1, 1), name: 'Sample Willow Sports' },
    { id: uid(2, 1), name: 'Sample Boundary Line' },
  ];
  const promotions: StoredPromotion[] = [
    { id: uid(1, 2), owner: owners[0]!, title: 'Weekday morning offer', kind: 'OFFER', status: 'SCHEDULED', startsAt: iso(t0 - 3 * DAY), endsAt: iso(t0 + 10 * DAY), hasBanner: false },
    { id: uid(2, 2), owner: owners[1]!, title: 'Monsoon league banner', kind: 'BANNER', status: 'SCHEDULED', startsAt: iso(t0 + 5 * DAY), endsAt: iso(t0 + 20 * DAY), hasBanner: false },
    { id: uid(3, 2), owner: owners[0]!, title: 'Summer camp offer', kind: 'OFFER', status: 'ENDED', startsAt: iso(t0 - 60 * DAY), endsAt: iso(t0 - 30 * DAY), hasBanner: false },
  ];
  const coupons: Omit<Coupon, 'promotion'>[] = [];
  const couponPromotion = new Map<string, string>();
  const addCoupon = (promotionId: string, code: string, discountBps: number, usageLimit: number) => {
    const c = { id: nextId(3), code, discountBps, usageLimit, redeemable: false as const, redemptions: 0 };
    coupons.push(c);
    couponPromotion.set(c.id, promotionId);
    return c;
  };
  addCoupon(uid(1, 2), 'MORNING10', 1000, 200);
  const announcements: Omit<Announcement, 'state'>[] = [
    { id: uid(1, 4), title: 'Monsoon timings', body: 'Some grounds close early when it rains. Check the ground page before you travel.', startsAt: iso(t0 - DAY), endsAt: iso(t0 + 6 * DAY) },
  ];
  const featured: Omit<FeaturedGround, 'state'>[] = [
    {
      id: uid(1, 5), version: 1, position: 1, headline: 'Floodlit nets till 11 pm',
      ground: { id: uid(1, 6), name: 'Sample Willow Park', active: true }, owner: owners[0]!,
      startsAt: iso(t0 - 2 * DAY), endsAt: null, updatedAt: iso(t0 - 2 * DAY), updatedBy: ME,
    },
  ];
  const cities = [{ id: uid(1, 7), name: 'Chennai' }, { id: uid(2, 7), name: 'Bengaluru' }];
  const campaigns: Campaign[] = [
    {
      id: uid(1, 8), version: 1, name: 'Weekend reminder', channel: 'PUSH', audience: 'RECENT_BOOKERS', city: null,
      title: 'Weekend slots are open', body: 'Grounds near you have weekend slots. Book before they fill up.',
      plannedFor: iso(t0 + 3 * DAY), status: 'DRAFT', createdAt: iso(t0 - DAY), updatedAt: iso(t0 - DAY), updatedBy: ME,
    },
  ];
  const faqs: Faq[] = [
    { id: uid(1, 9), version: 1, audience: 'CUSTOMER', category: 'Booking', question: 'Can I book half a ground?', answer: 'Not yet. Bookings are for the full ground.', position: 1, status: 'PUBLISHED', updatedAt: iso(t0 - 5 * DAY), updatedBy: ME },
    { id: uid(2, 9), version: 1, audience: 'CUSTOMER', category: 'Booking', question: 'Can I move my booking to another ground?', answer: 'You can reschedule to another slot on the same ground.', position: 2, status: 'PUBLISHED', updatedAt: iso(t0 - 5 * DAY), updatedBy: ME },
    { id: uid(3, 9), version: 1, audience: 'OWNER', category: 'Payouts', question: 'When are settlements paid?', answer: 'Settlements are not live yet.', position: 1, status: 'DRAFT', updatedAt: iso(t0 - 4 * DAY), updatedBy: ME },
  ];
  const legal: LegalDocument[] = [
    { id: uid(1, 10), kind: 'TERMS', version: '2026-11', effectiveAt: iso(t0 - 20 * DAY), state: 'CURRENT', acceptances: 42, file: { mimeType: 'application/pdf', sizeBytes: 182_000, scanStatus: 'CLEAN' } },
    { id: uid(2, 10), kind: 'TERMS', version: '2026-06', effectiveAt: iso(t0 - 180 * DAY), state: 'SUPERSEDED', acceptances: 17, file: { mimeType: 'application/pdf', sizeBytes: 175_000, scanStatus: 'CLEAN' } },
    { id: uid(3, 10), kind: 'PRIVACY', version: '2026-11', effectiveAt: iso(t0 - 20 * DAY), state: 'CURRENT', acceptances: 42, file: { mimeType: 'application/pdf', sizeBytes: 96_000, scanStatus: 'CLEAN' } },
  ];
  const deliveryStatuses: DeliveryStatus[] = ['DELIVERED', 'READ', 'SENT', 'UNKNOWN', 'FAILED', 'SKIPPED', 'PENDING', 'ACCEPTED'];
  const deliveries: Delivery[] = Array.from({ length: 24 }, (_, i) => {
    const status = deliveryStatuses[i % deliveryStatuses.length]!;
    const created = t0 - i * 5 * HOUR;
    const booking = `00000000-0000-4000-9100-${(i + 1).toString(16).padStart(12, '0')}`;
    const sent = ['DELIVERED', 'READ', 'SENT', 'ACCEPTED'].includes(status);
    return {
      id: uid(i + 1, 11), channel: 'WHATSAPP', status, needsReview: status === 'UNKNOWN',
      attempts: status === 'PENDING' || status === 'SKIPPED' ? 0 : status === 'FAILED' ? 3 : 1,
      errorCode: status === 'FAILED' ? 'MAX_ATTEMPTS: provider timeout' : status === 'SKIPPED' ? 'BOOKING_NOT_CONFIRMED' : status === 'UNKNOWN' ? 'WORKER_INTERRUPTED' : null,
      estimatedCostMicros: sent ? 115_000 : null,
      recipient: status === 'SKIPPED' ? null : maskPhone(`+9198765${(43210 + i).toString().padStart(5, '0')}`),
      createdAt: iso(created), updatedAt: iso(created + 60_000), sentAt: sent ? iso(created + 30_000) : null,
      deliveredAt: status === 'DELIVERED' || status === 'READ' ? iso(created + 60_000) : null, readAt: status === 'READ' ? iso(created + 600_000) : null,
      nextAttemptAt: status === 'PENDING' ? iso(created + 300_000) : null,
      notification: {
        id: uid(i + 1, 12), eventType: 'BOOKING_CONFIRMED', title: 'Booking confirmed', body: 'Your booking is confirmed. See you at the ground.',
        createdAt: iso(created), bookingRef: `DEMO-${booking}`, customer: { id: uid(i + 1, 13), displayName: ['Aarav Iyer', 'Diya Reddy', 'Rohan Nair'][i % 3]! },
      },
    };
  });

  const promoView = (p: StoredPromotion): Promotion => ({
    ...p,
    state: p.status === 'ENDED' || p.status === 'CANCELLED' ? (p.status as 'ENDED' | 'CANCELLED') : windowState(p.startsAt, p.endsAt, now()),
    coupons: [...couponPromotion.values()].filter((id) => id === p.id).length,
  });
  const findPromo = (id: string) => {
    const p = promotions.find((x) => x.id === id);
    if (!p) throw new ApiError(404, 'Promotion not found');
    return p;
  };
  const couponView = (c: Omit<Coupon, 'promotion'>): Coupon => ({ ...c, promotion: promoView(findPromo(couponPromotion.get(c.id)!)) });
  const featuredView = (f: Omit<FeaturedGround, 'state'>): FeaturedGround => ({ ...f, state: windowState(f.startsAt, f.endsAt, now()) });
  const checkWindow = (startsAt: string, endsAt: string) => {
    const s = Date.parse(startsAt);
    const e = Date.parse(endsAt);
    if (!Number.isFinite(s) || !Number.isFinite(e) || e <= s) throw new ApiError(422, 'The end must be after the start');
    if (e <= now()) throw new ApiError(422, 'The end must be in the future');
  };
  const overlaps = (groundId: string, startsAt: string, endsAt: string | null, except?: string) =>
    featured.some((f) => {
      if (f.id === except || f.ground.id !== groundId) return false;
      const [a1, a2] = [Date.parse(f.startsAt), f.endsAt ? Date.parse(f.endsAt) : Infinity];
      const [b1, b2] = [Date.parse(startsAt), endsAt ? Date.parse(endsAt) : Infinity];
      return a1 < a2 && b1 < b2 && a1 < b2 && b1 < a2;
    });

  async function ownerOptions(token: string, q: string): Promise<(Owner & { grounds: number })[]> {
    if (groundsApi) {
      const list = await groundsApi.grounds(token, { view: 'ALL', q, limit: 100 });
      const byOwner = new Map<string, Owner & { grounds: number }>();
      for (const g of list.items) byOwner.set(g.owner.id, { ...g.owner, grounds: (byOwner.get(g.owner.id)?.grounds ?? 0) + 1 });
      return [...byOwner.values()].sort((a, b) => a.name.localeCompare(b.name)).slice(0, 20);
    }
    const needle = q.trim().toLowerCase();
    return owners.filter((o) => !needle || o.name.toLowerCase().includes(needle)).map((o) => ({ ...o, grounds: 1 }));
  }

  return {
    async marketingOwners(token, q) {
      await requirePermission(token, 'marketing:manage');
      return ownerOptions(token, q);
    },
    async promotions(token, q) {
      const canManage = await can(token, 'marketing:manage');
      const rows = promotions
        .map(promoView)
        .filter((p) => !q.kind || p.kind === q.kind)
        .filter((p) => !q.state || (p.state === 'CANCELLED' ? 'ENDED' : p.state) === q.state)
        .sort((a, b) => b.startsAt.localeCompare(a.startsAt));
      return { ...page(rows, q.limit, q.offset), canManage };
    },
    async createPromotion(token, input) {
      await requirePermission(token, 'marketing:manage');
      const title = text(input.title, 3, 80, 'Title');
      checkWindow(input.startsAt, input.endsAt);
      if (Date.parse(input.endsAt) - Date.parse(input.startsAt) > 366 * DAY) throw new ApiError(422, 'A promotion can run for at most a year');
      let owner = owners.find((o) => o.id === input.organizationId);
      if (!owner && groundsApi) owner = (await ownerOptions(token, '')).find((o) => o.id === input.organizationId);
      if (!owner) throw new ApiError(404, 'Owner not found');
      const p: StoredPromotion = { id: nextId(2), owner: { id: owner.id, name: owner.name }, title, kind: input.kind, status: 'SCHEDULED', startsAt: input.startsAt, endsAt: input.endsAt, hasBanner: false };
      promotions.push(p);
      return promoView(p);
    },
    async endPromotion(token, id, reason) {
      await requirePermission(token, 'marketing:manage');
      if (reason && reason.trim().length > 300) throw new ApiError(422, 'Reason must be up to 300 characters');
      const p = findPromo(id);
      const t = now();
      if (p.status === 'ENDED' || p.status === 'CANCELLED' || Date.parse(p.endsAt) <= t) throw new ApiError(409, 'This promotion has already ended');
      if (Date.parse(p.startsAt) >= t) p.status = 'CANCELLED';
      else Object.assign(p, { status: 'ENDED', endsAt: iso(t) });
      return promoView(p);
    },
    async coupons(token, q) {
      const canManage = await can(token, 'marketing:manage');
      return { ...page([...coupons].sort((a, b) => a.code.localeCompare(b.code)).map(couponView), q.limit, q.offset), canManage, redeemable: false };
    },
    async createCoupon(token, input) {
      await requirePermission(token, 'marketing:manage');
      const code = input.code.trim().toUpperCase();
      if (!/^[A-Z0-9]{4,20}$/.test(code)) throw new ApiError(422, 'Code must be 4 to 20 capital letters or digits');
      if (!(input.discountBps >= 100 && input.discountBps <= 5000)) throw new ApiError(422, 'Discount must be 1% to 50%');
      if (!(input.usageLimit >= 1 && input.usageLimit <= 100_000)) throw new ApiError(422, 'Usage limit must be 1 to 100000');
      const p = promoView(findPromo(input.promotionId));
      if (p.kind !== 'OFFER') throw new ApiError(422, 'Coupons belong to an offer, not a banner');
      if (p.state === 'ENDED' || p.state === 'CANCELLED') throw new ApiError(409, 'This promotion has ended');
      const sameOwner = coupons.filter((c) => findPromo(couponPromotion.get(c.id)!).owner.id === p.owner.id);
      if (sameOwner.some((c) => c.code === code)) throw new ApiError(409, 'This owner already has a coupon with this code');
      return couponView(addCoupon(p.id, code, input.discountBps, input.usageLimit));
    },
    async announcements(token) {
      const canManage = await can(token, 'marketing:manage');
      const t = now();
      return { canManage, items: [...announcements].sort((a, b) => b.startsAt.localeCompare(a.startsAt)).map((a) => ({ ...a, state: windowState(a.startsAt, a.endsAt, t) })) };
    },
    async createAnnouncement(token, input) {
      await requirePermission(token, 'marketing:manage');
      const a = { id: nextId(4), title: text(input.title, 3, 80, 'Title'), body: text(input.body, 5, 500, 'Message'), startsAt: input.startsAt, endsAt: input.endsAt };
      checkWindow(a.startsAt, a.endsAt);
      announcements.push(a);
      return { ...a, state: windowState(a.startsAt, a.endsAt, now()) };
    },
    async endAnnouncement(token, id) {
      await requirePermission(token, 'marketing:manage');
      const i = announcements.findIndex((a) => a.id === id);
      if (i < 0) throw new ApiError(404, 'Announcement not found');
      const a = announcements[i]!;
      const t = now();
      if (Date.parse(a.endsAt) <= t) throw new ApiError(409, 'This announcement has already ended');
      if (Date.parse(a.startsAt) >= t) {
        announcements.splice(i, 1);
        return { ...a, state: 'WITHDRAWN' };
      }
      a.endsAt = iso(t);
      return { ...a, state: 'ENDED' };
    },
    async featuredGrounds(token, current) {
      const canManage = await can(token, 'marketing:manage');
      const items = featured
        .map(featuredView)
        .filter((f) => (f.state !== 'ENDED') === current)
        .sort((a, b) => a.position - b.position || a.startsAt.localeCompare(b.startsAt));
      return { canManage, items };
    },
    async addFeatured(token, input) {
      await requirePermission(token, 'marketing:manage');
      if (!(input.position >= 1 && input.position <= 100)) throw new ApiError(422, 'Position must be 1 to 100');
      const headline = input.headline?.trim() || null;
      if (headline && (headline.length < 2 || headline.length > 120)) throw new ApiError(422, 'Headline must be 2 to 120 characters');
      if (input.endsAt) checkWindow(input.startsAt, input.endsAt);
      let ground: { id: string; name: string; active: boolean; owner: Owner } | null = null;
      if (groundsApi) {
        const g = await groundsApi.ground(token, input.groundId).catch(() => null);
        if (g) ground = { id: g.id, name: g.name, active: g.active, owner: g.owner };
      } else if (input.groundId === featured[0]?.ground.id) ground = { ...featured[0].ground, owner: featured[0].owner };
      if (!ground) throw new ApiError(404, 'Ground not found');
      if (overlaps(ground.id, input.startsAt, input.endsAt)) throw new ApiError(409, 'This ground is already featured for part of that time');
      const f = { id: nextId(5), version: 1, position: input.position, headline, ground: { id: ground.id, name: ground.name, active: ground.active }, owner: ground.owner, startsAt: input.startsAt, endsAt: input.endsAt, updatedAt: iso(now()), updatedBy: ME };
      featured.push(f);
      return featuredView(f);
    },
    async changeFeatured(token, id, input) {
      await requirePermission(token, 'marketing:manage');
      const f = featured.find((x) => x.id === id);
      if (!f) throw new ApiError(404, 'Featured entry not found');
      if (f.version !== input.version) throw new ApiError(409, 'Someone else changed this entry. Reload and try again');
      if (featuredView(f).state === 'ENDED') throw new ApiError(409, 'This entry has ended');
      if (!(input.position >= 1 && input.position <= 100)) throw new ApiError(422, 'Position must be 1 to 100');
      if (input.endsAt && (Date.parse(input.endsAt) <= Date.parse(f.startsAt) || Date.parse(input.endsAt) <= now())) throw new ApiError(422, 'The end must be after the start and in the future');
      Object.assign(f, { position: input.position, headline: input.headline?.trim() || null, endsAt: input.endsAt, version: f.version + 1, updatedAt: iso(now()), updatedBy: ME });
      return featuredView(f);
    },
    async endFeatured(token, id, version) {
      await requirePermission(token, 'marketing:manage');
      const f = featured.find((x) => x.id === id);
      if (!f) throw new ApiError(404, 'Featured entry not found');
      if (f.version !== version) throw new ApiError(409, 'Someone else changed this entry. Reload and try again');
      if (featuredView(f).state === 'ENDED') throw new ApiError(409, 'This entry has already ended');
      Object.assign(f, { endsAt: iso(Math.max(Date.parse(f.startsAt), now())), version: f.version + 1, updatedAt: iso(now()), updatedBy: ME });
      return featuredView(f);
    },
    async campaigns(token, status) {
      const canManage = await can(token, 'marketing:manage');
      const items = campaigns.filter((c) => !status || c.status === status).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
      return { canManage, sendingEnabled: false, cities, items };
    },
    async saveCampaign(token, id, input) {
      await requirePermission(token, 'marketing:manage');
      const name = text(input.name, 3, 80, 'Name');
      const title = text(input.title, 3, 80, 'Title');
      const body = text(input.body, 5, 1000, 'Message');
      if (input.status !== 'DRAFT' && input.status !== 'ARCHIVED') throw new ApiError(422, 'Campaigns are drafts only; nothing is sent');
      const city = input.audience === 'CITY' ? cities.find((c) => c.id === input.cityId) : null;
      if (input.audience === 'CITY' && !city) throw new ApiError(422, 'Choose a city');
      const t = iso(now());
      if (!id) {
        if (input.status !== 'DRAFT') throw new ApiError(422, 'New campaigns start as drafts');
        const c: Campaign = { id: nextId(8), version: 1, name, channel: input.channel, audience: input.audience, city: city ?? null, title, body, plannedFor: input.plannedFor, status: 'DRAFT', createdAt: t, updatedAt: t, updatedBy: ME };
        campaigns.push(c);
        return c;
      }
      const c = campaigns.find((x) => x.id === id);
      if (!c) throw new ApiError(404, 'Campaign not found');
      if (c.version !== input.version) throw new ApiError(409, 'Someone else changed this campaign. Reload and try again');
      if (c.status === 'ARCHIVED') throw new ApiError(409, 'Archived campaigns cannot be changed');
      Object.assign(c, { name, channel: input.channel, audience: input.audience, city: city ?? null, title, body, plannedFor: input.plannedFor, status: input.status, version: c.version + 1, updatedAt: t, updatedBy: ME });
      return c;
    },
    async faqs(token, q) {
      const canManage = await can(token, 'marketing:manage');
      const items = faqs
        .filter((f) => !q.audience || f.audience === q.audience)
        .filter((f) => (q.status ? f.status === q.status : f.status !== 'ARCHIVED'))
        .sort((a, b) => a.audience.localeCompare(b.audience) || a.position - b.position || a.question.localeCompare(b.question));
      return { canManage, items };
    },
    async saveFaq(token, id, input) {
      await requirePermission(token, 'marketing:manage');
      const category = text(input.category, 2, 40, 'Category');
      const question = text(input.question, 5, 200, 'Question');
      const answer = text(input.answer, 5, 2000, 'Answer');
      if (!(input.position >= 1 && input.position <= 1000)) throw new ApiError(422, 'Position must be 1 to 1000');
      if (faqs.some((f) => f.id !== id && f.audience === input.audience && f.question === question)) throw new ApiError(409, 'This question already exists for that audience');
      const t = iso(now());
      if (!id) {
        const f: Faq = { id: nextId(9), version: 1, audience: input.audience, category, question, answer, position: input.position, status: input.status, updatedAt: t, updatedBy: ME };
        faqs.push(f);
        return f;
      }
      const f = faqs.find((x) => x.id === id);
      if (!f) throw new ApiError(404, 'FAQ not found');
      if (f.version !== input.version) throw new ApiError(409, 'Someone else changed this FAQ. Reload and try again');
      Object.assign(f, { audience: input.audience, category, question, answer, position: input.position, status: input.status, version: f.version + 1, updatedAt: t, updatedBy: ME });
      return f;
    },
    async legalDocuments(token) {
      await requirePermission(token, 'marketing:view');
      return legal;
    },
    async notifications(token, q) {
      await requirePermission(token, 'marketing:view');
      if (q.status && !(DELIVERY_STATUSES as readonly string[]).includes(q.status)) throw new ApiError(422, 'invalid status');
      const needle = q.q?.trim().toLowerCase() ?? '';
      if (needle.length > 100) throw new ApiError(422, 'search too long');
      const rows = deliveries.filter(
        (d) =>
          (!q.channel || d.channel === q.channel) &&
          (!needle || [d.notification.title, d.notification.eventType, d.notification.customer.displayName].some((v) => v.toLowerCase().includes(needle)) || d.notification.bookingRef?.toLowerCase() === needle),
      );
      const counts = Object.fromEntries(DELIVERY_STATUSES.map((s) => [s, rows.filter((d) => d.status === s).length])) as Record<DeliveryStatus, number>;
      const filtered = rows.filter((d) => !q.status || d.status === q.status);
      return { ...page(filtered, q.limit, q.offset), counts, estimatedCostMicros: filtered.reduce((s, d) => s + (d.estimatedCostMicros ?? 0), 0) };
    },
  };
}

// ---------- phase 10: customer support (mirrors backend/database/admin_support_desk.sql) ----------

interface SupportDeps {
  summaries: () => BookingSummary[];
  me: (token: string) => Promise<{ id: string; displayName: string }>;
  groundsApi?: GroundsApi;
}

const OPEN_STATUSES: TicketStatus[] = ['OPEN', 'IN_PROGRESS', 'WAITING_ON_CUSTOMER'];
const COLLEAGUE = { id: 'adm_support_colleague', displayName: 'Sample Support Colleague' };

/**
 * SIMULATED support desk: tickets and disputes logged by admins, append-only messages, review moderation.
 * Rules as in the database: support:view to read, support:manage to write; RESOLVED/CLOSED need a resolution,
 * CLOSED is final; edits need the current version; a payment dispute never refunds; hiding a review needs a reason.
 */
export function createMockSupport(requirePermission: RequirePermission, now: () => number = Date.now, deps: SupportDeps): AdminSupportApi {
  const t0 = now();
  let number = 0;
  // Stored tickets keep the first response time; the SLA block is derived on every read (as in 0042).
  type Stored = Omit<Ticket, 'sla'> & { firstResponseAt: string | null };
  const tickets: Stored[] = [];
  const SLA_HOURS: Record<TicketPriority, [number, number]> = { URGENT: [1, 24], HIGH: [4, 72], NORMAL: [24, 120], LOW: [72, 240] };
  const sla = (t: Stored): TicketSla => {
    const [first, resolve] = SLA_HOURS[t.priority];
    const created = Date.parse(t.createdAt);
    const firstDue = created + first * HOUR;
    const resolveDue = created + resolve * HOUR;
    const open = OPEN_STATUSES.includes(t.status);
    const firstAt = t.firstResponseAt ? Date.parse(t.firstResponseAt) : !open && t.resolvedAt ? Date.parse(t.resolvedAt) : now();
    return {
      firstResponseDueAt: iso(firstDue), firstResponseAt: t.firstResponseAt, firstResponseBreached: firstAt > firstDue,
      resolutionDueAt: iso(resolveDue), resolutionBreached: (t.resolvedAt ? Date.parse(t.resolvedAt) : now()) > resolveDue,
      overdue: open && ((!t.firstResponseAt && now() > firstDue) || now() > resolveDue),
    };
  };
  const FRESH = { channel: 'ADMIN' as const, topic: null, escalated: false, escalatedAt: null, recommendation: null, recommendedMinor: null, firstResponseAt: null };
  const threads = new Map<string, TicketMessage[]>();
  const can = async (token: string) => (await requirePermission(token, 'support:view')).includes('support:manage');
  const bookingRef = (b: BookingSummary): SupportBookingRef => ({
    id: b.id, ref: `DEMO-${b.id}`, status: b.status, totalMinor: b.totalMinor, startsAt: b.startsAt, endsAt: b.endsAt, ground: { id: b.ground.id, name: b.ground.name },
  });
  const findBooking = (raw: string) => {
    const id = raw.trim().replace(/^demo-/i, '').toLowerCase();
    return deps.summaries().find((b) => b.id.toLowerCase() === id) ?? null;
  };
  const thread = (id: string) => threads.get(id) ?? [];
  const view = ({ firstResponseAt: _first, ...t }: Stored): Ticket => ({
    ...t, messages: thread(t.id).filter((m) => m.kind !== 'EVENT').length, sla: sla({ ...t, firstResponseAt: _first }),
  });
  const find = (id: string) => {
    const t = tickets.find((x) => x.id === id);
    if (!t) throw new ApiError(404, 'Ticket not found');
    return t;
  };
  const push = (id: string, kind: MessageKind, body: string, author: { id: string; displayName: string }, at = now()) => {
    const m: TicketMessage = { id: `msg-${id}-${thread(id).length + 1}`, kind, body, author, createdAt: iso(at) };
    threads.set(id, [...thread(id), m]);
    return m;
  };
  const seed = (category: TicketCategory, subject: string, priority: TicketPriority, status: TicketStatus, b: BookingSummary | null, hoursAgo: number, body: string) => {
    const at = t0 - hoursAgo * HOUR;
    const t: Stored = {
      ...FRESH,
      id: uid(++number, 20), ref: `SUP-${String(number).padStart(6, '0')}`, version: 1, category, subject, status, priority,
      customer: b ? b.customer : null, booking: b ? bookingRef(b) : null, ground: null,
      payment: category === 'PAYMENT_DISPUTE' && b ? { id: uid(number, 21), amountMinor: b.totalMinor, status: 'CAPTURED', providerOrderId: `order_sample_${number}` } : null,
      disputedMinor: category === 'PAYMENT_DISPUTE' && b ? b.totalMinor : null,
      resolution: status === 'RESOLVED' || status === 'CLOSED' ? 'Explained the booking terms to the customer.' : null,
      assignedTo: status === 'OPEN' ? null : COLLEAGUE, createdAt: iso(at), updatedAt: iso(at + HOUR),
      resolvedAt: status === 'RESOLVED' || status === 'CLOSED' ? iso(at + 2 * HOUR) : null, createdBy: COLLEAGUE.displayName, messages: 0,
    };
    tickets.push(t);
    push(t.id, 'CUSTOMER', body, COLLEAGUE, at);
  };
  let seeded = false;
  const ensureSeeded = () => {
    if (seeded) return;
    seeded = true;
    const confirmed = deps.summaries().filter((b) => b.status === 'CONFIRMED' || b.status === 'COMPLETED');
    seed('BOOKING_DISPUTE', 'Ground was closed when the team arrived', 'HIGH', 'OPEN', confirmed[0] ?? null, 5, 'Customer called: the gate was locked at the booked time.');
    seed('PAYMENT_DISPUTE', 'Charged twice for one booking', 'URGENT', 'IN_PROGRESS', confirmed[1] ?? null, 20, 'Customer says the card was charged twice.');
    seed('GENERAL', 'How do I change my team name?', 'LOW', 'RESOLVED', null, 60, 'Customer asked by email how to change the team name on a booking.');
    Object.assign(tickets[1]!, { channel: 'APP', topic: 'PAYMENT' });
  };
  const reviews: Review[] = [];
  const reviewHistory = new Map<string, string>();
  let reviewsSeeded = false;
  const ensureReviews = () => {
    if (reviewsSeeded) return;
    reviewsSeeded = true;
    const done = deps.summaries().filter((b) => b.status === 'COMPLETED').slice(0, 6);
    const texts = ['Great outfield, lights were bright.', 'Pitch was uneven and the nets were torn.', 'Friendly staff, easy parking.', 'Terrible. Do not book.', 'Good value for a weekday slot.', 'Changing room was locked.'];
    done.forEach((b, i) => reviews.push({
      id: uid(i + 1, 22), organizationId: uid(1, 23), rating: [5, 2, 4, 1, 4, 2][i]!, body: texts[i]!, status: i === 3 ? 'HIDDEN' : 'PUBLISHED', hidden: i === 3,
      customer: b.customer, booking: bookingRef(b), bookedAt: b.createdAt,
      lastModeration: i === 3 ? { action: 'HIDDEN', reason: 'Abusive language', at: iso(t0 - 2 * DAY), by: COLLEAGUE.displayName } : null,
    }));
  };

  return {
    async supportDashboard(token) {
      const canManage = await can(token);
      ensureSeeded();
      ensureReviews();
      const actor = await deps.me(token);
      const open = tickets.filter((t) => OPEN_STATUSES.includes(t.status));
      const byCategory = Object.fromEntries(TICKET_CATEGORIES.map((c) => [c, {
        open: open.filter((t) => t.category === c).length,
        urgent: open.filter((t) => t.category === c && (t.priority === 'HIGH' || t.priority === 'URGENT')).length,
        resolved7d: tickets.filter((t) => t.category === c && t.resolvedAt && Date.parse(t.resolvedAt) > now() - 7 * DAY).length,
      }])) as SupportDashboard['byCategory'];
      const byStatus = Object.fromEntries(TICKET_STATUSES.map((s) => [s, tickets.filter((t) => t.status === s).length])) as SupportDashboard['byStatus'];
      const hours = tickets.filter((t) => t.resolvedAt).map((t) => (Date.parse(t.resolvedAt!) - Date.parse(t.createdAt)) / HOUR).sort((a, b) => a - b);
      return {
        canManage, byCategory, byStatus,
        unassigned: open.filter((t) => !t.assignedTo).length,
        mine: open.filter((t) => t.assignedTo?.id === actor.id).length,
        oldestOpenAt: open.map((t) => t.createdAt).sort()[0] ?? null,
        medianResolutionHours: hours.length ? Math.round(hours[Math.floor(hours.length / 2)]! * 10) / 10 : null,
        hiddenReviews: reviews.filter((r) => r.hidden).length,
        overdue: open.filter((t) => sla(t).overdue).length,
        escalated: open.filter((t) => t.escalated).length,
        fromApp: open.filter((t) => t.channel === 'APP').length,
        recent: [...open].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)).slice(0, 10).map(view),
      };
    },
    async supportTickets(token, q) {
      const canManage = await can(token);
      ensureSeeded();
      const needle = q.q?.trim().toLowerCase() ?? '';
      if (needle.length > 100) throw new ApiError(422, 'search too long');
      const rank = (p: TicketPriority) => TICKET_PRIORITIES.indexOf(p);
      if (q.queue) {
        const queued = tickets
          .filter((t) => OPEN_STATUSES.includes(t.status) && (q.queue === 'OVERDUE' ? sla(t).overdue : t.escalated))
          .sort((a, b) => a.createdAt.localeCompare(b.createdAt))
          .map(view);
        return { ...page(queued, q.limit, q.offset), canManage };
      }
      const rows = tickets
        .filter((t) => !q.category || t.category === q.category)
        .filter((t) => !q.view || OPEN_STATUSES.includes(t.status) === (q.view === 'OPEN'))
        .filter((t) => !needle || t.subject.toLowerCase().includes(needle) || t.ref.toLowerCase() === needle || (t.customer?.displayName.toLowerCase().includes(needle) ?? false) || t.booking?.ref.toLowerCase() === needle)
        .sort((a, b) => Number(!OPEN_STATUSES.includes(a.status)) - Number(!OPEN_STATUSES.includes(b.status)) || rank(a.priority) - rank(b.priority) || b.updatedAt.localeCompare(a.updatedAt))
        .map(view);
      return { ...page(rows, q.limit, q.offset), canManage };
    },
    async supportTicket(token, id) {
      const canManage = await can(token);
      ensureSeeded();
      const t = find(id);
      return { ...view(t), canManage, contact: t.customer ? { email: 'cu•••@example.com', phone: '+91••••••3210' } : null, thread: thread(id) };
    },
    async supportAssignees(token) {
      await requirePermission(token, 'support:view');
      const actor = await deps.me(token);
      const list = [COLLEAGUE];
      if ((await requirePermission(token, 'support:view')).includes('support:manage')) list.unshift(actor);
      return list;
    },
    async createTicket(token, input) {
      await requirePermission(token, 'support:manage');
      ensureSeeded();
      const actor = await deps.me(token);
      const subject = text(input.subject, 3, 120, 'Subject');
      const body = text(input.body, 1, 4000, 'Description');
      if (input.disputedMinor != null && (input.category !== 'PAYMENT_DISPUTE' || input.disputedMinor < 0)) throw new ApiError(422, 'An amount in dispute applies only to payment disputes');
      let booking: BookingSummary | null = null;
      if (input.category === 'BOOKING_DISPUTE' || input.category === 'PAYMENT_DISPUTE' || input.bookingId) {
        if (!input.bookingId?.trim()) throw new ApiError(422, 'Enter the booking this is about');
        booking = findBooking(input.bookingId);
        if (!booking) throw new ApiError(404, 'Booking not found');
      }
      let ground: { id: string; name: string } | null = null;
      if (input.category === 'GROUND_COMPLAINT' || input.groundId) {
        if (!input.groundId) throw new ApiError(422, 'Choose the ground');
        const g = deps.groundsApi ? await deps.groundsApi.ground(token, input.groundId).catch(() => null) : null;
        if (!g) throw new ApiError(404, 'Ground not found');
        ground = { id: g.id, name: g.name };
      }
      if (input.category === 'PAYMENT_DISPUTE' && booking && booking.status === 'PENDING_PAYMENT') throw new ApiError(422, 'This booking has no payment to dispute');
      const at = iso(now());
      const t: Stored = {
        ...FRESH,
        id: uid(++number, 20), ref: `SUP-${String(number).padStart(6, '0')}`, version: 1, category: input.category, subject, status: 'OPEN',
        priority: input.priority, customer: booking ? booking.customer : null, booking: booking ? bookingRef(booking) : null, ground,
        payment: input.category === 'PAYMENT_DISPUTE' && booking ? { id: uid(number, 21), amountMinor: booking.totalMinor, status: 'CAPTURED', providerOrderId: `order_sample_${number}` } : null,
        disputedMinor: input.disputedMinor ?? null, resolution: null, assignedTo: null, createdAt: at, updatedAt: at, resolvedAt: null, createdBy: actor.displayName, messages: 0,
      };
      tickets.push(t);
      push(t.id, 'CUSTOMER', body, actor);
      return view(t);
    },
    async updateTicket(token, id, change) {
      await requirePermission(token, 'support:manage');
      const actor = await deps.me(token);
      const t = find(id);
      const done = change.status === 'RESOLVED' || change.status === 'CLOSED';
      const resolution = change.resolution?.trim() || null;
      if (done && (!resolution || resolution.length < 3 || resolution.length > 1000)) throw new ApiError(422, 'Resolving or closing needs a resolution of 3 to 1000 characters');
      const assignees = [actor, COLLEAGUE];
      const assignee = change.assigneeId ? assignees.find((a) => a.id === change.assigneeId) : null;
      if (change.assigneeId && !assignee) throw new ApiError(422, 'That admin cannot handle support tickets');
      if (t.version !== change.version) throw new ApiError(409, 'Someone else changed this ticket. Reload and try again');
      if (t.status === 'CLOSED') throw new ApiError(409, 'Closed tickets cannot be changed');
      const events: string[] = [];
      if (t.status !== change.status) events.push(`Status: ${t.status} → ${change.status}`);
      if (t.priority !== change.priority) events.push(`Priority: ${t.priority} → ${change.priority}`);
      if ((t.assignedTo?.id ?? null) !== (change.assigneeId ?? null)) events.push(`Assigned to ${assignee?.displayName ?? 'nobody'}`);
      if (done && t.resolution !== resolution) events.push(`Resolution: ${resolution}`);
      if (!events.length) return view(t);
      const at = iso(now());
      const wasDone = t.status === 'RESOLVED'; // CLOSED was refused above
      Object.assign(t, {
        status: change.status, priority: change.priority, assignedTo: assignee ?? null, resolution: done ? resolution : null,
        resolvedAt: done ? (wasDone ? t.resolvedAt : at) : null, updatedAt: at, version: t.version + 1,
      });
      push(t.id, 'EVENT', events.join('; '), actor);
      return view(t);
    },
    async addTicketMessage(token, id, kind, body) {
      await requirePermission(token, 'support:manage');
      const actor = await deps.me(token);
      if (!['NOTE', 'CUSTOMER', 'REPLY'].includes(kind)) throw new ApiError(422, 'invalid message kind');
      const b = text(body, 1, 4000, 'Message');
      const t = find(id);
      if (t.status === 'CLOSED') throw new ApiError(409, 'Closed tickets cannot be changed');
      t.updatedAt = iso(now());
      if (kind === 'REPLY' && !t.firstResponseAt) t.firstResponseAt = t.updatedAt;
      return push(t.id, kind, b, actor);
    },
    async flagTicket(token, id, flags) {
      await requirePermission(token, 'support:manage');
      const actor = await deps.me(token);
      if ((flags.recommendation === 'REFUND_PARTIAL') !== (flags.recommendedMinor != null) || (flags.recommendedMinor ?? 0) < 0) {
        throw new ApiError(422, 'A partial refund recommendation needs an amount; other recommendations take none');
      }
      const t = find(id);
      if (t.version !== flags.version) throw new ApiError(409, 'Someone else changed this ticket. Reload and try again');
      if (t.status === 'CLOSED') throw new ApiError(409, 'Closed tickets cannot be changed');
      if (flags.recommendation && t.category === 'GENERAL') throw new ApiError(422, 'Recommendations apply to disputes and complaints');
      if (flags.recommendedMinor != null && t.disputedMinor != null && flags.recommendedMinor > t.disputedMinor) {
        throw new ApiError(422, 'The recommended amount cannot exceed the amount in dispute');
      }
      const events: string[] = [];
      if (t.escalated !== flags.escalated) events.push(flags.escalated ? 'Escalated' : 'Escalation cleared');
      if (t.recommendation !== flags.recommendation || t.recommendedMinor !== flags.recommendedMinor) {
        events.push(`Recommendation: ${flags.recommendation ?? 'none'}${flags.recommendedMinor != null ? ` (${flags.recommendedMinor} paise)` : ''} (recorded only; no refund is made)`);
      }
      if (!events.length) return view(t);
      const at = iso(now());
      Object.assign(t, {
        escalated: flags.escalated, escalatedAt: flags.escalated ? (t.escalatedAt ?? at) : null,
        recommendation: flags.recommendation, recommendedMinor: flags.recommendedMinor, updatedAt: at, version: t.version + 1,
      });
      push(t.id, 'EVENT', events.join('; '), actor);
      return view(t);
    },
    async supportReviews(token, q) {
      const canManage = await can(token);
      ensureReviews();
      if (q.rating != null && !(q.rating >= 1 && q.rating <= 5)) throw new ApiError(422, 'invalid rating');
      const rows = reviews
        .filter((r) => !q.view || r.hidden === (q.view === 'HIDDEN'))
        .filter((r) => q.rating == null || r.rating === q.rating)
        .sort((a, b) => (b.bookedAt ?? '').localeCompare(a.bookedAt ?? ''));
      return { ...page(rows, q.limit, q.offset), canManage };
    },
    async moderateReview(token, ref, action, reason) {
      await requirePermission(token, 'support:manage');
      const actor = await deps.me(token);
      const why = reason.trim();
      if (why.length < 3 || why.length > 300) throw new ApiError(422, 'A reason of 3 to 300 characters is required');
      ensureReviews();
      const r = reviews.find((x) => x.id === ref.id && x.organizationId === ref.organizationId);
      if (!r) throw new ApiError(404, 'Review not found');
      if (action === 'HIDE') {
        if (r.hidden) throw new ApiError(409, 'This review is already hidden');
        reviewHistory.set(r.id, r.status);
        Object.assign(r, { status: 'HIDDEN', hidden: true });
      } else {
        if (!r.hidden) throw new ApiError(409, 'This review is not hidden');
        Object.assign(r, { status: reviewHistory.get(r.id) ?? 'PUBLISHED', hidden: false });
      }
      r.lastModeration = { action: action === 'HIDE' ? 'HIDDEN' : 'RESTORED', reason: why, at: iso(now()), by: actor.displayName };
      return { ...r };
    },
  };
}
