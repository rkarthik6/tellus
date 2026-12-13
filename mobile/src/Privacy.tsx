// Privacy screens (item 16, CR-023): data export, and deletion status / cancel during the 30-day grace period.
import {useCallback, useEffect, useState} from 'react';
import {ActivityIndicator, Linking, Pressable, StyleSheet, View} from 'react-native';
import {palette, Text, themed} from './ui';
import {apiBase} from './config';
import {
  deletionSummary, exportLinkValid, istDate, latestExport, nextExportAt, safeDownloadPath,
  type DeletionView, type PrivacyRequest,
} from './privacyUi';

type Api = <T>(path: string, method?: string, body?: object, token?: string) => Promise<T>;
type ExportCreated = {request_id: string; expires_at: string; download_path: string};

function Action({label, onPress, disabled, secondary = false}: {label: string; onPress: () => void; disabled: boolean; secondary?: boolean}) {
  return (
    <Pressable accessibilityRole="button" accessibilityState={{disabled}} disabled={disabled} onPress={onPress}
      style={[s.button, secondary && s.secondary, disabled && s.disabled]}>
      <Text style={[s.buttonText, secondary && s.secondaryText]}>{label}</Text>
    </Pressable>
  );
}

const status = (error: unknown) => (error instanceof Error ? /\((\d{3})\)/.exec(error.message)?.[1] : undefined);

// Shown on the Privacy information page of a signed-in customer.
export function DataExport({api}: {api: Api}) {
  const [requests, setRequests] = useState<PrivacyRequest[] | null>(null);
  const [created, setCreated] = useState<ExportCreated | null>(null);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const load = useCallback(async () => {
    try { setRequests(await api<PrivacyRequest[]>('/privacy/requests')); } catch { setRequests(null); }
  }, [api]);
  useEffect(() => { void load(); }, [load]);
  const now = Date.now();
  const last = latestExport(requests);
  const waitUntil = nextExportAt(requests);
  const request = async () => {
    if (busy) return;
    setBusy(true); setNote('');
    try {
      const result = await api<ExportCreated>('/privacy/exports', 'POST');
      if (!safeDownloadPath(result.download_path)) throw new Error('Request failed (502)');
      setCreated(result);
      await load();
    } catch (error) {
      setNote(status(error) === '409' ? 'You can request one copy of your data every 24 hours.'
        : status(error) === '503' ? 'Data export is not available on this server.'
        : 'Could not prepare your data. Try again later.');
    } finally { setBusy(false); }
  };
  const path = created && safeDownloadPath(created.download_path);
  return <View style={s.card}>
    <Text accessibilityRole="header" style={s.title}>Download my data</Text>
    <Text style={s.body}>Get a copy of your account, profile, bookings, devices, notification settings, consents and
      support requests as a file. The download link works for 24 hours and is shown only once.</Text>
    {path && exportLinkValid(created.expires_at, now) ? <>
      <Text style={s.body}>Your file is ready. Link valid until {istDate(created.expires_at)}.</Text>
      <Action label="Open download link" disabled={busy} onPress={() => { void Linking.openURL(apiBase + path); }} />
    </> : <Action label="Prepare my data" disabled={busy || waitUntil > now} onPress={() => { void request(); }} />}
    {!path && last && waitUntil > now && <Text style={s.body}>
      Last requested {istDate(last.requested_at)}. You can request a new copy after 24 hours.</Text>}
    {busy && <ActivityIndicator accessibilityLabel="Preparing your data" color={palette.action} />}
    {!!note && <Text accessibilityLiveRegion="polite" style={s.error}>{note}</Text>}
  </View>;
}

// Shown on the sign-in screen: a deactivated account (deletion requested) cannot sign in, so status and
// cancel use a fresh Firebase ID token instead of a session.
export function DeletionRecovery({api, identityToken, onCancelled}: {
  api: Api; identityToken: () => Promise<string>; onCancelled: () => void;
}) {
  const [view, setView] = useState<DeletionView | null | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const call = async (path: string) => {
    if (busy) return;
    setBusy(true); setNote('');
    try {
      const result = await api<DeletionView>(path, 'POST', {firebase_id_token: await identityToken()}, '');
      setView(result);
      if (result.status === 'CANCELLED' && path.endsWith('/cancel')) onCancelled();
    } catch (error) {
      const code = status(error);
      if (code === '404') setView(null);
      else setNote(code === '409' ? 'This deletion can no longer be cancelled.'
        : code === '401' ? 'Verify your mobile number first, then try again.'
        : 'Could not reach the server. Try again.');
    } finally { setBusy(false); }
  };
  return <View style={s.card}>
    <Text accessibilityRole="header" style={s.title}>Asked to delete your account?</Text>
    <Text style={s.body}>A deleted account stays recoverable for 30 days. Check its status with the number you
      verified on this device.</Text>
    {view !== undefined && <Text accessibilityLiveRegion="polite" style={s.body}>{deletionSummary(view, Date.now())}</Text>}
    <Action label="Check deletion status" secondary disabled={busy} onPress={() => { void call('/privacy/deletion/status'); }} />
    {view?.cancellable && <Action label="Cancel deletion and keep my account" disabled={busy}
      onPress={() => { void call('/privacy/deletion/cancel'); }} />}
    {busy && <ActivityIndicator accessibilityLabel="Checking deletion status" color={palette.action} />}
    {!!note && <Text accessibilityLiveRegion="polite" style={s.error}>{note}</Text>}
  </View>;
}

const s = themed(() => StyleSheet.create({
  card: {backgroundColor: palette.surface, borderRadius: 20, padding: 20, gap: 12, borderWidth: 1, borderColor: palette.border},
  title: {fontSize: 18, fontWeight: '700', color: palette.ink},
  body: {fontSize: 15, lineHeight: 22, color: palette.muted},
  error: {fontSize: 14, color: palette.danger},
  button: {alignItems: 'center', borderRadius: 12, backgroundColor: palette.action, padding: 13, minHeight: 48, justifyContent: 'center'},
  buttonText: {color: palette.onAction, fontSize: 16, fontWeight: '600', textAlign: 'center'},
  secondary: {backgroundColor: palette.chip, borderWidth: 1, borderColor: palette.border},
  secondaryText: {color: palette.ink},
  disabled: {opacity: 0.55},
}));
