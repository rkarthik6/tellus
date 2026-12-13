const dateTime = new Intl.DateTimeFormat('en-IN', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'Asia/Kolkata' });

export function formatDateTime(iso: string | null | undefined): string {
  return iso ? dateTime.format(new Date(iso)) : '—';
}

export function formatRelative(iso: string, now = Date.now()): string {
  const minutes = Math.round((now - new Date(iso).getTime()) / 60_000);
  if (minutes < 1) return 'Just now';
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return formatDateTime(iso);
}

export function initials(name: string): string {
  return name.split(/\s+/).filter(Boolean).slice(0, 2).map((p) => p[0]!.toUpperCase()).join('');
}

const rupees = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2, minimumFractionDigits: 0 });
const count = new Intl.NumberFormat('en-IN');

/** Amounts travel as integer paise (minor units). */
export function formatMoney(minor: number | null | undefined): string {
  return minor === null || minor === undefined ? '—' : rupees.format(minor / 100);
}

export function formatCount(n: number): string {
  return count.format(n);
}

/** "PENDING_PAYMENT" -> "Pending payment" */
export function humanize(code: string): string {
  const s = code.toLowerCase().replace(/_/g, ' ');
  return s.charAt(0).toUpperCase() + s.slice(1);
}

const timeOnly = new Intl.DateTimeFormat('en-IN', { timeStyle: 'short', timeZone: 'Asia/Kolkata' });

/** "12 Dec 2026, 6:00 pm – 9:00 pm" (India time). */
export function formatMatchTime(start: string | null | undefined, end: string | null | undefined): string {
  if (!start) return '—';
  return end ? `${formatDateTime(start)} – ${timeOnly.format(new Date(end))}` : formatDateTime(start);
}

export function sideLabel(side: string | null | undefined): string {
  return side === 'TEAM_A' ? 'Team A' : side === 'TEAM_B' ? 'Team B' : side === 'FULL' ? 'Full ground' : '—';
}
