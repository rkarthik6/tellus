import type { ReactNode } from 'react';
import { Navigate, useLocation } from 'react-router';
import { useAuth } from '../auth/AuthContext';
import { FullPageSpinner } from '../components/FullPageSpinner';
import type { Access } from './screens';

/** Requires a signed-in admin. Remembers where they were going. */
export function RequireAuth({ children }: { children: ReactNode }) {
  const { status } = useAuth();
  const location = useLocation();
  if (status === 'loading') return <FullPageSpinner />;
  if (status === 'signed-out') return <Navigate to="/login" replace state={{ from: location.pathname + location.search }} />;
  return children;
}

/** Requires the screen's permission. The backend enforces this again on every API call. */
export function RequireAccess({ access, children }: { access: Access; children: ReactNode }) {
  const { can } = useAuth();
  const location = useLocation();
  if (access.kind === 'permission' && !can(access.permission)) {
    return <Navigate to="/unauthorized" replace state={{ from: location.pathname, permission: access.permission }} />;
  }
  return children;
}

/** Only follow in-app paths, never another origin ("//evil.example") or an absolute URL. */
export function safeReturnPath(from: unknown): string {
  return typeof from === 'string' && from.startsWith('/') && !from.startsWith('//') && !from.startsWith('/\\') ? from : '/';
}

/** Sign-in pages send a signed-in admin on to where they were going. */
export function RedirectIfSignedIn({ children }: { children: ReactNode }) {
  const { status } = useAuth();
  const from = (useLocation().state as { from?: unknown } | null)?.from;
  if (status === 'loading') return <FullPageSpinner />;
  if (status === 'signed-in') return <Navigate to={safeReturnPath(from)} replace />;
  return children;
}
