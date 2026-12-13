import {useEffect, useRef, useState} from 'react';
import {PermissionsAndroid, Platform} from 'react-native';
import {
  deleteToken, getInitialNotification, getMessaging, getToken, onMessage,
  onNotificationOpenedApp, onTokenRefresh, type FirebaseMessagingTypes,
} from '@react-native-firebase/messaging';
import type {EngagementApi} from './Engagement';

type Message = FirebaseMessagingTypes.RemoteMessage;

export function pushBookingId(message: Message): string | undefined {
  const value = message.data?.booking_id;
  return typeof value === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)
    ? value : undefined;
}

export function usePushNotifications(api: EngagementApi, signedIn: boolean, installationId: () => Promise<string>,
  open: (bookingId?: string) => void) {
  const [banner, setBanner] = useState<Message>();
  const [revision, setRevision] = useState(0);
  const paused = useRef(false);
  const pending = useRef(Promise.resolve());
  const initialChecked = useRef(false);
  const initial = useRef<Promise<Message | null> | null>(null);

  // Read the notification that launched the app once, at start-up. Waiting until sign-in finishes
  // can lose it: a later intent (for example a sign-in redirect) replaces the launch intent.
  useEffect(() => {
    if (Platform.OS !== 'android') return;
    try {
      initial.current = getInitialNotification(getMessaging()).catch(() => null);
    } catch { /* Firebase is not configured in this build. */ }
  }, []);

  useEffect(() => {
    if (!signedIn || Platform.OS !== 'android') {
      paused.current = false;
      setBanner(undefined);
      return;
    }
    let active = true;
    const allowed = () => active && !paused.current;
    try {
      const messaging = getMessaging();
      let tokenRefreshed = false;
      const register = (token: string) => {
        pending.current = pending.current.then(async () => {
          const installation_id = await installationId();
          if (allowed()) await api('/devices/register', 'POST', {installation_id, platform: 'ANDROID', token});
        }).catch(() => {});
      };
      const opened = (message: Message) => {
        if (allowed()) {
          setBanner(undefined);
          open(pushBookingId(message));
        }
      };
      const unsubscribeOpen = onNotificationOpenedApp(messaging, opened);
      const unsubscribeMessage = onMessage(messaging, message => {
        if (allowed()) {
          setBanner(message);
          setRevision(value => value + 1);
        }
      });
      const unsubscribeRefresh = onTokenRefresh(messaging, token => {
        tokenRefreshed = true;
        if (allowed()) register(token);
      });
      if (!initialChecked.current && initial.current) {
        void initial.current.then(message => {
          if (!allowed()) return;
          initialChecked.current = true;
          if (message) opened(message);
        });
      }
      pending.current = pending.current.then(async () => {
        if (!allowed()) return;
        const permission = PermissionsAndroid.PERMISSIONS.POST_NOTIFICATIONS;
        if (Number(Platform.Version) >= 33 &&
            await PermissionsAndroid.request(permission) !== PermissionsAndroid.RESULTS.GRANTED) return;
        if (!allowed()) return;
        const token = await getToken(messaging);
        if (allowed() && !tokenRefreshed) register(token);
      }).catch(() => {});
      return () => {
        active = false;
        unsubscribeOpen();
        unsubscribeMessage();
        unsubscribeRefresh();
      };
    } catch {
      active = false;
    }
  }, [api, signedIn, installationId, open]);

  useEffect(() => {
    if (!banner) return;
    const timer = setTimeout(() => setBanner(undefined), 7000);
    return () => clearTimeout(timer);
  }, [banner]);

  async function unregister() {
    if (Platform.OS !== 'android') return;
    paused.current = true;
    setBanner(undefined);
    await pending.current;
    try {
      await api('/devices/current', 'DELETE', {installation_id: await installationId()});
    } catch { /* Session revocation also deactivates server-side registrations. */ }
    try {
      await deleteToken(getMessaging());
    } catch { /* The server registration was already deactivated when reachable. */ }
  }

  return {banner, dismiss: () => setBanner(undefined), unregister, revision};
}

