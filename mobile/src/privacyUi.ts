// Pure helpers for the privacy screens (item 16, CR-023). No React Native imports: tested with node --test.

export type DeletionView = {
  request_id: string;
  status: 'PENDING' | 'IN_PROGRESS' | 'COMPLETED' | 'REJECTED' | 'CANCELLED';
  requested_at: string;
  scheduled_at: string | null;
  cancellable: boolean;
};

export type PrivacyRequest = {
  id: string;
  kind: 'DELETION' | 'EXPORT';
  status: string;
  requested_at: string;
  scheduled_at?: string | null;
  expires_at?: string | null;
  download_available?: boolean;
};

const DAY = 86_400_000;
const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

// Dates are shown in IST, the app's only time zone.
export function istDate(iso: string | null | undefined): string {
  const t = iso ? Date.parse(iso) : NaN;
  if (!Number.isFinite(t)) return 'an unknown date';
  const d = new Date(t + 5.5 * 3_600_000);
  return `${d.getUTCDate()} ${months[d.getUTCMonth()]} ${d.getUTCFullYear()}`;
}

export function daysLeft(iso: string | null | undefined, now: number): number {
  const t = iso ? Date.parse(iso) : NaN;
  return Number.isFinite(t) ? Math.max(0, Math.ceil((t - now) / DAY)) : 0;
}

export function deletionSummary(view: DeletionView | null, now: number): string {
  if (!view) return 'There is no deletion request for this account.';
  switch (view.status) {
    case 'PENDING': {
      const left = daysLeft(view.scheduled_at, now);
      if (view.cancellable && left > 0) {
        return `Your account is scheduled for deletion on ${istDate(view.scheduled_at)} (${left} day${left === 1 ? '' : 's'} left). You can cancel until then.`;
      }
      return 'Your account deletion is due and will be completed shortly.';
    }
    case 'IN_PROGRESS': return 'Your account is being deleted. This can no longer be cancelled.';
    case 'COMPLETED': return 'Your account has been deleted.';
    case 'CANCELLED': return 'Your deletion request was cancelled. Your account is active again.';
    default: return 'Your deletion request was not carried out. Contact support for details.';
  }
}

export function latestExport(requests: PrivacyRequest[] | null): PrivacyRequest | null {
  return requests?.find(r => r.kind === 'EXPORT') ?? null;
}

// One export per 24 hours (server rule); the button explains when the next one is possible.
export function nextExportAt(requests: PrivacyRequest[] | null): number {
  const last = latestExport(requests);
  const t = last ? Date.parse(last.requested_at) : NaN;
  return Number.isFinite(t) ? t + DAY : 0;
}

export function exportLinkValid(expiresAt: string | null | undefined, now: number): boolean {
  const t = expiresAt ? Date.parse(expiresAt) : NaN;
  return Number.isFinite(t) && t > now;
}

// A download path from the API must be our own export endpoint, never an arbitrary URL.
export function safeDownloadPath(path: unknown): string | null {
  return typeof path === 'string' && /^\/api\/v1\/privacy\/exports\/download\/[A-Za-z0-9_-]{20,128}$/.test(path) ? path : null;
}
