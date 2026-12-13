/**
 * SIMULATED owners and grounds endpoints, for local development only.
 *
 * Deterministic fictional data. Enforces the same rules as backend/database/admin_partners.sql:
 * - each endpoint checks its permission;
 * - application transitions (PENDING→APPROVED|REJECTED, APPROVED→SUSPENDED, SUSPENDED→APPROVED);
 * - reasons are required for reject, suspend and deactivate;
 * - a rejected ground is deactivated and cannot be activated until approved;
 * - closures cannot overlap bookings or other closures.
 */
import type { Permission } from '../permissions/roles';
import type { Page } from '../types/admin';
import type {
  AdminPartnersApi,
  ApplicationDetail,
  ApplicationStatus,
  CalendarEntry,
  Closure,
  DayHours,
  GroundDetail,
  GroundSummary,
  OwnerDetail,
  OwnerSummary,
  StatusEvent,
} from '../types/partners';
import { ApiError } from './errors';
import { maskPhone } from './mockAdminData';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const BUSINESSES = ['Sample Willow Sports', 'Sample Boundary Line', 'Sample Green Crease', 'Sample Silly Point', 'Sample Cover Drive', 'Sample Long Off', 'Sample Third Man', 'Sample Square Leg'];
const CITIES = ['Chennai', 'Bengaluru', 'Hyderabad', 'Coimbatore'];
const PEOPLE = ['Arun Kumar', 'Lakshmi Rao', 'Vijay Menon', 'Divya Iyer', 'Suresh Nair', 'Anitha Das', 'Ramesh Pillai', 'Geetha Reddy'];
const HOUR = 3_600_000;
const DAY = 24 * HOUR;

interface MockApplication {
  id: string;
  ownerId: string;
  status: ApplicationStatus;
  city: string;
  submittedAt: string;
  reviewedAt: string | null;
  reason: string | null;
  submittedBy: { id: string; displayName: string };
  reviewedBy: { id: string; displayName: string } | null;
}

interface MockOwner {
  id: string;
  name: string;
  contactName: string;
  phone: string;
  history: StatusEvent[];
  application: MockApplication | null;
  platformOwned?: boolean;
}

interface MockGround extends GroundSummary {
  createdBy: string | null;
  areaList: GroundDetail['areaList'];
  hours: DayHours[];
  verifications: GroundDetail['verifications'];
}

interface MockBlock extends Closure {
  period: [number, number];
}

const uuid = (n: number, kind: number) => `00000000-0000-4000-${(8000 + kind).toString()}-${n.toString(16).padStart(12, '0')}`;
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');

function page<T>(all: T[], limit = 25, offset = 0): Page<T> {
  if (limit < 1 || limit > 100 || offset < 0) throw new ApiError(422, 'Some details are not valid.');
  return { total: all.length, limit, offset, items: all.slice(offset, offset + limit) };
}

function matches(q: string | null | undefined, ...fields: (string | null | undefined)[]): boolean {
  const needle = q?.trim().toLowerCase();
  return !needle || fields.some((f) => f?.toLowerCase().includes(needle));
}

function needReason(reason: string | null | undefined, required: boolean): string | null {
  const v = reason?.trim() || null;
  if ((required && !v) || (v && (v.length < 3 || v.length > 300))) throw new ApiError(422, 'A reason of 3 to 300 characters is required');
  return v;
}

export function createMockPartners(requirePermission: RequirePermission, now: () => number = Date.now): AdminPartnersApi {
  const start = now();
  const statuses: ApplicationStatus[] = ['PENDING', 'PENDING', 'PENDING', 'APPROVED', 'APPROVED', 'APPROVED', 'SUSPENDED', 'REJECTED'];
  const owners: MockOwner[] = BUSINESSES.map((name, i) => {
    const ownerId = uuid(i + 1, 1);
    const submittedAt = iso(start - (20 - i) * DAY);
    const status = statuses[i]!;
    const decided = status !== 'PENDING';
    const app: MockApplication = {
      id: uuid(i + 1, 2),
      ownerId,
      status,
      city: CITIES[i % CITIES.length]!,
      submittedAt,
      reviewedAt: decided ? iso(start - (10 - i) * DAY) : null,
      reason: status === 'SUSPENDED' ? 'Repeated late cancellations' : status === 'REJECTED' ? 'Ground photos did not match the address' : null,
      submittedBy: { id: uuid(i + 1, 3), displayName: PEOPLE[i]! },
      reviewedBy: decided ? { id: uuid(99, 3), displayName: 'Sample Reviewer' } : null,
    };
    const history: StatusEvent[] = [{ status: 'PENDING', at: submittedAt, by: PEOPLE[i]! }];
    if (decided) history.unshift({ status: status === 'SUSPENDED' ? 'APPROVED' : status, at: app.reviewedAt!, by: 'Sample Reviewer' });
    if (status === 'SUSPENDED') history.unshift({ status, at: iso(start - 2 * DAY), by: 'Sample Reviewer' });
    return { id: ownerId, name, contactName: PEOPLE[i]!, phone: `+9198765${(43210 + i).toString()}`, history, application: app };
  });
  // Catalogue organizations have no application.
  owners.push({ id: uuid(50, 1), name: 'Sample Catalogue Org', contactName: 'Catalogue', phone: '+919800000000', history: [], application: null });

  const grounds: MockGround[] = [];
  owners.forEach((o, i) => {
    if (o.application && !['APPROVED', 'SUSPENDED'].includes(o.application.status)) return;
    const count = o.application ? 1 + (i % 2) : 3;
    for (let k = 0; k < count; k++) {
      const n = grounds.length + 1;
      const own = !!o.application;
      grounds.push({
        id: uuid(n, 4),
        name: `${o.name} Ground ${k + 1}`,
        owner: { id: o.id, name: o.name },
        city: CITIES[n % CITIES.length]!,
        location: `${CITIES[n % CITIES.length]} sample locality ${n}`,
        active: !(own && k === 1),
        verification: own ? (k === 0 ? 'PENDING' : 'APPROVED') : 'UNREVIEWED',
        source: own ? 'OWNER' : 'CATALOGUE',
        areas: 2,
        fullMinor: [120000, 150000, 90000, 400000, 30000][n % 5]!,
        facilities: ['Parking', 'Floodlights'].slice(0, 1 + (n % 2)),
        imageLabels: own ? ['Front gate', 'Pitch view'] : [],
        updatedAt: iso(start - n * HOUR),
        createdBy: own ? o.application!.submittedBy.id : null,
        areaList: ['Main', 'Practice'].map((name, j) => ({
          id: uuid(n * 10 + j, 5), name, sortOrder: j, retired: false, resources: 1,
          priceMinor: [120000, 150000, 90000, 400000, 30000][n % 5]!, formats: ['T10', 'T20'], upcomingBookings: (n + j) % 3,
        })),
        hours: Array.from({ length: 7 }, (_, weekday) => ({ weekday, opens: 6, closes: 22 })),
        verifications: own && k === 1 ? [{ status: 'APPROVED', reason: null, at: iso(start - 5 * DAY), by: 'Sample Reviewer' }] : [],
      });
    }
  });

  const blocks: MockBlock[] = [];
  const bookings: { groundId: string; areaId: string; period: [number, number]; label: string }[] = [];
  grounds.slice(0, 4).forEach((g, i) => {
    const dayStart = Math.floor((start + 5.5 * HOUR) / DAY) * DAY - 5.5 * HOUR + (i + 1) * DAY;
    bookings.push({ groundId: g.id, areaId: g.areaList[0]!.id, period: [dayStart + 18 * HOUR, dayStart + 21 * HOUR], label: 'Sample customer' });
    blocks.push(makeBlock(g, g.areaList[1]!, [dayStart + 7 * HOUR, dayStart + 10 * HOUR], 'Outfield mowing', blocks.length));
  });

  function makeBlock(g: MockGround, area: { id: string; name: string }, period: [number, number], reason: string, n: number): MockBlock {
    return {
      id: uuid(n + 1, 6), ground: { id: g.id, name: g.name }, area: { id: area.id, name: area.name },
      startsAt: iso(period[0]), endsAt: iso(period[1]), kind: 'MAINTENANCE', reason, releasedAt: null,
      createdBy: { id: uuid(99, 3), displayName: 'Sample Operations' }, period,
    };
  }

  const ownerStatus = (o: MockOwner) => o.application?.status ?? 'UNVERIFIED';
  const groundsOf = (o: MockOwner) => grounds.filter((g) => g.owner.id === o.id);
  const summary = (g: MockGround): GroundSummary => {
    const { createdBy: _c, areaList: _a, hours: _h, verifications: _v, ...rest } = g;
    return { ...rest, facilities: [...g.facilities], imageLabels: [...g.imageLabels] };
  };
  const ownerSummary = (o: MockOwner): OwnerSummary => ({
    id: o.id, name: o.name, status: ownerStatus(o), contactName: o.contactName, phone: maskPhone(o.phone), city: o.application?.city ?? null,
    applicationId: o.application?.id ?? null, submittedAt: o.application?.submittedAt ?? null, reviewedAt: o.application?.reviewedAt ?? null,
    grounds: groundsOf(o).length, activeGrounds: groundsOf(o).filter((g) => g.active).length, platformOwned: !!o.platformOwned,
  });
  const appSummary = (o: MockOwner) => {
    const a = o.application!;
    return { ...a, businessName: o.name, contactName: o.contactName, phone: maskPhone(o.phone), documents: 0, platformOwned: !!o.platformOwned };
  };
  const findGround = (id: string) => {
    const g = grounds.find((x) => x.id === id);
    if (!g) throw new ApiError(404, 'Ground not found');
    return g;
  };
  const findApp = (id: string) => {
    const o = owners.find((x) => x.application?.id === id);
    if (!o) throw new ApiError(404, 'Application not found');
    return o;
  };
  const activeBlocks = () => blocks.filter((b) => !b.releasedAt);
  const strip = ({ period: _p, ...b }: MockBlock): Closure => b;

  async function detail(token: string, id: string): Promise<GroundDetail> {
    const permissions = await requirePermission(token, 'grounds:view');
    const g = findGround(id);
    return {
      ...summary(g), areaList: g.areaList.map((a) => ({ ...a })), hours: g.hours.map((h) => ({ ...h })), verifications: [...g.verifications],
      closures: activeBlocks().filter((b) => b.ground.id === id && b.period[1] > now()).sort((a, b) => a.period[0] - b.period[0]).map(strip),
      canVerify: permissions.includes('grounds:verify'), canManage: permissions.includes('grounds:manage'),
    };
  }

  return {
    async owners(token, q) {
      await requirePermission(token, 'owners:view');
      const rows = owners
        .filter((o) => (q.status ? ownerStatus(o) === q.status : ['APPROVED', 'SUSPENDED', 'UNVERIFIED'].includes(ownerStatus(o))))
        .filter((o) => matches(q.q, o.name, o.contactName, o.phone, o.id))
        .sort((a, b) => a.name.localeCompare(b.name));
      return page(rows.map(ownerSummary), q.limit, q.offset);
    },
    async owner(token, id): Promise<OwnerDetail> {
      await requirePermission(token, 'owners:view');
      const o = owners.find((x) => x.id === id);
      if (!o) throw new ApiError(404, 'Owner not found');
      const approved = o.application && ['APPROVED', 'SUSPENDED'].includes(o.application.status);
      return {
        ...ownerSummary(o), phone: o.phone, contacts: [{ name: o.contactName, phone: o.phone }],
        settings: { timezone: 'Asia/Kolkata', currency: 'INR' }, addresses: [],
        members: approved ? [{ id: `${o.id}-member`, userId: o.application!.submittedBy.id, displayName: o.contactName,
          status: o.application!.status === 'SUSPENDED' ? 'SUSPENDED' : 'ACTIVE', roles: ['OWNER'] }] : [],
        groundList: groundsOf(o).map(summary), history: [...o.history], payoutAccounts: [],
      };
    },
    async applications(token, q) {
      await requirePermission(token, 'owners:view');
      const rows = owners
        .filter((o) => o.application && (!q.status || o.application.status === q.status))
        .filter((o) => matches(q.q, o.name, o.contactName, o.phone, o.application!.city, o.application!.id))
        .sort((a, b) => a.application!.submittedAt.localeCompare(b.application!.submittedAt));
      return page(rows.map(appSummary), q.limit, q.offset);
    },
    async application(token, id): Promise<ApplicationDetail> {
      const permissions = await requirePermission(token, 'owners:view');
      const o = findApp(id);
      return { ...appSummary(o), phone: o.phone, selfSubmitted: false, canDecide: permissions.includes('owners:verify'), history: [...o.history], documentList: [] };
    },
    async decideApplication(token, id, decision, reason, platformOwned = false) {
      await requirePermission(token, 'owners:verify');
      const o = findApp(id);
      const a = o.application!;
      if (platformOwned && decision !== 'APPROVED') throw new ApiError(422, 'Only an approval can mark the owner as PitchGo-owned.');
      const allowed = [['PENDING', 'APPROVED'], ['PENDING', 'REJECTED'], ['APPROVED', 'SUSPENDED'], ['SUSPENDED', 'APPROVED']];
      if (!allowed.some(([f, t]) => f === a.status && t === decision)) {
        throw new ApiError(409, `This application is ${a.status} and cannot be changed to ${decision}`);
      }
      const why = needReason(reason, decision !== 'APPROVED');
      Object.assign(a, { status: decision, reason: why, reviewedAt: iso(now()), reviewedBy: { id: uuid(98, 3), displayName: 'You (simulated)' } });
      o.history.unshift({ status: decision, at: iso(now()), by: 'You (simulated)' });
      if (platformOwned) o.platformOwned = true;
      return appSummary(o);
    },
    async setOwnerPlatform(token, id, platformOwned) {
      await requirePermission(token, 'owners:verify');
      const o = owners.find((x) => x.id === id);
      if (!o) throw new ApiError(404, 'Owner not found');
      o.platformOwned = platformOwned;
      return ownerSummary(o);
    },
    async payoutAccounts(token, q) {
      await requirePermission(token, 'owners:verify');
      return page([], q.limit, q.offset);
    },
    async grounds(token, q) {
      await requirePermission(token, 'grounds:view');
      const rows = grounds
        .filter((g) => matches(q.q, g.name, g.location, g.owner.name, g.id))
        .filter((g) => (q.view === 'PENDING' ? g.verification === 'PENDING' : q.view === 'INACTIVE' ? !g.active : q.view === 'IMAGES' ? g.imageLabels.length > 0 : true))
        .filter((g) => !q.verification || g.verification === q.verification)
        .sort((a, b) => a.name.localeCompare(b.name));
      return page(rows.map(summary), q.limit, q.offset);
    },
    ground: detail,
    async verifyGround(token, id, decision, reason) {
      await requirePermission(token, 'grounds:verify');
      const g = findGround(id);
      if (g.verification === decision) throw new ApiError(409, `This ground is already ${decision}`);
      const why = needReason(reason, decision === 'REJECTED');
      g.verification = decision;
      g.verifications.unshift({ status: decision, reason: why, at: iso(now()), by: 'You (simulated)' });
      if (decision === 'REJECTED') g.active = false;
      return summary(g);
    },
    async setGroundActive(token, id, active, reason) {
      await requirePermission(token, 'grounds:manage');
      const g = findGround(id);
      if (g.active === active) throw new ApiError(409, `This ground is already ${active ? 'active' : 'inactive'}`);
      if (active && g.verification === 'REJECTED') throw new ApiError(409, 'A rejected ground must be approved before it is activated');
      needReason(reason, !active);
      g.active = active;
      return summary(g);
    },
    async removeGroundImage(token, id, label, reason) {
      await requirePermission(token, 'grounds:verify');
      const g = findGround(id);
      needReason(reason, true);
      if (!g.imageLabels.includes(label)) throw new ApiError(404, 'Image not found');
      g.imageLabels = g.imageLabels.filter((l) => l !== label);
      return summary(g);
    },
    async setGroundFacilities(token, id, labels) {
      await requirePermission(token, 'grounds:manage');
      const g = findGround(id);
      const clean = [...new Set(labels.map((l) => l.trim()).filter(Boolean))].sort();
      if (clean.length > 20 || clean.some((l) => l.length > 40)) throw new ApiError(422, 'At most 20 facilities of up to 40 characters');
      g.facilities = clean;
      return summary(g);
    },
    async renameArea(token, groundId, areaId, name) {
      await requirePermission(token, 'grounds:manage');
      const g = findGround(groundId);
      const area = g.areaList.find((a) => a.id === areaId);
      if (!area) throw new ApiError(404, 'Playing area not found');
      const n = name.trim();
      if (!n || n.length > 80) throw new ApiError(422, 'Name must be 1 to 80 characters');
      if (g.areaList.some((a) => a.id !== areaId && !a.retired && a.name.toLowerCase() === n.toLowerCase())) {
        throw new ApiError(409, 'Another playing area already has this name');
      }
      area.name = n;
      return detail(token, groundId);
    },
    async setGroundHours(token, id, hours) {
      await requirePermission(token, 'grounds:manage');
      const g = findGround(id);
      for (const h of hours) {
        if ('closed' in h) g.hours[h.weekday] = { weekday: h.weekday, opens: null, closes: null };
        else if (h.opens >= h.closes) throw new ApiError(422, 'Opening hour must be before closing hour');
        else g.hours[h.weekday] = { weekday: h.weekday, opens: h.opens, closes: h.closes };
      }
      return detail(token, id);
    },
    async closures(token, q) {
      await requirePermission(token, 'grounds:manage');
      const t = now();
      const rows = blocks
        .filter((b) => !q.ground || b.ground.id === q.ground)
        .filter((b) => (q.view === 'UPCOMING' ? !b.releasedAt && b.period[1] > t : q.view === 'PAST' ? !b.releasedAt && b.period[1] <= t : q.view === 'RELEASED' ? !!b.releasedAt : true))
        .sort((a, b) => (q.view === 'UPCOMING' ? a.period[0] - b.period[0] : b.period[0] - a.period[0]));
      return page(rows.map(strip), q.limit, q.offset);
    },
    async createClosure(token, groundId, startsAt, endsAt, reason) {
      await requirePermission(token, 'grounds:manage');
      const g = findGround(groundId);
      const why = needReason(reason, true)!;
      const from = Date.parse(startsAt);
      const to = Date.parse(endsAt);
      if (!(from < to) || from <= now() || to - from > 90 * DAY) throw new ApiError(422, 'A closure must start in the future and last up to 90 days');
      const overlaps = (p: [number, number]) => p[0] < to && from < p[1];
      if (bookings.some((b) => b.groundId === groundId && overlaps(b.period)) || activeBlocks().some((b) => b.ground.id === groundId && overlaps(b.period))) {
        throw new ApiError(409, 'A booking or another closure overlaps this period');
      }
      const made = g.areaList.filter((a) => !a.retired).map((a) => makeBlock(g, a, [from, to], why, blocks.length));
      made.forEach((b, i) => {
        b.id = uuid(blocks.length + i + 1, 6);
        b.createdBy = { id: uuid(98, 3), displayName: 'You (simulated)' };
      });
      blocks.push(...made);
      return made.map(strip);
    },
    async releaseClosure(token, id) {
      await requirePermission(token, 'grounds:manage');
      const b = blocks.find((x) => x.id === id);
      if (!b) throw new ApiError(404, 'Closure not found');
      if (b.releasedAt) throw new ApiError(409, 'This closure is already released');
      b.releasedAt = iso(now());
      return strip(b);
    },
    async groundCalendar(token, id, day) {
      await requirePermission(token, 'grounds:view');
      const g = findGround(id);
      const from = Date.parse(`${day}T00:00:00+05:30`);
      const to = from + DAY;
      const weekday = new Date(`${day}T12:00:00+05:30`).getUTCDay();
      const inDay = (p: [number, number]) => p[0] < to && from < p[1];
      return {
        ground: { id: g.id, name: g.name },
        day,
        areas: g.areaList.filter((a) => !a.retired).map((a) => ({
          id: a.id, name: a.name, opens: g.hours[weekday]!.opens, closes: g.hours[weekday]!.closes,
          entries: [
            ...bookings.filter((b) => b.areaId === a.id && inDay(b.period)).map((b, i): CalendarEntry => ({
              kind: 'BOOKING', id: `${a.id}-b${i}`, status: 'CONFIRMED', startsAt: iso(b.period[0]), endsAt: iso(b.period[1]), label: b.label })),
            ...activeBlocks().filter((b) => b.area.id === a.id && inDay(b.period)).map((b): CalendarEntry => ({
              kind: 'CLOSURE', id: b.id, status: b.kind, startsAt: b.startsAt, endsAt: b.endsAt, label: b.reason })),
          ].sort((x, y) => x.startsAt.localeCompare(y.startsAt)),
        })),
      };
    },
    async pricing(token, q) {
      await requirePermission(token, 'grounds:verify');
      const active = grounds.filter((g) => g.active);
      const prices = active.map((g) => g.fullMinor).filter((p): p is number => p !== null).sort((a, b) => a - b);
      const mid = prices.length ? (prices.length % 2 ? prices[(prices.length - 1) / 2]! : (prices[prices.length / 2 - 1]! + prices[prices.length / 2]!) / 2) : null;
      const rows = active
        .filter((g) => matches(q.q, g.name, g.owner.name))
        .map((g) => {
          const dev = mid && g.fullMinor !== null ? Math.round(((g.fullMinor - mid) * 100) / mid) : null;
          return { id: g.id, name: g.name, owner: g.owner.name, fullMinor: g.fullMinor, deviationPercent: dev, outlier: dev === null || Math.abs(dev) > 50 };
        })
        .filter((r) => q.flag === 'ALL' || r.outlier)
        .sort((a, b) => Math.abs(b.deviationPercent ?? 100000) - Math.abs(a.deviationPercent ?? 100000) || a.name.localeCompare(b.name));
      return { ...page(rows, q.limit, q.offset), medianMinor: mid === null ? null : Math.round(mid) };
    },
  };
}

