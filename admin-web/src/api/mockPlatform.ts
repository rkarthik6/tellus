/**
 * SIMULATED master data and settings endpoints, for local development only.
 * Mirrors backend/database/admin_platform.sql:
 * - masters:view / masters:manage, with tax behind finance:configure;
 * - codes are immutable and unique;
 * - settings use optimistic versions;
 * - email templates need a subject and SMS bodies are capped at 480 characters;
 * - maintenance mode needs a message.
 */
import type { Permission } from '../permissions/roles';
import type {
  AdminPlatformApi,
  FeatureFlag,
  MaintenanceState,
  MasterEntry,
  MasterKind,
  NotificationTemplate,
  Setting,
} from '../types/platform';
import { ApiError } from './errors';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const CODED: MasterKind[] = ['countries', 'states', 'ball_types', 'match_formats', 'facility_types', 'tax_categories'];
const PARENT: Partial<Record<MasterKind, MasterKind>> = { states: 'countries', cities: 'states', localities: 'cities' };
const CHILD: Partial<Record<MasterKind, MasterKind>> = { countries: 'states', states: 'cities', cities: 'localities' };

let seq = 0;
const newId = () => `00000000-0000-4000-9000-${(++seq).toString(16).padStart(12, '0')}`;
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');

/** Simulated mode: where the saved app name lives, so the signed-out screens can read it too. */
export const MOCK_APP_NAME_KEY = 'pitchgo.simulated.appName';
export const mockAppName = () => localStorage.getItem(MOCK_APP_NAME_KEY) ?? 'pitchGo';

export function createMockPlatform(requirePermission: RequirePermission, now: () => number = Date.now): AdminPlatformApi {
  const branding = { version: localStorage.getItem(MOCK_APP_NAME_KEY) ? 1 : 0, updatedAt: null as string | null, updatedBy: null as string | null };
  const data: Record<MasterKind, MasterEntry[]> = {
    countries: [{ id: newId(), code: 'IN', name: 'India' }],
    states: [],
    cities: [],
    localities: [],
    ball_types: [{ id: newId(), code: 'TENNIS', name: 'Tennis' }, { id: newId(), code: 'LEATHER', name: 'Leather' }],
    match_formats: [
      { id: newId(), code: 'T10', name: 'Ten overs', overs: 10 },
      { id: newId(), code: 'T20', name: 'Twenty overs', overs: 20 },
      { id: newId(), code: 'ODI', name: 'Fifty overs', overs: 50 },
      { id: newId(), code: 'TEST', name: 'Multi-day, unlimited overs', overs: null },
    ],
    facility_types: [
      { id: newId(), code: 'PARKING', name: 'Parking' },
      { id: newId(), code: 'CHANGING_ROOMS', name: 'Changing rooms' },
      { id: newId(), code: 'FLOODLIGHTS', name: 'Floodlights' },
    ],
    tax_categories: [],
  };
  const india = data.countries[0]!;
  for (const [code, name, cities] of [['KA', 'Karnataka', ['Bengaluru']], ['TG', 'Telangana', ['Hyderabad']], ['TN', 'Tamil Nadu', ['Chennai', 'Coimbatore', 'Tiruppur']]] as const) {
    const st = { id: newId(), code, name, parent: { id: india.id, name: india.name } };
    data.states.push(st);
    for (const c of cities) data.cities.push({ id: newId(), name: c, parent: { id: st.id, name } });
  }

  const settings: Setting[] = [];
  const flags: FeatureFlag[] = [];
  const templates: NotificationTemplate[] = [];
  let maintenance: Omit<MaintenanceState, 'canManage'> = { enabled: false, message: null, updatedAt: null, updatedBy: null };

  const permFor = (kind: MasterKind, write: boolean): Permission => (kind === 'tax_categories' ? 'finance:configure' : write ? 'masters:manage' : 'masters:view');
  const withChildren = (kind: MasterKind, e: MasterEntry): MasterEntry => {
    const child = CHILD[kind];
    return child ? { ...e, children: data[child].filter((c) => c.parent?.id === e.id).length } : { ...e };
  };
  const code = (v: string | undefined) => {
    const c = (v ?? '').trim().toUpperCase();
    if (!/^[A-Z][A-Z0-9_]{1,29}$/.test(c)) throw new ApiError(422, 'Code must be 2 to 30 capital letters, digits or underscores, starting with a letter');
    return c;
  };
  const text = (v: string | null | undefined, lo: number, hi: number, what: string) => {
    const t = (v ?? '').trim();
    if (t.length < lo || t.length > hi) throw new ApiError(422, `${what} must be ${lo} to ${hi} characters`);
    return t;
  };

  return {
    async masters(token, kind, q) {
      const perms = await requirePermission(token, permFor(kind, false));
      const needle = q?.trim().toLowerCase();
      const items = data[kind]
        .filter((e) => !needle || [e.name, e.code, e.parent?.name].some((f) => f?.toLowerCase().includes(needle)))
        .map((e) => withChildren(kind, e))
        .sort((a, b) => (a.parent?.name ?? '').localeCompare(b.parent?.name ?? '') || a.name.localeCompare(b.name));
      return { kind, canManage: perms.includes(permFor(kind, true)), items };
    },
    async saveMaster(token, kind, id, input) {
      await requirePermission(token, permFor(kind, true));
      const name = text(input.name, 2, 80, 'Name');
      if (kind === 'tax_categories' && (input.rateBps === undefined || input.rateBps < 0 || input.rateBps > 10000)) throw new ApiError(422, 'Rate must be 0 to 100%');
      const list = data[kind];
      if (id) {
        const e = list.find((x) => x.id === id);
        if (!e) throw new ApiError(404, 'Entry not found');
        if (list.some((x) => x.id !== id && x.name === name && x.parent?.id === e.parent?.id && !CODED.includes(kind))) throw new ApiError(409, 'An entry with this code or name already exists');
        e.name = name;
        if (kind === 'match_formats') e.overs = input.overs ?? null;
        if (kind === 'tax_categories') e.rateBps = input.rateBps;
        return withChildren(kind, e);
      }
      const e: MasterEntry = { id: newId(), name };
      const parentKind = PARENT[kind];
      if (parentKind) {
        const p = data[parentKind].find((x) => x.id === input.parentId);
        if (!input.parentId) throw new ApiError(422, 'Choose where this belongs');
        if (!p) throw new ApiError(404, 'Parent not found');
        e.parent = { id: p.id, name: p.name };
      }
      if (CODED.includes(kind)) e.code = code(input.code);
      if (kind === 'match_formats') e.overs = input.overs ?? null;
      if (kind === 'tax_categories') e.rateBps = input.rateBps;
      const clash = e.code
        ? list.some((x) => x.code === e.code && (kind !== 'states' || x.parent?.id === e.parent?.id))
        : list.some((x) => x.name === name && x.parent?.id === e.parent?.id);
      if (clash) throw new ApiError(409, 'An entry with this code or name already exists');
      list.push(e);
      return withChildren(kind, e);
    },
    async cancellationPolicies(token) {
      await requirePermission(token, 'masters:view');
      return [
        { rules: [{ noticeMinutes: 1440, refundBps: 10000 }, { noticeMinutes: 360, refundBps: 5000 }, { noticeMinutes: 0, refundBps: 0 }], holdSeconds: 600, grounds: 18 },
        { rules: [{ noticeMinutes: 720, refundBps: 10000 }, { noticeMinutes: 0, refundBps: 0 }], holdSeconds: 600, grounds: 3 },
      ];
    },
    async settings(token) {
      const perms = await requirePermission(token, 'settings:view');
      return { canManage: perms.includes('settings:manage'), items: settings.map((s) => ({ ...s })).sort((a, b) => a.key.localeCompare(b.key)) };
    },
    async saveSetting(token, key, value, version) {
      await requirePermission(token, 'settings:manage');
      const k = key.trim().toLowerCase();
      if (!/^[a-z][a-z0-9_.]{2,60}$/.test(k) || k === 'maintenance_mode') throw new ApiError(422, 'Key must be 3 to 61 lowercase letters, digits, dots or underscores');
      if (k === 'branding.app_name') throw new ApiError(422, 'Change the app name in the App name section');
      const cur = settings.find((s) => s.key === k);
      if (version === null) {
        if (cur) throw new ApiError(409, 'This setting already exists');
        const s = { key: k, value, version: 1, updatedAt: iso(now()), updatedBy: 'You (simulated)' };
        settings.push(s);
        return { ...s };
      }
      if (!cur) throw new ApiError(404, 'Setting not found');
      if (cur.version !== version) throw new ApiError(409, 'Someone else changed this setting. Reload and try again');
      Object.assign(cur, { value, version: cur.version + 1, updatedAt: iso(now()), updatedBy: 'You (simulated)' });
      return { ...cur };
    },
    async branding(token) {
      const perms = await requirePermission(token, 'settings:view');
      return { ...branding, appName: mockAppName(), canManage: perms.includes('settings:manage') };
    },
    async saveBranding(token, appName, version) {
      const perms = await requirePermission(token, 'settings:manage');
      const name = appName.replace(/\s+/g, ' ').trim();
      if (name.length < 2 || name.length > 40 || /[<>]/.test(name)) throw new ApiError(422, 'App name must be 2 to 40 characters, without < or >');
      if (version !== branding.version) throw new ApiError(409, 'Someone else changed the app name. Reload and try again');
      localStorage.setItem(MOCK_APP_NAME_KEY, name);
      Object.assign(branding, { version: branding.version + 1, updatedAt: iso(now()), updatedBy: 'You (simulated)' });
      return { ...branding, appName: name, canManage: perms.includes('settings:manage') };
    },
    async featureFlags(token) {
      const perms = await requirePermission(token, 'settings:view');
      return { canManage: perms.includes('settings:manage'), items: flags.map((f) => ({ ...f })).sort((a, b) => a.code.localeCompare(b.code)) };
    },
    async saveFeatureFlag(token, rawCode, enabled, description) {
      await requirePermission(token, 'settings:manage');
      const c = code(rawCode);
      let f = flags.find((x) => x.code === c);
      if (!f) {
        f = { id: newId(), code: c, enabled, description: description?.trim() || null, updatedAt: iso(now()), updatedBy: 'You (simulated)' };
        flags.push(f);
      } else Object.assign(f, { enabled, description: description?.trim() || f.description, updatedAt: iso(now()), updatedBy: 'You (simulated)' });
      return { ...f };
    },
    async templates(token) {
      await requirePermission(token, 'settings:manage');
      return templates.map((t) => ({ ...t, versions: [...t.versions] })).sort((a, b) => a.code.localeCompare(b.code));
    },
    async createTemplate(token, rawCode, channel, subject, body) {
      await requirePermission(token, 'settings:manage');
      const c = code(rawCode);
      if (templates.some((t) => t.code === c)) throw new ApiError(409, 'A template with this code already exists');
      const t: NotificationTemplate = { id: newId(), code: c, channel, versions: [] };
      addVersion(t, subject, body);
      templates.push(t);
      return { ...t, versions: [...t.versions] };
    },
    async addTemplateVersion(token, id, subject, body) {
      await requirePermission(token, 'settings:manage');
      const t = templates.find((x) => x.id === id);
      if (!t) throw new ApiError(404, 'Template not found');
      addVersion(t, subject, body);
      return { ...t, versions: [...t.versions] };
    },
    async paymentGateway(token) {
      await requirePermission(token, 'settings:view');
      return {
        provider: 'simulated', mode: null, keyIdPrefix: null, keySecretConfigured: false, webhookSecretConfigured: false,
        liveEnabled: false, usable: false, webhooks: { byStatus: {}, lastReceivedAt: null },
      };
    },
    async firebase(token) {
      await requirePermission(token, 'settings:view');
      return { projectConfigured: false, projectId: null, credentialsConfigured: false, credentialsFilePresent: false, localDevSignIn: true, mockIdentity: true, identityStore: 'memory' };
    },
    async health(token) {
      await requirePermission(token, 'settings:view');
      return {
        api: { version: '0.1.0', environment: 'simulated', uptimeSeconds: 0 },
        database: { reachable: false, roundTripMs: 0, migration: 'simulated (no database)', postgres: '—', time: iso(now()) },
        redis: { configured: false, reachable: null },
        stores: { booking: 'memory', owner: 'memory', identity: 'memory' },
      };
    },
    async jobs(token) {
      await requirePermission(token, 'settings:view');
      return { jobs: [], recentJobs: [], outbox: { published: 0, pending: 0, oldestPendingAt: null, byType: [] }, webhooks: { byStatus: {}, lastReceivedAt: null } };
    },
    async maintenance(token) {
      const perms = await requirePermission(token, 'settings:view');
      return { ...maintenance, canManage: perms.includes('settings:manage') };
    },
    async setMaintenance(token, enabled, message) {
      await requirePermission(token, 'settings:manage');
      const msg = message?.trim() || null;
      if ((enabled && (!msg || msg.length < 5)) || (msg && msg.length > 200)) {
        throw new ApiError(422, 'Turning maintenance on needs a message of 5 to 200 characters for customers');
      }
      maintenance = { enabled, message: msg, updatedAt: iso(now()), updatedBy: 'You (simulated)' };
      return { ...maintenance, canManage: true };
    },
  };

  function addVersion(t: NotificationTemplate, subject: string | null, body: string) {
    const b = text(body, 1, 2000, 'Message');
    const s = subject?.trim() || null;
    if (t.channel === 'EMAIL' && (!s || s.length > 150)) throw new ApiError(422, 'Email templates need a subject of up to 150 characters');
    if (t.channel === 'SMS' && b.length > 480) throw new ApiError(422, 'SMS messages are limited to 480 characters');
    t.versions.unshift({ version: (t.versions[0]?.version ?? 0) + 1, subject: t.channel === 'EMAIL' ? s : null, body: b });
  }
}
