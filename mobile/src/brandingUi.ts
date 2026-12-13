// App name shown in the app (0048). Admins change it on the admin web settings screen (ADM-109).
export const DEFAULT_APP_NAME = 'pitchGo';

/** The server's app name if it is usable, otherwise the default. */
export function cleanAppName(value: unknown): string {
  if (typeof value !== 'string') return DEFAULT_APP_NAME;
  const name = value.replace(/\s+/g, ' ').trim();
  return name.length >= 2 && name.length <= 40 && !/[<>]/.test(name) ? name : DEFAULT_APP_NAME;
}
