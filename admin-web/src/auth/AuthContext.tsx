import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { API_MODE, authApi } from '../api';
import { isUnauthenticated } from '../api/errors';
import { hasPermission, type Permission } from '../permissions/roles';
import type { AdminProfile, MfaChallenge } from '../types/auth';

/**
 * Session state for the signed-in admin.
 *
 * The live adapter uses an HttpOnly cookie. The mock adapter keeps its fixture session in storage.
 */

const TOKEN_KEY = 'tellus-admin-web:token';
const CHALLENGE_KEY = 'tellus-admin-web:mfa';

export type SignOutReason = 'manual' | 'idle' | 'expired' | 'password-changed';

type Status = 'loading' | 'signed-out' | 'signed-in';

interface AuthState {
  status: Status;
  admin: AdminProfile | null;
  token: string | null;
  pendingChallenge: MfaChallenge | null;
  lastSignOutReason: SignOutReason | null;
  /** 'mfa' when the TOTP step follows; 'signed-in' when the demo profile skips it. */
  startLogin(email: string, password: string): Promise<'mfa' | 'signed-in'>;
  completeMfa(code: string): Promise<void>;
  cancelMfa(): void;
  signOut(reason?: SignOutReason): Promise<void>;
  setAdmin(admin: AdminProfile): void;
  can(permission: Permission | undefined): boolean;
  /** Call from any API failure: a 401 ends the session. */
  handleApiError(e: unknown): void;
}

const AuthContext = createContext<AuthState | null>(null);

function readChallenge(): MfaChallenge | null {
  const raw = sessionStorage.getItem(CHALLENGE_KEY);
  if (!raw) return null;
  const c = JSON.parse(raw) as MfaChallenge;
  return new Date(c.expiresAt).getTime() > Date.now() ? c : null;
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const queryClient = useQueryClient();
  const [status, setStatus] = useState<Status>('loading');
  const [token, setToken] = useState<string | null>(() => API_MODE === 'live' ? null : sessionStorage.getItem(TOKEN_KEY));
  const [admin, setAdmin] = useState<AdminProfile | null>(null);
  const [pendingChallenge, setPendingChallenge] = useState<MfaChallenge | null>(readChallenge);
  const [lastSignOutReason, setLastSignOutReason] = useState<SignOutReason | null>(null);

  const clearLocal = useCallback(
    (reason: SignOutReason | null) => {
      sessionStorage.removeItem(TOKEN_KEY);
      setToken(null);
      setAdmin(null);
      setStatus('signed-out');
      setLastSignOutReason(reason);
      queryClient.clear();
    },
    [queryClient],
  );

  // Restore a session after reload.
  useEffect(() => {
    if (API_MODE === 'live') sessionStorage.removeItem(TOKEN_KEY);
    if (!token && API_MODE !== 'live') {
      setStatus('signed-out');
      return;
    }
    let cancelled = false;
    authApi
      .me(token ?? 'cookie-session')
      .then((profile) => {
        if (cancelled) return;
        if (API_MODE === 'live') setToken('cookie-session');
        setAdmin(profile);
        setStatus('signed-in');
      })
      .catch(() => !cancelled && clearLocal('expired'));
    return () => {
      cancelled = true;
    };
    // Only on first mount; later sign-ins set admin directly.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const startLogin = useCallback(async (email: string, password: string) => {
    const result = await authApi.login(email, password);
    setLastSignOutReason(null);
    if (result.method === 'NONE') {
      if (API_MODE === 'mock') sessionStorage.setItem(TOKEN_KEY, result.accessToken);
      setToken(result.accessToken);
      setAdmin(result.admin);
      setStatus('signed-in');
      return 'signed-in' as const;
    }
    sessionStorage.setItem(CHALLENGE_KEY, JSON.stringify(result));
    setPendingChallenge(result);
    return 'mfa' as const;
  }, []);

  const cancelMfa = useCallback(() => {
    sessionStorage.removeItem(CHALLENGE_KEY);
    setPendingChallenge(null);
  }, []);

  const completeMfa = useCallback(
    async (code: string) => {
      if (!pendingChallenge) throw new Error('No sign-in in progress');
      try {
        const grant = await authApi.verifyMfa(pendingChallenge.challengeId, code);
        if (API_MODE === 'mock') sessionStorage.setItem(TOKEN_KEY, grant.accessToken);
        cancelMfa();
        setToken(grant.accessToken);
        setAdmin(grant.admin);
        setStatus('signed-in');
      } catch (e) {
        if (isUnauthenticated(e)) cancelMfa();
        throw e;
      }
    },
    [pendingChallenge, cancelMfa],
  );

  const signOut = useCallback(
    async (reason: SignOutReason = 'manual') => {
      const current = token;
      clearLocal(reason);
      if (current) await authApi.logout(current).catch(() => undefined);
    },
    [token, clearLocal],
  );

  const handleApiError = useCallback(
    (e: unknown) => {
      if (isUnauthenticated(e)) clearLocal('expired');
    },
    [clearLocal],
  );

  const value = useMemo<AuthState>(
    () => ({
      status,
      admin,
      token,
      pendingChallenge,
      lastSignOutReason,
      startLogin,
      completeMfa,
      cancelMfa,
      signOut,
      setAdmin,
      can: (permission) => !!admin && hasPermission(admin.permissions, permission),
      handleApiError,
    }),
    [status, admin, token, pendingChallenge, lastSignOutReason, startLogin, completeMfa, cancelMfa, signOut, handleApiError],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthState {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used inside <AuthProvider>');
  return ctx;
}

/** For pages that only render inside the protected layout. */
export function useSignedInAdmin(): { admin: AdminProfile; token: string } {
  const { admin, token } = useAuth();
  if (!admin || !token) throw new Error('useSignedInAdmin used outside a protected route');
  return { admin, token };
}
