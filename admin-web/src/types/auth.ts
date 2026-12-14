import type { AdminRole, Permission } from '../permissions/roles';

export interface AdminProfile {
  id: string;
  email: string;
  displayName: string;
  phone: string | null;
  roles: AdminRole[];
  permissions: Permission[];
  mfaEnabled: boolean;
  lastLoginAt: string | null;
  passwordChangedAt: string | null;
}

/** Password is correct; a second factor is always required before a session exists. */
export interface MfaChallenge {
  challengeId: string;
  method: 'TOTP';
  maskedEmail: string;
  expiresAt: string;
}

export interface AdminSessionGrant {
  accessToken: string;
  sessionId: string;
  expiresAt: string;
  admin: AdminProfile;
}

/** Demo profile with TELLUS_DEMO_ADMIN_NO_MFA=1: the password alone signs the admin in. */
export interface DirectSignIn extends AdminSessionGrant {
  method: 'NONE';
}

export type LoginResult = MfaChallenge | DirectSignIn;

export interface AdminSession {
  id: string;
  current: boolean;
  browser: string;
  ipAddress: string;
  location: string | null;
  createdAt: string;
  lastActiveAt: string;
  expiresAt: string;
}

export interface ProfileUpdate {
  displayName: string;
  phone: string | null;
}

/** Contract for /api/v1/admin/auth. Implemented by the live and simulated adapters. */
export interface AdminAuthApi {
  login(email: string, password: string): Promise<LoginResult>;
  verifyMfa(challengeId: string, code: string): Promise<AdminSessionGrant>;
  forgotPassword(email: string): Promise<void>;
  resetPassword(token: string, newPassword: string): Promise<void>;
  me(token: string): Promise<AdminProfile>;
  updateProfile(token: string, update: ProfileUpdate): Promise<AdminProfile>;
  changePassword(token: string, currentPassword: string, newPassword: string): Promise<void>;
  listSessions(token: string): Promise<AdminSession[]>;
  revokeSession(token: string, sessionId: string): Promise<void>;
  revokeOtherSessions(token: string): Promise<number>;
  logout(token: string): Promise<void>;
}
