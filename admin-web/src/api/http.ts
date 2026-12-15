import { ApiError } from './errors';

export type Query = Record<string, string | number | null | undefined>;

/** JSON over fetch for /api/v1/admin/*. Uses the admin session cookie and disables caching. */
export function createHttp(baseUrl: string, prefix: string) {
  const root = `${baseUrl.replace(/\/$/, '')}${prefix}`;

  return async function call<T>(method: string, path: string, opts: { token?: string; body?: unknown; query?: Query } = {}): Promise<T> {
    // ngrok's free plan shows a browser warning page unless this header is sent (demo tunnel behind Render's /api rewrite).
    const headers: Record<string, string> = { Accept: 'application/json', 'ngrok-skip-browser-warning': '1' };
    if (opts.body !== undefined) headers['Content-Type'] = 'application/json';
    if (!['GET', 'HEAD', 'OPTIONS'].includes(method)) headers['X-Tellus-Admin-Request'] = '1';
    const params = new URLSearchParams();
    for (const [k, v] of Object.entries(opts.query ?? {})) if (v !== null && v !== undefined && v !== '') params.set(k, String(v));
    const qs = params.toString() ? `?${params.toString()}` : '';
    const res = await fetch(root + path + qs, {
      method,
      headers,
      body: opts.body === undefined ? undefined : JSON.stringify(opts.body),
      credentials: 'include',
      cache: 'no-store',
    });
    if (res.status === 204) return undefined as T;
    const data: unknown = await res.json().catch(() => null);
    if (!res.ok) {
      const detail = (data as { detail?: unknown } | null)?.detail;
      if (typeof detail === 'string') throw new ApiError(res.status, detail);
      if (res.status === 422) throw new ApiError(422, 'Some details are not valid. Check the form and try again.');
      if (res.status === 429) throw new ApiError(429, 'Too many requests. Wait a moment and try again.');
      throw new ApiError(res.status, `Request failed (${res.status})`);
    }
    return data as T;
  };
}
