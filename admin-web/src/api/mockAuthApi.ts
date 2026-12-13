/**
 * SIMULATED /api/v1/admin/auth — local development only.
 *
 * Behaves like the backend should: MFA is mandatory, failed logins lock the
 * account, responses never reveal whether an email exists, reset tokens are
 * single-use, and password changes revoke other sessions. State lives in
 * localStorage so a page reload keeps you signed in. All accounts are fictional.
 */
import type { AdminRole } from '../permissions/roles';
import { permissionsForRoles } from '../permissions/roles';
import type { AdminAuthApi, AdminProfile, AdminSession, AdminSessionGrant, MfaChallenge } from '../types/auth';
import { ApiError } from './errors';

export const MOCK_PASSWORD = 'Pitchgo@Dev2026';
export const MOCK_MFA_CODE = '123456';

export const MOCK_ACCOUNTS: { email: string; name: string; roles: AdminRole[] }[] = [
  { email: 'super.admin@pitchgo.test', name: 'Asha Super', roles: ['SUPER_ADMIN'] },
  { email: 'ops.admin@pitchgo.test', name: 'Ravi Operations', roles: ['OPERATIONS_ADMIN'] },
  { email: 'verify.admin@pitchgo.test', name: 'Meena Verification', roles: ['VERIFICATION_ADMIN'] },
  { email: 'finance.admin@pitchgo.test', name: 'Arjun Finance', roles: ['FINANCE_ADMIN'] },
  { email: 'support.admin@pitchgo.test', name: 'Divya Support', roles: ['SUPPORT_ADMIN'] },
  { email: 'marketing.admin@pitchgo.test', name: 'Kiran Marketing', roles: ['MARKETING_ADMIN'] },
  { email: 'security.admin@pitchgo.test', name: 'Vikram Security', roles: ['SECURITY_ADMIN'] },
  { email: 'auditor@pitchgo.test', name: 'Lakshmi Auditor', roles: ['AUDITOR'] },
];

const MAX_FAILED_LOGINS = 5;
const LOCKOUT_MS = 15 * 60_000;
const CHALLENGE_MS = 5 * 60_000;
const MAX_MFA_ATTEMPTS = 5;
const SESSION_MS = 8 * 60 * 60_000;
const RESET_MS = 30 * 60_000;
const STORAGE_KEY = 'pitchgo-admin-web:mock-db:v1';

interface UserRecord {
  id: string;
  email: string;
  displayName: string;
  phone: string | null;
  roles: AdminRole[];
  passwordHash: string;
  failedLogins: number;
  lockedUntil: number | null;
  lastLoginAt: string | null;
  passwordChangedAt: string | null;
}
interface SessionRecord {
  id: string;
  userId: string;
  tokenHash: string;
  browser: string;
  ipAddress: string;
  location: string | null;
  createdAt: number;
  lastActiveAt: number;
  expiresAt: number;
}
interface ChallengeRecord {
  id: string;
  userId: string;
  expiresAt: number;
  attempts: number;
}
interface ResetRecord {
  tokenHash: string;
  userId: string;
  expiresAt: number;
}
interface Db {
  users: UserRecord[];
  sessions: SessionRecord[];
  challenges: ChallengeRecord[];
  resets: ResetRecord[];
}

export interface MockOptions {
  storage?: Pick<Storage, 'getItem' | 'setItem'>;
  now?: () => number;
  /** Receives the reset link instead of an email being sent. */
  onResetEmail?: (email: string, link: string) => void;
  latencyMs?: number;
}

async function sha256(text: string): Promise<string> {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, '0')).join('');
}

function randomToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

function maskEmail(email: string): string {
  const [local = '', domain = ''] = email.split('@');
  return `${local.slice(0, 2)}${'•'.repeat(Math.max(local.length - 2, 3))}@${domain}`;
}

function describeBrowser(): string {
  const ua = typeof navigator === 'undefined' ? '' : navigator.userAgent;
  const browser = /Edg\//.test(ua) ? 'Edge' : /Firefox\//.test(ua) ? 'Firefox' : /Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'Browser';
  const os = /Windows/.test(ua) ? 'Windows' : /Android/.test(ua) ? 'Android' : /iPhone|iPad/.test(ua) ? 'iOS' : /Mac OS/.test(ua) ? 'macOS' : /Linux/.test(ua) ? 'Linux' : 'Unknown OS';
  return `${browser} on ${os}`;
}

export function createMockAuthApi(options: MockOptions = {}): AdminAuthApi {
  const storage = options.storage ?? globalThis.localStorage;
  const now = options.now ?? Date.now;
  const latency = options.latencyMs ?? 250;
  let cache: Db | null = null;

  async function seed(): Promise<Db> {
    const passwordHash = await sha256(MOCK_PASSWORD);
    const t = now();
    const users: UserRecord[] = MOCK_ACCOUNTS.map((a, i) => ({
      id: `adm_${String(i + 1).padStart(4, '0')}`,
      email: a.email,
      displayName: a.name,
      phone: null,
      roles: a.roles,
      passwordHash,
      failedLogins: 0,
      lockedUntil: null,
      lastLoginAt: null,
      passwordChangedAt: null,
    }));
    // One older session per account on another device, so session management has something to show.
    const sessions: SessionRecord[] = users.map((u, i) => ({
      id: `ses_seed_${i}`,
      userId: u.id,
      tokenHash: `seed-${i}`,
      browser: 'Chrome on Android',
      ipAddress: `10.0.0.${20 + i}`,
      location: 'Chennai, IN',
      createdAt: t - 3 * 60 * 60_000,
      lastActiveAt: t - 40 * 60_000,
      expiresAt: t + 5 * 60 * 60_000,
    }));
    return { users, sessions, challenges: [], resets: [] };
  }

  async function load(): Promise<Db> {
    if (cache) return cache;
    const raw = storage?.getItem(STORAGE_KEY);
    cache = raw ? (JSON.parse(raw) as Db) : await seed();
    return cache;
  }

  function save(db: Db) {
    const t = now();
    db.sessions = db.sessions.filter((s) => s.expiresAt > t);
    db.challenges = db.challenges.filter((c) => c.expiresAt > t);
    db.resets = db.resets.filter((r) => r.expiresAt > t);
    storage?.setItem(STORAGE_KEY, JSON.stringify(db));
  }

  async function run<T>(fn: (db: Db) => Promise<T> | T): Promise<T> {
    if (latency) await new Promise((r) => setTimeout(r, latency));
    const db = await load();
    try {
      return await fn(db);
    } finally {
      save(db);
    }
  }

  function profile(u: UserRecord): AdminProfile {
    return {
      id: u.id,
      email: u.email,
      displayName: u.displayName,
      phone: u.phone,
      roles: [...u.roles],
      permissions: permissionsForRoles(u.roles),
      mfaEnabled: true,
      lastLoginAt: u.lastLoginAt,
      passwordChangedAt: u.passwordChangedAt,
    };
  }

  async function authenticate(db: Db, token: string): Promise<{ user: UserRecord; session: SessionRecord }> {
    const hash = await sha256(token);
    const session = db.sessions.find((s) => s.tokenHash === hash && s.expiresAt > now());
    const user = session && db.users.find((u) => u.id === session.userId);
    if (!session || !user) throw new ApiError(401, 'Your session has ended. Sign in again.');
    session.lastActiveAt = now();
    return { user, session };
  }

  const PASSWORD_REUSE = 'Choose a password you have not used for this account.';

  return {
    login: (email, password) =>
      run(async (db): Promise<MfaChallenge> => {
        const user = db.users.find((u) => u.email.toLowerCase() === email.trim().toLowerCase());
        const generic = new ApiError(401, 'Incorrect email or password.', 'INVALID_CREDENTIALS');
        if (!user) throw generic;
        if (user.lockedUntil && user.lockedUntil > now()) {
          const minutes = Math.ceil((user.lockedUntil - now()) / 60_000);
          throw new ApiError(429, `Too many failed attempts. Try again in ${minutes} minute${minutes === 1 ? '' : 's'}.`, 'LOCKED');
        }
        if ((await sha256(password)) !== user.passwordHash) {
          user.failedLogins += 1;
          if (user.failedLogins >= MAX_FAILED_LOGINS) {
            user.lockedUntil = now() + LOCKOUT_MS;
            user.failedLogins = 0;
          }
          throw generic;
        }
        user.failedLogins = 0;
        user.lockedUntil = null;
        const challenge = { id: randomToken(), userId: user.id, expiresAt: now() + CHALLENGE_MS, attempts: 0 };
        db.challenges = db.challenges.filter((c) => c.userId !== user.id).concat(challenge);
        return { challengeId: challenge.id, method: 'TOTP', maskedEmail: maskEmail(user.email), expiresAt: new Date(challenge.expiresAt).toISOString() };
      }),

    verifyMfa: (challengeId, code) =>
      run(async (db): Promise<AdminSessionGrant> => {
        const challenge = db.challenges.find((c) => c.id === challengeId && c.expiresAt > now());
        if (!challenge) throw new ApiError(401, 'This verification has expired. Sign in again.', 'CHALLENGE_EXPIRED');
        if (code !== MOCK_MFA_CODE) {
          challenge.attempts += 1;
          if (challenge.attempts >= MAX_MFA_ATTEMPTS) {
            db.challenges = db.challenges.filter((c) => c !== challenge);
            throw new ApiError(401, 'Too many incorrect codes. Sign in again.', 'CHALLENGE_EXPIRED');
          }
          throw new ApiError(400, 'That code is not correct. Check your authenticator app and try again.', 'INVALID_CODE');
        }
        db.challenges = db.challenges.filter((c) => c !== challenge);
        const user = db.users.find((u) => u.id === challenge.userId)!;
        const token = randomToken();
        const t = now();
        const session: SessionRecord = {
          id: `ses_${randomToken().slice(0, 12)}`,
          userId: user.id,
          tokenHash: await sha256(token),
          browser: describeBrowser(),
          ipAddress: '127.0.0.1',
          location: 'Local development',
          createdAt: t,
          lastActiveAt: t,
          expiresAt: t + SESSION_MS,
        };
        db.sessions.push(session);
        user.lastLoginAt = new Date(t).toISOString();
        return { accessToken: token, sessionId: session.id, expiresAt: new Date(session.expiresAt).toISOString(), admin: profile(user) };
      }),

    forgotPassword: (email) =>
      run(async (db) => {
        const user = db.users.find((u) => u.email.toLowerCase() === email.trim().toLowerCase());
        // Same response whether or not the account exists.
        if (!user) return;
        const token = randomToken();
        db.resets = db.resets.filter((r) => r.userId !== user.id).concat({ tokenHash: await sha256(token), userId: user.id, expiresAt: now() + RESET_MS });
        options.onResetEmail?.(user.email, `/reset-password?token=${token}`);
      }),

    resetPassword: (token, newPassword) =>
      run(async (db) => {
        const hash = await sha256(token);
        const reset = db.resets.find((r) => r.tokenHash === hash && r.expiresAt > now());
        if (!reset) throw new ApiError(400, 'This reset link is invalid or has expired. Request a new one.', 'RESET_INVALID');
        const user = db.users.find((u) => u.id === reset.userId)!;
        const newHash = await sha256(newPassword);
        if (newHash === user.passwordHash) throw new ApiError(400, PASSWORD_REUSE, 'PASSWORD_REUSE');
        user.passwordHash = newHash;
        user.passwordChangedAt = new Date(now()).toISOString();
        user.failedLogins = 0;
        user.lockedUntil = null;
        db.resets = db.resets.filter((r) => r.userId !== user.id);
        db.sessions = db.sessions.filter((s) => s.userId !== user.id);
      }),

    me: (token) => run(async (db) => profile((await authenticate(db, token)).user)),

    updateProfile: (token, update) =>
      run(async (db) => {
        const { user } = await authenticate(db, token);
        user.displayName = update.displayName.trim();
        user.phone = update.phone?.trim() || null;
        return profile(user);
      }),

    changePassword: (token, currentPassword, newPassword) =>
      run(async (db) => {
        const { user, session } = await authenticate(db, token);
        if ((await sha256(currentPassword)) !== user.passwordHash) throw new ApiError(400, 'Your current password is not correct.', 'INVALID_CURRENT');
        const newHash = await sha256(newPassword);
        if (newHash === user.passwordHash) throw new ApiError(400, PASSWORD_REUSE, 'PASSWORD_REUSE');
        user.passwordHash = newHash;
        user.passwordChangedAt = new Date(now()).toISOString();
        db.sessions = db.sessions.filter((s) => s.userId !== user.id || s.id === session.id);
      }),

    listSessions: (token) =>
      run(async (db): Promise<AdminSession[]> => {
        const { user, session: current } = await authenticate(db, token);
        return db.sessions
          .filter((s) => s.userId === user.id && s.expiresAt > now())
          .sort((a, b) => b.lastActiveAt - a.lastActiveAt)
          .map((s) => ({
            id: s.id,
            current: s.id === current.id,
            browser: s.browser,
            ipAddress: s.ipAddress,
            location: s.location,
            createdAt: new Date(s.createdAt).toISOString(),
            lastActiveAt: new Date(s.lastActiveAt).toISOString(),
            expiresAt: new Date(s.expiresAt).toISOString(),
          }));
      }),

    revokeSession: (token, sessionId) =>
      run(async (db) => {
        const { user } = await authenticate(db, token);
        const target = db.sessions.find((s) => s.id === sessionId && s.userId === user.id);
        // Another admin's session is reported as not found, never as forbidden.
        if (!target) throw new ApiError(404, 'Session not found.');
        db.sessions = db.sessions.filter((s) => s !== target);
      }),

    revokeOtherSessions: (token) =>
      run(async (db) => {
        const { user, session } = await authenticate(db, token);
        const before = db.sessions.length;
        db.sessions = db.sessions.filter((s) => s.userId !== user.id || s.id === session.id);
        return before - db.sessions.length;
      }),

    logout: (token) =>
      run(async (db) => {
        const hash = await sha256(token);
        db.sessions = db.sessions.filter((s) => s.tokenHash !== hash);
      }),
  };
}
