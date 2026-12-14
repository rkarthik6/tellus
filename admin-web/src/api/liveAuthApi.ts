import type { AdminAuthApi, AdminProfile, AdminSession, AdminSessionGrant, LoginResult } from '../types/auth';
import { createHttp } from './http';

/** HTTP adapter for /api/v1/admin/auth (backend/app/admin_auth_api.py). */
export function createLiveAuthApi(baseUrl: string): AdminAuthApi {
  const call = createHttp(baseUrl, '/api/v1/admin/auth');

  return {
    login: (email, password) => call<LoginResult>('POST', '/login', { body: { email, password } })
      .then(r => (r.method === 'NONE' ? { ...r, accessToken: 'cookie-session' } : r)),
    verifyMfa: (challengeId, code) => call<Omit<AdminSessionGrant, 'accessToken'>>('POST', '/mfa/verify', { body: { challengeId, code } })
      .then(grant => ({ ...grant, accessToken: 'cookie-session' })),
    forgotPassword: (email) => call<void>('POST', '/password/forgot', { body: { email } }),
    resetPassword: (token, newPassword) => call<void>('POST', '/password/reset', { body: { token, newPassword } }),
    me: (token) => call<AdminProfile>('GET', '/me', { token }),
    updateProfile: (token, update) => call<AdminProfile>('PATCH', '/me', { token, body: update }),
    changePassword: (token, currentPassword, newPassword) =>
      call<void>('POST', '/password/change', { token, body: { currentPassword, newPassword } }),
    listSessions: (token) => call<AdminSession[]>('GET', '/sessions', { token }),
    revokeSession: (token, sessionId) => call<void>('DELETE', `/sessions/${encodeURIComponent(sessionId)}`, { token }),
    revokeOtherSessions: (token) =>
      call<{ revoked: number }>('POST', '/sessions/revoke-others', { token }).then((r) => r.revoked),
    logout: (token) => call<void>('POST', '/logout', { token }),
  };
}
