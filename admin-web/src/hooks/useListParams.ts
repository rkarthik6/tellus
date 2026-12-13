import { useCallback } from 'react';
import { useSearchParams } from 'react-router';

export const PAGE_SIZES = [25, 50, 100];

/** List state (filters, page, page size) kept in the URL so a link reproduces the view. */
export function useListParams() {
  const [params, setParams] = useSearchParams();
  const limit = PAGE_SIZES.includes(Number(params.get('limit'))) ? Number(params.get('limit')) : 25;
  const page = Math.max(0, Number.parseInt(params.get('page') ?? '0', 10) || 0);

  const update = useCallback(
    (changes: Record<string, string | null>) => {
      setParams(
        (current) => {
          const next = new URLSearchParams(current);
          for (const [k, v] of Object.entries(changes)) (v === null || v === '' ? next.delete(k) : next.set(k, v));
          return next;
        },
        { replace: true },
      );
    },
    [setParams],
  );

  /** A filter value, or null if absent or not one of `allowed`. */
  function pick<T extends string>(key: string, allowed?: readonly T[]): T | null {
    const v = params.get(key);
    if (!v) return null;
    return !allowed || (allowed as readonly string[]).includes(v) ? (v as T) : null;
  }

  return { params, limit, page, offset: page * limit, update, pick };
}

/** YYYY-MM-DD or null. */
export function isoDateOrNull(v: string | null): string | null {
  return v && /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : null;
}
