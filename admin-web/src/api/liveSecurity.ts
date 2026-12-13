import type { Page } from '../types/admin';
import type {
  AdminAccount,
  AdminAccountDetail,
  AdminInvitation,
  AdminSecurityApi,
  ApprovalWorkflows,
  AuditEntry,
  LiveSession,
  PrivacyOverview,
  RolesOverview,
  SecurityIncidents,
} from '../types/security';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

const enc = encodeURIComponent;

/** HTTP adapter for security and administration (backend/app/admin_security_api.py). */
export function createLiveSecurity(call: Call): AdminSecurityApi {
  return {
    securityAdmins: (token, q) =>
      call<Page<AdminAccount>>('GET', '/security/admins', { token, query: { q: q.q?.trim() || undefined, status: q.status, limit: q.limit, offset: q.offset } }),
    securityAdmin: (token, id) => call<AdminAccountDetail>('GET', `/security/admins/${enc(id)}`, { token }),
    setAdminStatus: (token, id, status, reason) => call('PUT', `/security/admins/${enc(id)}/status`, { token, body: { status, reason } }),
    setAdminRoles: (token, id, roles) => call('PUT', `/security/admins/${enc(id)}/roles`, { token, body: { roles } }),
    securityRoles: (token) => call<RolesOverview>('GET', '/security/roles', { token }),
    adminInvitations: (token, q) =>
      call<Page<AdminInvitation>>('GET', '/security/invitations', { token, query: { status: q.status, limit: q.limit, offset: q.offset } }),
    inviteAdmin: (token, body) => call<AdminInvitation>('POST', '/security/invitations', { token, body }),
    revokeInvitation: (token, id) => call<AdminInvitation>('POST', `/security/invitations/${enc(id)}/revoke`, { token }),
    auditLog: (token, q) =>
      call<Page<AuditEntry> & { from: string; to: string }>('GET', '/security/audit', {
        token,
        query: { q: q.q?.trim() || undefined, actor: q.actor, from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
    loginAttempts: (token, q) =>
      call('GET', '/security/login-attempts', { token, query: { outcome: q.outcome, from: q.from, to: q.to, limit: q.limit, offset: q.offset } }),
    securityIncidents: (token) => call<SecurityIncidents>('GET', '/security/incidents', { token }),
    liveSessions: (token, q) => call<Page<LiveSession> & { canRevoke: boolean }>('GET', '/security/sessions', { token, query: { limit: q.limit, offset: q.offset } }),
    revokeAdminSession: (token, id) => call('DELETE', `/security/sessions/${enc(id)}`, { token }),
    approvalWorkflows: (token) => call<ApprovalWorkflows>('GET', '/security/approval-workflows', { token }),
    privacyOverview: (token) => call<PrivacyOverview>('GET', '/security/privacy', { token }),
  };
}

