import {useEffect, useState} from 'react';
import {apiBase} from './config';
import {cleanAppName, DEFAULT_APP_NAME} from './brandingUi';

// Fetched once per app start from the public GET /api/v1/branding; every screen shares the result.
let current = DEFAULT_APP_NAME;
let loading: Promise<string> | null = null;

function load(): Promise<string> {
  loading ??= fetch(`${apiBase}/api/v1/branding`)
    .then(r => (r.ok ? r.json() : {}))
    .then((body: {appName?: unknown}) => (current = cleanAppName(body.appName)))
    .catch(() => current);
  return loading;
}

/** The editable app name ("pitchGo" until the server answers or if it cannot be reached). */
export function useAppName(): string {
  const [name, setName] = useState(current);
  useEffect(() => {
    let live = true;
    void load().then(value => { if (live) setName(value); });
    return () => { live = false; };
  }, []);
  return name;
}
