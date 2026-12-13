/**
 * SIMULATED security and administration (ADM-099–108), for local development only.
 * Mirrors backend/database/admin_security.sql: security:view to read, audit:view for the audit log,
 * security:manage to suspend, reactivate and revoke sessions, admins:manage for roles and invitations.
 * Nobody changes their own account; only a super admin changes a super admin; the last active super admin
 * is protected. Changes here do not sign anyone out of the simulated auth.
 */
import { MOCK_ACCOUNTS } from './mockAuthApi';
import { ROLE_LABELS, ROLE_PERMISSIONS, ROLES, type AdminRole, type Permission } from '../permissions/roles';
import type { AdminAuthApi } from '../types/auth';
import type { Page } from '../types/admin';
import type {
  AdminAccount,
  AdminInvitation,
  AdminPerson,
  AdminSecurityApi,
  AuditEntry,
  LiveSession,
  LoginAttempt,
  LoginOutcome,
} from '../types/security';
import { ApiError } from './errors';

type RequirePermission = (token: string, permission: Permission) => Promise<Permission[]>;

const DAY = 86_400_000;
const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
const istDate = (ms: number) => new Date(ms + 5.5 * 3_600_000).toISOString().slice(0, 10);
const uuid = (n: number) => `00000000-0000-4000-a000-${String(n).padStart(12, '0')}`;

function page<T>(items: T[], q: { limit?: number; offset?: number }): Page<T> {
  const limit = Math.min(Math.max(q.limit ?? 25, 1), 100);
  const offset = Math.max(q.offset ?? 0, 0);
  return { total: items.length, limit, offset, items: items.slice(offset, offset + limit) };
}

interface MockAdmin extends AdminPerson {
  createdAt: string;
  history: { from: string; to: string; at: string }[];
}

export function createMockSecurity(auth: AdminAuthApi, requirePermission: RequirePermission, now: () => number): AdminSecurityApi {
  const t0 = now();
  const admins: MockAdmin[] = MOCK_ACCOUNTS.map((a, i) => ({
    id: `adm_${String(i + 1).padStart(4, '0')}`,
    displayName: a.name,
    email: a.email,
    status: 'ACTIVE',
    roles: [...a.roles].sort(),
    mfaEnrolled: true,
    createdAt: iso(t0 - (60 - i) * DAY),
    history: [],
  }));
  const sessions: LiveSession[] = admins.slice(0, 5).map((a, i) => ({
    id: uuid(500 + i),
    admin: { id: a.id, displayName: a.displayName },
    createdAt: iso(t0 - (i + 1) * 3_600_000),
    lastActiveAt: iso(t0 - i * 600_000),
    expiresAt: iso(t0 + 7 * 3_600_000),
    userAgent: 'Sample browser',
    ipAddress: `10.0.0.${i + 10}`,
    current: false,
  }));
  const invitations: AdminInvitation[] = [];
  const audit: AuditEntry[] = [];
  const outcomes: LoginOutcome[] = ['SUCCESS', 'SUCCESS', 'PASSWORD_FAILED', 'SUCCESS', 'MFA_FAILED', 'NOT_ADMIN', 'SUCCESS', 'LOCKED'];
  const logins: LoginAttempt[] = Array.from({ length: 40 }, (_, i) => {
    const outcome = outcomes[i % outcomes.length]!;
    const a = admins[i % admins.length]!;
    return {
      id: uuid(1000 + i),
      at: iso(t0 - i * 4 * 3_600_000),
      outcome,
      reason: outcome === 'LOCKED' ? 'Too many failed attempts' : null,
      account: outcome === 'NOT_ADMIN' ? null : { id: a.id, displayName: a.displayName },
      source: `a1b2c3d4${String(i % 7).padStart(2, '0')}`,
    };
  });
  let seq = 0;

  async function actor(token: string, permission: Permission) {
    await requirePermission(token, permission);
    const me = await auth.me(token);
    return { me, can: (p: Permission) => me.permissions.includes(p) };
  }

  function log(by: { id: string; displayName: string }, action: string, targetType: string, targetId: string, details: Record<string, unknown>) {
    audit.unshift({ id: uuid(5000 + ++seq), at: iso(now()), action, actor: { id: by.id, displayName: by.displayName }, targetType, targetId, details, ipAddress: '127.0.0.1' });
  }

  function target(meId: string, meRoles: readonly AdminRole[], id: string): MockAdmin {
    const t = admins.find((a) => a.id === id);
    if (!t) throw new ApiError(404, 'Admin not found');
    if (t.id === meId) throw new ApiError(403, 'You cannot change your own account here');
    if (t.roles.includes('SUPER_ADMIN') && !meRoles.includes('SUPER_ADMIN')) throw new ApiError(403, 'Only a super admin can change a super admin');
    return t;
  }

  const lastSuper = (id: string) =>
    admins.some((a) => a.id === id && a.status === 'ACTIVE' && a.roles.includes('SUPER_ADMIN')) &&
    !admins.some((a) => a.id !== id && a.status === 'ACTIVE' && a.roles.includes('SUPER_ADMIN'));

  const person = (a: MockAdmin): AdminPerson => ({ id: a.id, displayName: a.displayName, email: a.email, status: a.status, roles: [...a.roles], mfaEnrolled: a.mfaEnrolled });
  const live = (id: string) => sessions.filter((s) => s.admin.id === id);

  function inviteStatus(i: AdminInvitation): AdminInvitation['status'] {
    if (i.revokedAt) return 'REVOKED';
    if (admins.some((a) => a.email === i.email)) return 'ACCEPTED';
    return Date.parse(i.expiresAt) <= now() ? 'EXPIRED' : 'PENDING';
  }
  const withStatus = (i: AdminInvitation): AdminInvitation => ({ ...i, status: inviteStatus(i) });

  function range(from: string | null | undefined, to: string | null | undefined, dflt: number, max: number) {
    const t = to ?? istDate(now());
    const f = from ?? istDate(Date.parse(t) - (dflt - 1) * DAY);
    if (t < f) throw new ApiError(422, 'invalid date range');
    if ((Date.parse(t) - Date.parse(f)) / DAY + 1 > max) throw new ApiError(422, 'date range too long');
    return { from: f, to: t, has: (at: string) => istDate(Date.parse(at)) >= f && istDate(Date.parse(at)) <= t };
  }

  return {
    async securityAdmins(token, q) {
      const { me } = await actor(token, 'security:view');
      const s = q.q?.trim().toLowerCase() ?? '';
      const rows: AdminAccount[] = admins
        .filter((a) => (!q.status || a.status === q.status) && (!s || a.displayName.toLowerCase().includes(s) || (a.email ?? '').includes(s)))
        .sort((a, b) => a.displayName.localeCompare(b.displayName))
        .map((a) => ({
          ...person(a),
          createdAt: a.createdAt,
          lastSignInAt: logins.find((l) => l.outcome === 'SUCCESS' && l.account?.id === a.id)?.at ?? null,
          activeSessions: live(a.id).length,
          you: a.id === me.id,
        }));
      return page(rows, q);
    },

    async securityAdmin(token, id) {
      const { me, can } = await actor(token, 'security:view');
      const a = admins.find((x) => x.id === id);
      if (!a) throw new ApiError(404, 'Admin not found');
      return {
        ...person(a),
        createdAt: a.createdAt,
        you: a.id === me.id,
        canManage: can('security:manage') && a.id !== me.id,
        canChangeRoles: can('admins:manage') && a.id !== me.id,
        sessions: live(a.id).map(({ admin: _a, current: _c, ...s }) => s),
        signIns: logins.filter((l) => l.account?.id === a.id).slice(0, 10).map((l) => ({ outcome: l.outcome, at: l.at, reason: l.reason })),
        statusHistory: [...a.history].reverse().slice(0, 10),
      };
    },

    async setAdminStatus(token, id, status, reason) {
      const { me } = await actor(token, 'security:manage');
      if (reason.trim().length < 3 || reason.length > 300) throw new ApiError(422, 'Give a reason of 3 to 300 characters');
      const t = target(me.id, me.roles, id);
      if (t.status === status) throw new ApiError(409, `The account is already ${status.toLowerCase()}`);
      if (status === 'SUSPENDED' && lastSuper(id)) throw new ApiError(409, 'This is the last active super admin');
      const revoked = status === 'SUSPENDED' ? live(id).length : 0;
      if (status === 'SUSPENDED') for (let i = sessions.length - 1; i >= 0; i--) if (sessions[i]!.admin.id === id) sessions.splice(i, 1);
      t.history.push({ from: t.status, to: status, at: iso(now()) });
      log(me, status === 'SUSPENDED' ? 'admin.admin_suspended' : 'admin.admin_reactivated', 'iam.user', id, { from: t.status, to: status, reason, sessionsRevoked: revoked });
      t.status = status;
      return { ...person(t), sessionsRevoked: revoked };
    },

    async setAdminRoles(token, id, roles) {
      const { me } = await actor(token, 'admins:manage');
      const after = [...new Set(roles)].sort() as AdminRole[];
      if (!after.length || !after.every((r) => (ROLES as readonly string[]).includes(r))) throw new ApiError(422, 'Choose one or more admin roles');
      const t = target(me.id, me.roles, id);
      if (after.join() === t.roles.join()) throw new ApiError(409, 'Nothing changed');
      if (t.roles.includes('SUPER_ADMIN') && !after.includes('SUPER_ADMIN') && lastSuper(id)) throw new ApiError(409, 'This is the last active super admin');
      log(me, 'admin.admin_roles_changed', 'iam.user', id, { from: t.roles, to: after });
      t.roles = after;
      return person(t);
    },

    async securityRoles(token) {
      await actor(token, 'security:view');
      const perms = [...new Set(Object.values(ROLE_PERMISSIONS).flat())].sort();
      return {
        roles: ROLES.map((code) => ({
          code,
          name: ROLE_LABELS[code],
          permissions: [...ROLE_PERMISSIONS[code]].sort(),
          members: admins.filter((a) => a.status === 'ACTIVE' && a.roles.includes(code)).length,
          suspendedMembers: admins.filter((a) => a.status !== 'ACTIVE' && a.roles.includes(code)).length,
        })),
        permissions: perms.map((code) => ({ code, description: `Sample description of ${code}`, roles: ROLES.filter((r) => ROLE_PERMISSIONS[r].includes(code)) })),
        editable: false,
      };
    },

    async adminInvitations(token, q) {
      await actor(token, 'admins:manage');
      return page(invitations.map(withStatus).filter((i) => !q.status || i.status === q.status), q);
    },

    async inviteAdmin(token, body) {
      const { me } = await actor(token, 'admins:manage');
      const email = body.email.trim().toLowerCase();
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) throw new ApiError(422, 'Enter a valid email');
      if (body.displayName.trim().length < 2) throw new ApiError(422, 'Name must be 2 to 80 characters');
      if (!body.roles.length) throw new ApiError(422, 'Choose one or more admin roles');
      if (body.expiresInDays < 1 || body.expiresInDays > 14) throw new ApiError(422, 'Expiry must be 1 to 14 days');
      if (admins.some((a) => a.email === email)) throw new ApiError(409, 'This email already belongs to an admin');
      if (invitations.some((i) => i.email === email && inviteStatus(i) === 'PENDING')) throw new ApiError(409, 'A pending invitation for this email already exists');
      const inv: AdminInvitation = {
        id: uuid(9000 + ++seq),
        email,
        displayName: body.displayName.trim(),
        roles: [...new Set(body.roles)].sort() as AdminRole[],
        status: 'PENDING',
        invitedBy: { id: me.id, displayName: me.displayName },
        createdAt: iso(now()),
        expiresAt: iso(now() + body.expiresInDays * DAY),
        revokedAt: null,
        revokedBy: null,
      };
      invitations.unshift(inv);
      log(me, 'admin.admin_invited', 'iam.admin_invitation', inv.id, { email, roles: inv.roles, expiresInDays: body.expiresInDays });
      return withStatus(inv);
    },

    async revokeInvitation(token, id) {
      const { me } = await actor(token, 'admins:manage');
      const inv = invitations.find((i) => i.id === id);
      if (!inv) throw new ApiError(404, 'Invitation not found');
      if (inviteStatus(inv) !== 'PENDING') throw new ApiError(409, 'Only a pending invitation can be revoked');
      inv.revokedAt = iso(now());
      inv.revokedBy = { id: me.id, displayName: me.displayName };
      log(me, 'admin.admin_invitation_revoked', 'iam.admin_invitation', id, { email: inv.email });
      return withStatus(inv);
    },

    async auditLog(token, q) {
      await actor(token, 'audit:view');
      if ((q.q?.length ?? 0) > 100) throw new ApiError(422, 'Search is too long');
      const r = range(q.from, q.to, 30, 366);
      const s = q.q?.trim().toLowerCase() ?? '';
      const rows = audit.filter(
        (e) => r.has(e.at) && (!q.actor || e.actor?.id === q.actor) && (!s || e.action.toLowerCase().includes(s) || (e.targetType ?? '').toLowerCase().includes(s)),
      );
      return { ...page(rows, q), from: r.from, to: r.to };
    },

    async loginAttempts(token, q) {
      await actor(token, 'security:view');
      const r = range(q.from, q.to, 7, 92);
      const inRange = logins.filter((l) => r.has(l.at));
      const byOutcome: Partial<Record<LoginOutcome, number>> = {};
      for (const l of inRange) byOutcome[l.outcome] = (byOutcome[l.outcome] ?? 0) + 1;
      return { ...page(inRange.filter((l) => !q.outcome || l.outcome === q.outcome), q), from: r.from, to: r.to, byOutcome };
    },

    async securityIncidents(token) {
      await actor(token, 'security:view');
      return {
        incidents: [],
        events: audit
          .filter((e) => e.action === 'admin.admin_suspended' || e.action === 'admin.admin_reactivated' || e.action === 'admin.admin_roles_changed')
          .map((e) => ({
            id: e.id,
            type: e.action === 'admin.admin_suspended' ? 'ADMIN_SUSPENDED' : e.action === 'admin.admin_reactivated' ? 'ADMIN_REACTIVATED' : 'ADMIN_ROLES_CHANGED',
            severity: 'MEDIUM',
            at: e.at,
            account: admins.filter((a) => a.id === e.targetId).map((a) => ({ id: a.id, displayName: a.displayName }))[0] ?? null,
            details: { by: e.actor?.id },
          })),
        editable: false,
      };
    },

    async liveSessions(token, q) {
      const { me, can } = await actor(token, 'security:view');
      const mine: LiveSession = {
        id: uuid(499),
        admin: { id: me.id, displayName: me.displayName },
        createdAt: iso(now() - 600_000),
        lastActiveAt: iso(now()),
        expiresAt: iso(now() + 8 * 3_600_000),
        userAgent: 'This browser',
        ipAddress: '127.0.0.1',
        current: true,
      };
      return { ...page([mine, ...sessions.filter((s) => s.admin.id !== me.id)], q), canRevoke: can('security:manage') };
    },

    async revokeAdminSession(token, id) {
      const { me } = await actor(token, 'security:manage');
      if (id === uuid(499)) throw new ApiError(403, 'Manage your own sessions under Account, Sessions');
      const i = sessions.findIndex((s) => s.id === id);
      if (i < 0) throw new ApiError(404, 'Session not found');
      const s = sessions[i]!;
      if (s.admin.id === me.id) throw new ApiError(403, 'Manage your own sessions under Account, Sessions');
      target(me.id, me.roles, s.admin.id);
      sessions.splice(i, 1);
      log(me, 'admin.session_revoked_by_admin', 'iam.session', id, { admin: s.admin.id });
      return { id, revoked: true };
    },

    async approvalWorkflows(token) {
      await actor(token, 'security:view');
      const rule = 'The checker must be a different admin from the maker.';
      return {
        workflows: [
          { kind: 'REFUND', name: 'Refund approval', makerPermission: 'finance:initiate', checkerPermission: 'finance:approve', rule, decisions: 0, lastDecisionAt: null },
          { kind: 'SETTLEMENT', name: 'Owner settlement approval', makerPermission: 'finance:initiate', checkerPermission: 'finance:approve', rule, decisions: 0, lastDecisionAt: null },
          { kind: 'PAYOUT_CHANGE', name: 'Payout account change', makerPermission: 'finance:initiate', checkerPermission: 'finance:approve', rule, decisions: 0, lastDecisionAt: null },
        ],
        recent: [],
        decisionsEnabled: false,
      };
    },

    async privacyOverview(token) {
      await actor(token, 'security:view');
      return {
        retention: [],
        legalHolds: [],
        releasedHolds: 0,
        requests: [
          { kind: 'DELETION', status: 'PENDING', count: 2 },
          { kind: 'EXPORT', status: 'COMPLETED', count: 1 },
        ],
        editable: false,
      };
    },
  };
}
