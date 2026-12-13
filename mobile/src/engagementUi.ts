export function validateReview(rating: number, text: string): string | null {
  if (!Number.isInteger(rating) || rating < 1 || rating > 5) return 'Choose a rating from 1 to 5.';
  if (text.trim().length < 5 || text.trim().length > 500) return 'Enter 5–500 characters.';
  return null;
}
export function toggleFavorite(ids: string[], id: string): string[] {
  return ids.includes(id) ? ids.filter(x => x !== id) : [...ids, id];
}
export function isCurrentToken(request: string | undefined, current: string | undefined): boolean {
  return !!request && request === current;
}

// Conservative estimate from request start, not a server authorization decision.
export function sessionDeadline(start: number, seconds: number): number {
  return Number.isFinite(seconds) && seconds > 0 ? start + seconds * 1000 : 0;
}
export function renewalDue(deadline: number, now: number): boolean {
  return deadline > 0 && deadline - now <= 120000;
}

// ---------- Reviews, favourites and support (CR-020, CR-022) ----------
export type Rating = {average: number | null; reviews: number} | null | undefined;
export function ratingLabel(rating: Rating): string {
  if (!rating || !rating.reviews || rating.average == null) return 'No reviews yet';
  return `★ ${rating.average.toFixed(1)} · ${rating.reviews} review${rating.reviews === 1 ? '' : 's'}`;
}
export type SupportTopic = 'BOOKING' | 'PAYMENT' | 'GROUND' | 'ACCOUNT' | 'OTHER';
export const supportTopics: {topic: SupportTopic; label: string; needsBooking: boolean}[] = [
  {topic: 'BOOKING', label: 'A booking', needsBooking: true},
  {topic: 'PAYMENT', label: 'A payment', needsBooking: true},
  {topic: 'GROUND', label: 'A ground', needsBooking: true},
  {topic: 'ACCOUNT', label: 'My account', needsBooking: false},
  {topic: 'OTHER', label: 'Something else', needsBooking: false},
];
export function validateRequest(topic: SupportTopic | undefined, subject: string, body: string, bookingId?: string): string | null {
  if (!topic) return 'Choose what this is about.';
  if (supportTopics.find(t => t.topic === topic)?.needsBooking && !bookingId) return 'Choose the booking this is about.';
  if (subject.trim().length < 3 || subject.trim().length > 120) return 'Enter a subject of 3–120 characters.';
  if (body.trim().length < 10 || body.trim().length > 4000) return 'Describe the issue in 10–4000 characters.';
  return null;
}
// The API client reports failures as "Request failed (status)"; turn the status into guidance for these screens.
export function friendlyError(error: unknown, action: 'review' | 'request' | 'reply' | 'favourite' | 'load'): string {
  const status = Number(/\((\d{3})\)/.exec(error instanceof Error ? error.message : String(error))?.[1]);
  if (status === 409) return {
    review: 'This booking cannot be reviewed now (the match has not finished, or the review was hidden by support).',
    request: 'You already have 5 open requests. Please wait for a reply.',
    reply: 'This request is closed. Please open a new one.',
    favourite: 'You have reached the favourites limit.',
    load: 'Please try again.',
  }[action];
  if (status === 422) return 'Please check the details and try again.';
  if (status === 404) return 'This item is no longer available.';
  if (status === 503) return 'This feature is not available on this server yet.';
  return error instanceof Error ? error.message : 'Something went wrong. Please try again.';
}
const requestStatus: Record<string, string> = {
  OPEN: 'Open', IN_PROGRESS: 'In progress', WAITING_ON_CUSTOMER: 'Waiting for your reply', RESOLVED: 'Resolved', CLOSED: 'Closed',
};
export function requestStatusLabel(status: string): string { return requestStatus[status] ?? status; }
