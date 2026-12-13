import type { AdminAuthApi } from '../types/auth';
import type { AdminDataApi } from '../types/admin';
import { createLiveAdminData } from './liveAdminData';
import { createMockAdminData } from './mockAdminData';
import { createLiveAuthApi } from './liveAuthApi';
import { createMockAuthApi } from './mockAuthApi';
import { mockAppName } from './mockPlatform';

export type ApiMode = 'mock' | 'live';

export const API_MODE: ApiMode = import.meta.env.PROD || import.meta.env.VITE_API_MODE === 'live' ? 'live' : 'mock';
export const IS_SIMULATED = API_MODE === 'mock';
const baseUrl = import.meta.env.VITE_API_BASE_URL ?? (import.meta.env.PROD ? '' : 'http://localhost:8000');

type ResetEmailListener = (email: string, link: string) => void;
const resetListeners = new Set<ResetEmailListener>();

/** Simulated mode only: lets the forgot-password screen show the link an email would carry. */
export function onSimulatedResetEmail(listener: ResetEmailListener): () => void {
  resetListeners.add(listener);
  return () => resetListeners.delete(listener);
}

export const authApi: AdminAuthApi =
  API_MODE === 'live'
    ? createLiveAuthApi(baseUrl)
    : createMockAuthApi({ onResetEmail: (email, link) => resetListeners.forEach((l) => l(email, link)) });

/** The app name to show (0048): public, no sign-in needed. Falls back to "pitchGo". */
export async function fetchAppName(): Promise<string> {
  if (API_MODE === 'mock') return mockAppName();
  try {
    const r = await fetch(`${baseUrl}/api/v1/branding`);
    const body = r.ok ? ((await r.json()) as { appName?: unknown }) : {};
    return typeof body.appName === 'string' && body.appName ? body.appName : 'pitchGo';
  } catch {
    return 'pitchGo';
  }
}

export const adminData: AdminDataApi =
  API_MODE === 'live'
    ? createLiveAdminData(baseUrl)
    : createMockAdminData(authApi);
