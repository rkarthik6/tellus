/** Phase 12 security and administration, ADM-099–108 (backend/database/admin_security.sql). */
import type { AdminRole } from '../permissions/roles';
import type { Page } from './admin';

export type AccountStatus = 'ACTIVE' | 'INACTIVE' | 'SUSPENDED' | 'DELETED';
export type InvitationStatus = 'PENDING' | 'ACCEPTED' | 'EXPIRED' | 'REVOKED';
export type LoginOutcome = 'PASSWORD_OK' | 'PASSWORD_FAILED' | 'LOCKED' | 'MFA_FAILED' | 'SUCCESS' | 'NOT_ADMIN';
export const LOGIN_OUTCOMES: LoginOutcome[] = ['SUCCESS', 'PASSWORD_OK', 'PASSWORD_FAILED', 'MFA_FAILED', 'LOCKED', 'NOT_ADMIN'];
export const INVITATION_STATUSES: InvitationStatus[] = ['PENDING', 'ACCEPTED', 'EXPIRED', 'REVOKED'];

export interface NameRef {
  id: string;
  displayName: string;
}

export interface AdminPerson {
  id: string;
  displayName: string;
  email: string | null;
  status: AccountStatus;
  roles: AdminRole[];
  mfaEnrolled: boolean;
}

export interface AdminAccount extends AdminPerson {
  createdAt: string;
  lastSignInAt: string | null;
  activeSessions: number;
  you: boolean;
}

export interface AdminSessionRow {
  id: string;
  createdAt: string;
  lastActiveAt: string;
  expiresAt: string;
  userAgent: string | null;
  ipAddress: string | null;
}

export interface AdminAccountDetail extends AdminPerson {
  createdAt: string;
  you: boolean;
  /** security:manage and not yourself. */
  canManage: boolean;
  /** admins:manage and not yourself. */
  canChangeRoles: boolean;
  sessions: AdminSessionRow[];
  signIns: { outcome: LoginOutcome; at: string; reason: string | null }[];
  statusHistory: { from: string; to: string; at: string }[];
}

export interface RolesOverview {
  roles: { code: AdminRole; name: string; permissions: string[]; members: number; suspendedMembers: number }[];
  permissions: { code: string; description: string; roles: AdminRole[] }[];
  editable: false;
}

export interface AdminInvitation {
  id: string;
  email: string;
  displayName: string;
  roles: AdminRole[];
  status: InvitationStatus;
  invitedBy: NameRef | null;
  createdAt: string;
  expiresAt: string;
  revokedAt: string | null;
  revokedBy: NameRef | null;
}

export interface AuditEntry {
  id: string;
  at: string;
  action: string;
  actor: NameRef | null;
  targetType: string | null;
  targetId: string | null;
  details: Record<string, unknown>;
  ipAddress: string | null;
}

export interface LoginAttempt {
  id: string;
  at: string;
  outcome: LoginOutcome;
  reason: string | null;
  /** Null when the email matched no account. */
  account: NameRef | null;
  /** Prefix of the keyed IP digest; the address itself is not stored. */
  source: string | null;
}

export interface SecurityIncidents {
  incidents: { id: string; severity: string; summary: string; status: string; openedAt: string }[];
  events: { id: string; type: string; severity: string; at: string; account: NameRef | null; details: Record<string, unknown> }[];
  editable: false;
}

export interface LiveSession extends AdminSessionRow {
  admin: NameRef;
  /** The session making this request. */
  current: boolean;
}

export interface ApprovalWorkflows {
  workflows: { kind: 'REFUND' | 'SETTLEMENT' | 'PAYOUT_CHANGE'; name: string; makerPermission: string; checkerPermission: string; rule: string; decisions: number; lastDecisionAt: string | null }[];
  recent: { id: string; kind: string; decision: string; decidedAt: string; maker: NameRef | null; checker: NameRef | null }[];
  decisionsEnabled: false;
}

export interface PrivacyOverview {
  retention: { category: string; version: number; retentionDays: number; effectiveAt: string; versions: number }[];
  legalHolds: { id: string; user: NameRef | null; reason: string; placedAt: string }[];
  releasedHolds: number;
  requests: { kind: string; status: string; count: number }[];
  editable: false;
}

export interface Range {
  from?: string | null;
  to?: string | null;
}

export interface AdminSecurityApi {
  securityAdmins(token: string, q: { q?: string; status?: AccountStatus | null; limit?: number; offset?: number }): Promise<Page<AdminAccount>>;
  securityAdmin(token: string, id: string): Promise<AdminAccountDetail>;
  setAdminStatus(token: string, id: string, status: 'ACTIVE' | 'SUSPENDED', reason: string): Promise<AdminPerson & { sessionsRevoked: number }>;
  setAdminRoles(token: string, id: string, roles: AdminRole[]): Promise<AdminPerson>;
  securityRoles(token: string): Promise<RolesOverview>;
  adminInvitations(token: string, q: { status?: InvitationStatus | null; limit?: number; offset?: number }): Promise<Page<AdminInvitation>>;
  inviteAdmin(token: string, body: { email: string; displayName: string; roles: AdminRole[]; expiresInDays: number }): Promise<AdminInvitation>;
  revokeInvitation(token: string, id: string): Promise<AdminInvitation>;
  auditLog(token: string, q: Range & { q?: string; actor?: string | null; limit?: number; offset?: number }): Promise<Page<AuditEntry> & { from: string; to: string }>;
  loginAttempts(token: string, q: Range & { outcome?: LoginOutcome | null; limit?: number; offset?: number }): Promise<Page<LoginAttempt> & { from: string; to: string; byOutcome: Partial<Record<LoginOutcome, number>> }>;
  securityIncidents(token: string): Promise<SecurityIncidents>;
  liveSessions(token: string, q: { limit?: number; offset?: number }): Promise<Page<LiveSession> & { canRevoke: boolean }>;
  revokeAdminSession(token: string, id: string): Promise<{ id: string; revoked: true }>;
  approvalWorkflows(token: string): Promise<ApprovalWorkflows>;
  privacyOverview(token: string): Promise<PrivacyOverview>;
}
