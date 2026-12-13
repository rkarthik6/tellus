import {SafeAreaProvider, SafeAreaView} from 'react-native-safe-area-context';
import {useAppName} from './src/branding';
import {
  Header, Navigation, palette, type Destination, Text, TextInput, themed,
  applyTheme, defaultTheme, themeNames, themes, type ThemeName,
} from './src/ui';
import {useCallback, useEffect, useRef, useState} from 'react';
import {apiBase} from './src/config';
import Home from './src/Home';
import Grounds from './src/Grounds';
import Details, {type DetailsAction} from './src/Details';
import Bookings from './src/Bookings';
import Owner from './src/Owner';
import Cricket from './src/Cricket';
import Engagement, {engagementPages, type EngagementPage} from './src/Engagement';
import {pushBookingId, usePushNotifications} from './src/pushNotifications';
import {DataExport, DeletionRecovery} from './src/Privacy';
import {isCurrentToken, sessionDeadline, renewalDue} from './src/engagementUi';
import {getAuth, signInWithPhoneNumber, signOut} from '@react-native-firebase/auth';
import * as Crypto from 'expo-crypto';
import * as SecureStore from 'expo-secure-store';
import {ActivityIndicator, Alert, BackHandler, KeyboardAvoidingView, Platform, Pressable, ScrollView, StatusBar, StyleSheet, View} from 'react-native';

const base = apiBase;
const installationKey = 'pitchgo.installation';
const themeKey = 'pitchgo.theme.v2'; // v2: default changed to Light Forest
let installationPromise: Promise<string> | undefined;

function getInstallationId() {
  installationPromise ??= (async () => {
    const stored = await SecureStore.getItemAsync(installationKey);
    if (stored && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(stored)) return stored;
    const id = Crypto.randomUUID();
    await SecureStore.setItemAsync(installationKey, id);
    return id;
  })().catch(error => {
    installationPromise = undefined;
    throw error;
  });
  return installationPromise;
}
const playerTypes = ['BATSMAN', 'BOWLER', 'ALL_ROUNDER', 'WICKET_KEEPER'] as const;
const formats = ['T10', 'T20', 'ODI', 'TEST'] as const;
const playerLabels = {
  BATSMAN: 'Batsman', BOWLER: 'Bowler', ALL_ROUNDER: 'All-rounder', WICKET_KEEPER: 'Wicket-keeper',
};
type Profile = {
  display_name: string;
  player_type: typeof playerTypes[number] | null;
  preferred_format: typeof formats[number] | null;
  home_city: string | null;
};
type Session = {access_token: string; roles: string[]; expires_in: number};
type Device = {installation_id: string; platform: 'ANDROID' | 'IOS'; app_version: string};
type PrivacyStatus = {storage: string; policy_status: string; deletion_available: string};
type Challenge = Awaited<ReturnType<typeof signInWithPhoneNumber>>;
const sessionExpired = 'Session ended or was revoked. Sign in again securely.';
const noFirebaseUser = 'No Firebase user';
const badCredentials = 'Incorrect username or password.';
const devLoginUnavailable = 'Developer login is not available on this server. Start it with scripts/start-local.ps1.';
// LOCAL TESTING ONLY: username/password sign-in against the mock identity server (see RUNNING.md).
// Shown only in development builds started with EXPO_PUBLIC_DEV_LOGIN=1.
const devLoginEnabled = __DEV__ && process.env.EXPO_PUBLIC_DEV_LOGIN === '1';

// Firebase calls throw when the native Firebase config is missing; keep the UI alive instead.
function firebaseUser() {
  try { return getAuth().currentUser; } catch { return null; }
}
async function firebaseSignOut() {
  try { await signOut(getAuth()); } catch { /* not signed in or Firebase not configured */ }
}
type AccountPage = 'overview' | 'player' | 'settings' | 'devices' | 'privacy' | 'delete' | EngagementPage;
const accountTitles: Record<Exclude<AccountPage, EngagementPage>, string> = {
  overview: 'Profile', player: 'Player information', settings: 'Account settings',
  devices: 'My devices', privacy: 'Privacy', delete: 'Delete account',
};
const accountParent: Record<Exclude<AccountPage, EngagementPage>, AccountPage | null> = {
  overview: null, player: 'overview', settings: 'overview', devices: 'settings', privacy: 'settings', delete: 'settings',
};
const authErrors: Record<string, string> = {
  'auth/invalid-phone-number': 'Enter a valid mobile number with the country code.',
  'auth/operation-not-allowed': 'Firebase blocked this phone sign-in. Check that Phone is enabled and that this country is allowed under Authentication → Settings → SMS region policy.',
  'auth/app-not-authorized': 'This app is not authorised in Firebase. Add the SHA-1/SHA-256 fingerprints in Firebase project settings.',
  'auth/invalid-verification-code': 'Incorrect verification code. Try again.',
  'auth/too-many-requests': 'Too many attempts. Try again later.',
  'auth/session-expired': 'Verification expired. Change number to request a new code.',
  'auth/network-request-failed': 'Network error. Check your connection and try again.',
};

function errorMessage(error: unknown) {
  if (error instanceof Error && [sessionExpired, badCredentials, devLoginUnavailable].includes(error.message)) return error.message;
  if (error instanceof Error && error.message === noFirebaseUser) {
    return 'No Firebase sign-in was found on this device. Verify your mobile number instead.';
  }
  if (error instanceof Error && error.name === 'AbortError') {
    return 'Request timed out. Check the current status before retrying a booking or payment.';
  }
  const code = (error as {code?: string} | null)?.code;
  return (code && authErrors[code]) || 'Request failed. Check your connection and sign-in details.';
}

function Action({label, onPress, disabled, secondary = false}: {
  label: string; onPress: () => void; disabled: boolean; secondary?: boolean;
}) {
  return (
    <Pressable accessibilityRole="button" accessibilityState={{disabled}} disabled={disabled} onPress={onPress}
      style={[styles.button, secondary && styles.secondary, disabled && styles.disabled]}>
      <Text style={[styles.buttonText, secondary && styles.secondaryText]}>{label}</Text>
    </Pressable>
  );
}

export default function App() {
  return <SafeAreaProvider><Application /></SafeAreaProvider>;
}

function Application() {
  const appName = useAppName();
  const [tab, setTab] = useState<Destination>('Home');
  const [pushTarget, setPushTarget] = useState<{bookingId?: string}>();
  const [theme, setThemeState] = useState<ThemeName>(defaultTheme);
  useEffect(() => {
    SecureStore.getItemAsync(themeKey).then(saved => {
      if (saved && saved in themes) { applyTheme(saved as ThemeName); setThemeState(saved as ThemeName); }
    }).catch(() => {});
  }, []);
  const chooseTheme = (name: ThemeName) => {
    applyTheme(name);
    setThemeState(name);
    SecureStore.setItemAsync(themeKey, name).catch(() => {});
  };
  const [accountPage, setAccountPage] = useState<AccountPage>('overview');
  const [recovery, setRecovery] = useState(false);
  const [confirmation, setConfirmation] = useState('');
  const [privacy, setPrivacy] = useState<PrivacyStatus | null>(null);
  const [draft, setDraft] = useState<Profile | null>(null);
  const running = useRef(false);
  const childRunning = useRef(false);
  const [childBusy, setChildBusy] = useState(false);
  const lockChild = useCallback((value: boolean) => {
    childRunning.current = value;
    setChildBusy(value);
  }, []);
  const [phone, setPhone] = useState('');
  const phoneValid = /^\+[1-9]\d{7,14}$/.test(phone.trim());
  const [sentTo, setSentTo] = useState('');
  const resendAfter = useRef(new Map<string, number>());
  const [otpClock, setOtpClock] = useState(Date.now);
  const [code, setCode] = useState('');
  const [challenge, setChallenge] = useState<Challenge | null>(null);
  const [session, setSession] = useState<Session | null>(null);
  const otpWait = (number: string) =>
    Math.max(0, Math.ceil(((resendAfter.current.get(number) ?? 0) - otpClock) / 1000));
  const waitSeconds = otpWait(sentTo);
  const sendWait = otpWait(phone.trim());
  const coolingDown = !session && !recovery && (challenge ? waitSeconds : sendWait) > 0;
  useEffect(() => {
    if (!coolingDown) return;
    const timer = setInterval(() => setOtpClock(Date.now()), 1000);
    return () => clearInterval(timer);
  }, [coolingDown]);
  const currentToken = useRef<string | undefined>(undefined);
  const [deadline, setDeadline] = useState(0);
  const [clock, setClock] = useState(Date.now);
  useEffect(() => {
    const timer = setInterval(() => setClock(Date.now()), 15000);
    return () => clearInterval(timer);
  }, []);
  const scopedLock = useCallback((value: boolean) => {
    if (isCurrentToken(session?.access_token, currentToken.current)) lockChild(value);
  }, [session?.access_token, lockChild]);
  const devIdentity = useRef<{uid: string; token: string} | null>(null);
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [userId, setUserId] = useState('');
  const [ground, setGround] = useState<{id: string; date?: string; ball?: string} | null>(null);
  const [detailsAction, setDetailsAction] = useState<DetailsAction>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [devices, setDevices] = useState<Device[] | null>(null);

  const scroll = useRef<ScrollView>(null);
  const partnerOrigin = useRef<'Home' | 'Profile'>('Home');

  function openPartner(origin: 'Home' | 'Profile') {
    partnerOrigin.current = origin;
    setTab('Partner');
  }

  const back = useCallback(() => {
    if (running.current || childRunning.current) return true;
    if (ground) {
      setGround(null);
      return true;
    }
    if (tab === 'Cricket') {
      setTab('Profile');
      return true;
    }
    if (tab === 'Partner') {
      setTab(partnerOrigin.current);
      return true;
    }
    const parent = engagementPages.includes(accountPage as EngagementPage) ? 'overview' : accountParent[accountPage as Exclude<AccountPage, EngagementPage>];
    if (session && tab === 'Profile' && parent) {
      if (accountPage === 'player') setDraft(null);
      setAccountPage(parent);
      return true;
    }
    if (!session && challenge && !recovery) { setChallenge(null); setCode(''); return true; }
    if (!session && recovery) {
      setRecovery(false);
      return true;
    }
    return false;
  }, [accountPage, challenge, ground, recovery, session, tab]);
  const canGoBack = !!ground || tab === 'Cricket' || tab === 'Partner' || (!!session && tab === 'Profile' && accountPage !== 'overview')
    || (!session && (recovery || !!challenge));
  useEffect(() => {
    scroll.current?.scrollTo({y: 0, animated: false});
  }, [accountPage, ground, tab]);

  useEffect(() => {
    const subscription = BackHandler.addEventListener('hardwareBackPress', back);
    return () => subscription.remove();
  }, [back]);

  const clearSession = useCallback(() => {
    currentToken.current = undefined;
    devIdentity.current = null;
    setSession(null);
    setDeadline(0);
    lockChild(false);
    setAccountPage('overview');
    setConfirmation('');
    setPrivacy(null);
    setDraft(null);
    setProfile(null);
    setDevices(null);
    setChallenge(null);
    setCode('');
    setTab('Home');
    setPushTarget(undefined);
    setUserId('');
    setGround(null);
  }, [lockChild]);

  const api = useCallback(async <T,>(path: string, method = 'GET', body?: object, token = session?.access_token): Promise<T> => {
    // Abort after 20 s (including body parsing). A timeout does not prove a mutation failed,
    // so the message tells the user to check status before retrying.
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 20000);
    try {
      const response = await fetch(base + '/api/v1' + path, {
        method,
        signal: controller.signal,
        headers: {'Content-Type': 'application/json', ...(token ? {Authorization: 'Bearer ' + token} : {})},
        body: body ? JSON.stringify(body) : undefined,
      });
      if (response.status === 401 && token) {
        if (isCurrentToken(token, currentToken.current)) {
          const wasDeveloper = !!devIdentity.current;
          clearSession();
          setRecovery(!wasDeveloper);
          setMessage(sessionExpired);
        }
        throw new Error(sessionExpired);
      }
      if (!response.ok) throw new Error('Request failed (' + response.status + ')');
      return response.status === 204 ? undefined as T : await response.json();
    } finally {
      clearTimeout(timeout);
    }
  }, [clearSession, session?.access_token]);


  const openPush = useCallback((bookingId?: string) => {
    setGround(null);
    setAccountPage('overview');
    setTab('Bookings');
    setPushTarget({bookingId});
  }, []);
  const push = usePushNotifications(api, !!session, getInstallationId, openPush);
  async function run(operation: () => Promise<void>) {
    if (running.current) return;
    running.current = true;
    setBusy(true);
    setMessage('');
    try {
      await operation();
    } catch (error) {
      setMessage(errorMessage(error));
    } finally {
      running.current = false;
      setBusy(false);
    }
  }

  function identityUid() {
    return devIdentity.current?.uid ?? firebaseUser()?.uid;
  }

  async function identityToken() {
    if (devIdentity.current) return devIdentity.current.token;
    const user = firebaseUser();
    if (!user) throw new Error(noFirebaseUser);
    return user.getIdToken(true);
  }

  async function exchange(refresh = false) {
    const uid = identityUid();
    if (!uid) throw new Error(noFirebaseUser);
    const previousToken = currentToken.current;
    if (refresh && (!previousToken || uid !== userId)) throw new Error(sessionExpired);
    const started = Date.now();
    const result = await api<Session>(refresh ? '/auth/session/refresh' : '/auth/session', 'POST', {
      firebase_id_token: await identityToken(),
      installation_id: await getInstallationId(),
      platform: Platform.OS === 'ios' ? 'IOS' : 'ANDROID',
      app_version: '0.1.0',
    }, refresh ? previousToken : '');
    if (identityUid() !== uid || currentToken.current !== previousToken) throw new Error(sessionExpired);
    if (!refresh) {
      const updated = await api<Profile>('/users/me', 'GET', undefined, result.access_token);
      if (identityUid() !== uid || currentToken.current !== previousToken) throw new Error(sessionExpired);
      setProfile(updated);
      setUserId(uid);
      setTab('Home');
    }
    setRecovery(false);
    setDeadline(sessionDeadline(started, result.expires_in));
    setClock(Date.now());
    currentToken.current = result.access_token;
    setSession(result);
  }

  async function loadDevices() {
    setDevices(await api<Device[]>('/auth/devices'));
  }

  async function revokeDevice(device: Device) {
    const currentDevice = device.installation_id === await getInstallationId();
    await api('/auth/devices/' + encodeURIComponent(device.installation_id), 'DELETE');
    if (currentDevice) {
      clearSession();
      await firebaseSignOut();
    } else {
      await loadDevices();
    }
  }

  async function showPrivacy() {
    setPrivacy(await api<PrivacyStatus>('/privacy/status'));
  }

  async function requestDeletion() {
    if (confirmation !== 'DELETE') return;
    await api('/users/me/deletion-request', 'POST', {
      firebase_id_token: await identityToken(),
      confirmation: 'DELETE',
    });
    clearSession();
    await firebaseSignOut();
    setMessage('Account deletion requested. Your account will be deleted in 30 days. To cancel, sign in again with the same number before then.');
  }

  function openAccount(page: AccountPage) {
    setMessage('');
    setAccountPage(page);
  }

  async function devSignIn() {
    let login: {firebase_id_token: string; uid: string};
    try {
      login = await api('/dev/login', 'POST', {username: username.trim(), password}, '');
    } catch (error) {
      const status = error instanceof Error ? error.message : '';
      if (status.includes('(401)') || status.includes('(422)')) throw new Error(badCredentials);
      if (status.includes('(404)')) throw new Error(devLoginUnavailable);
      throw error;
    }
    devIdentity.current = {uid: login.uid, token: login.firebase_id_token};
    setPassword('');
    try {
      await exchange();
    } catch (error) {
      devIdentity.current = null;
      throw error;
    }
  }

  async function sendCode(number = phone.trim()) {
    const now = Date.now();
    if ((resendAfter.current.get(number) ?? 0) > now) return;
    const confirmation = await signInWithPhoneNumber(getAuth(), number, undefined, resendAfter.current.has(number));
    const sentAt = Date.now();
    resendAfter.current.set(number, sentAt + 60_000);
    setOtpClock(sentAt);
    setChallenge(confirmation);
    setSentTo(number);
    setCode('');
  }

  return (
    <SafeAreaView key={theme} style={styles.page} edges={['bottom', 'left', 'right']}>
      <StatusBar barStyle="light-content" backgroundColor={palette.primary} />
      <KeyboardAvoidingView style={styles.flex} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
      <Header title={!session ? (recovery ? 'Session recovery' : challenge ? 'Verification' : 'Login')
        : ground ? 'Ground details' : tab === 'Partner' ? 'Partner management' : tab === 'Cricket' ? 'Cricket club'
        : tab === 'Profile' ? (accountTitles[accountPage as Exclude<AccountPage, EngagementPage>] ?? accountPage) : tab}
        back={canGoBack ? back : undefined} />
      {session && renewalDue(deadline, clock) && <View style={styles.renewal}>
        <Text accessibilityLiveRegion="polite" style={styles.label}>Session may end soon. Refresh when no booking request is active.</Text>
        <Action label="Refresh secure session" disabled={busy || childBusy} secondary
          onPress={() => { if (!childRunning.current) void run(() => exchange(true)); }} />
      </View>}
      <ScrollView style={styles.scroll} ref={scroll} keyboardShouldPersistTaps="handled" contentContainerStyle={styles.content}>
        {!session ? (<>
          <View style={styles.card}>
            <Text accessibilityRole="header" style={styles.heading}>
              {recovery ? 'Recover your session' : challenge ? 'Verify your number' : 'Ready to play?'}
            </Text>
            {recovery ? <>
              <Text style={styles.muted}>
                Continue with the Firebase account already signed in on this device. If none is found, verify your mobile number again.
              </Text>
              <Action label="Recover session" disabled={busy} onPress={() => run(() => exchange())} />
              <Action label="Back to mobile login" secondary disabled={busy} onPress={() => {setRecovery(false); setMessage('');}} />
              <DeletionRecovery api={api} identityToken={identityToken}
                onCancelled={() => { setMessage('Deletion cancelled. Signing you in again.'); void run(() => exchange()); }} />
            </> : challenge ? <>
              <Text style={styles.muted}>Enter the six-digit code sent to {sentTo}.</Text>
              <TextInput accessibilityLabel="Verification code" placeholder="000000" value={code}
                onChangeText={value => setCode(value.replace(/\D/g, ''))} keyboardType="number-pad"
                autoComplete="sms-otp" textContentType="oneTimeCode" maxLength={6} style={styles.input} />
              <Action label="Verify and continue" disabled={busy || !/^\d{6}$/.test(code)} onPress={() => run(async () => {
                await challenge.confirm(code);
                setRecovery(true);
                setChallenge(null);
                setCode('');
                await exchange();
              })} />
              <Action label={waitSeconds ? 'Resend OTP in ' + waitSeconds + 's' : 'Resend OTP'}
                secondary disabled={busy || waitSeconds > 0} onPress={() => run(() => sendCode(sentTo))} />
              <Action label="Change number" secondary disabled={busy} onPress={() => {
                setChallenge(null);
                setCode('');
                setMessage('');
              }} />
            </> : <>
              <Text style={styles.muted}>Find your ground. Play your game.</Text>
              <Text style={styles.label}>Mobile number</Text>
              <TextInput accessibilityLabel="Mobile number" placeholder="+91" value={phone}
                onChangeText={value => setPhone(value.replace(/[^+\d]/g, ''))} keyboardType="phone-pad"
                autoComplete="tel" textContentType="telephoneNumber" maxLength={16} style={styles.input} />
              {phone.length > 3 && !phoneValid
                ? <Text style={styles.error}>Use international format, for example +919876543210.</Text>
                : <Text style={styles.helper}>Include your country code.</Text>}
              <Action label={sendWait ? 'Send OTP in ' + sendWait + 's' : 'Send OTP'}
                disabled={busy || !phoneValid || sendWait > 0} onPress={() => run(sendCode)} />
              <Action label="Resume Firebase sign-in" secondary disabled={busy}
                onPress={() => {setRecovery(true); setMessage('');}} />
            </>}
          </View>
          {devLoginEnabled && !recovery && !challenge && <View style={[styles.card, styles.devCard]}>
            <Text accessibilityRole="header" style={styles.label}>Developer login · local testing only</Text>
            <Text style={styles.helper}>Test accounts: customer / customer123 · player2 / player123 · owner / owner123 · admin / admin123</Text>
            <TextInput accessibilityLabel="Username" placeholder="Username" autoCapitalize="none" autoCorrect={false}
              value={username} onChangeText={setUsername} maxLength={40} style={styles.input} />
            <TextInput accessibilityLabel="Password" placeholder="Password" secureTextEntry autoCapitalize="none"
              value={password} onChangeText={setPassword} maxLength={64} style={styles.input}
              onSubmitEditing={() => { if (username.trim() && password) run(devSignIn); }} />
            <Action label="Sign in" disabled={busy || !username.trim() || !password} onPress={() => run(devSignIn)} />
          </View>}
          </>
        ) : profile && (
          <View style={styles.group}>
            {ground && <Details key={ground.id} api={api} id={ground.id} onAction={setDetailsAction}
              initialDate={ground.date} initialBall={ground.ball} onBusy={scopedLock} />}
            {tab === 'Home' && <View style={ground ? styles.hidden : undefined}>
              <Home key={userId} api={api} userId={userId} onGrounds={() => setTab('Grounds')}
                onGround={id => setGround({id})} onPartner={() => openPartner('Home')}
                onNotifications={() => { setTab('Profile'); openAccount('Notifications'); }} />
            </View>}
            {tab === 'Grounds' && <View style={ground ? styles.hidden : undefined}>
              <Grounds api={api} onGround={(id, date, ball) => setGround({id, date, ball})} />
            </View>}
            {tab === 'Profile' ? <>
              {accountPage === 'overview' && <>
                <View style={styles.hero}>
                  <Text accessibilityElementsHidden importantForAccessibility="no" style={styles.avatar}>
                    {(profile.display_name.trim()[0] ?? '?').toUpperCase()}
                  </Text>
                  <Text accessibilityRole="header" style={styles.heroTitle}>{profile.display_name}</Text>
                  <Text style={styles.heroText}>{firebaseUser()?.phoneNumber ?? (devIdentity.current ? 'Developer test account' : '')}</Text>
                  <Text style={styles.heroText}>{session.roles.join(', ')}</Text>
                </View>
                <View style={styles.card}>
                  <Text style={styles.label}>Player type</Text>
                  <Text style={styles.muted}>{profile.player_type ? playerLabels[profile.player_type] : 'Not set'}</Text>
                  <Text style={styles.label}>Preferred format</Text>
                  <Text style={styles.muted}>{profile.preferred_format ?? 'Not set'}</Text>
                  <Text style={styles.label}>Home city</Text>
                  <Text style={styles.muted}>{profile.home_city || 'Not set'}</Text>
                </View>
                <View style={styles.card}>
                  <Action label="Edit player information" secondary disabled={busy}
                    onPress={() => {setDraft({...profile}); openAccount('player');}} />
                  <Action label="Account settings" secondary disabled={busy} onPress={() => openAccount('settings')} />
                  <Action label="Cricket club · Development preview" secondary disabled={busy} onPress={() => setTab('Cricket')} />
                  <Action label={`${appName} Partner`} secondary disabled={busy} onPress={() => openPartner('Profile')} />
                </View>
                <View style={styles.card}>
                  <Text accessibilityRole="header" style={styles.label}>App theme</Text>
                  <View style={styles.choices}>{themeNames.map(name => (
                    <Pressable key={name} accessibilityRole="button" accessibilityState={{selected: theme === name}}
                      onPress={() => chooseTheme(name)} style={[styles.chip, theme === name && styles.selected]}>
                      <View style={styles.swatches}>
                        {(['primary', 'accent', 'background'] as const).map(k => (
                          <View key={k} style={[styles.swatch, {backgroundColor: themes[name].palette[k]}]} />
                        ))}
                      </View>
                      <Text style={styles.chipText}>{themes[name].label}</Text>
                    </Pressable>
                  ))}</View>
                </View>
                <View style={styles.card}>
                  <Text accessibilityRole="header" style={styles.label}>More</Text>
                  {engagementPages.map(page => <Action key={page} label={page} secondary disabled={busy} onPress={() => openAccount(page)} />)}
                </View>
              </>}
              {engagementPages.includes(accountPage as EngagementPage) && <Engagement key={accountPage} page={accountPage as EngagementPage} api={api} onBooking={openPush} notificationRevision={push.revision}
                onGround={id => { setTab('Grounds'); setGround({id}); }} />}
              {accountPage === 'player' && draft && <View style={styles.card}>
                <Text accessibilityRole="header" style={styles.heading}>Player information</Text>
                <Text style={styles.label}>Player name</Text>
                <TextInput accessibilityLabel="Player name" value={draft.display_name} maxLength={80}
                  onChangeText={display_name => setDraft({...draft, display_name})} style={styles.input} />
                <Text style={styles.label}>Player type</Text>
                <View style={styles.choices}>{playerTypes.map(value => (
                  <Pressable key={value} accessibilityRole="button"
                    accessibilityState={{selected: draft.player_type === value}}
                    onPress={() => setDraft({...draft, player_type: value})}
                    style={[styles.chip, draft.player_type === value && styles.selected]}>
                    <Text style={styles.chipText}>{playerLabels[value]}</Text>
                  </Pressable>
                ))}</View>
                <Text style={styles.label}>Preferred format</Text>
                <View style={styles.choices}>{formats.map(value => (
                  <Pressable key={value} accessibilityRole="button"
                    accessibilityState={{selected: draft.preferred_format === value}}
                    onPress={() => setDraft({...draft, preferred_format: value})}
                    style={[styles.chip, draft.preferred_format === value && styles.selected]}>
                    <Text style={styles.chipText}>{value}</Text>
                  </Pressable>
                ))}</View>
                <Text style={styles.label}>Home city</Text>
                <TextInput accessibilityLabel="Home city" value={draft.home_city ?? ''} maxLength={100}
                  onChangeText={home_city => setDraft({...draft, home_city})} style={styles.input} />
                <Action label="Save profile" disabled={busy || !draft.display_name.trim()} onPress={() => run(async () => {
                  if (identityUid() !== userId) throw new Error(sessionExpired);
                  const updated = await api<Profile>('/users/me', 'PATCH', {
                    display_name: draft.display_name.trim(),
                    player_type: draft.player_type,
                    preferred_format: draft.preferred_format,
                    home_city: draft.home_city?.trim() || null,
                  });
                  setProfile(updated);
                  setDraft(null);
                  setAccountPage('overview');
                  setMessage('Profile saved.');
                })} />
                <Action label="Discard changes" secondary disabled={busy} onPress={() => {setDraft(null); openAccount('overview');}} />
              </View>}
              {accountPage === 'settings' && <>
                <View style={styles.card}>
                  <Text accessibilityRole="header" style={styles.heading}>Account &amp; security</Text>
                  <Action label="My devices" secondary disabled={busy} onPress={() => {openAccount('devices'); run(loadDevices);}} />
                  <Action label="Privacy information" secondary disabled={busy} onPress={() => {openAccount('privacy'); run(showPrivacy);}} />
                  <Action label="Request account deletion" secondary disabled={busy}
                    onPress={() => {setConfirmation(''); openAccount('delete');}} />
                </View>
                <View style={styles.card}>
                  <Text accessibilityRole="header" style={styles.heading}>Sessions</Text>
                  <Action label="Refresh session" secondary disabled={busy} onPress={() => run(async () => {
                    await exchange(true);
                    setMessage('Session refreshed.');
                  })} />
                  <Action label="Sign out all sessions" secondary disabled={busy} onPress={() => run(async () => {
                    await push.unregister();
                    try {
                      await api('/auth/logout-all', 'POST');
                    } finally {
                      clearSession();
                      await firebaseSignOut();
                    }
                  })} />
                  <Action label="Sign out" disabled={busy} onPress={() => run(async () => {
                    try {
                      await push.unregister();
                      await api('/auth/logout', 'POST');
                    } finally {
                      clearSession();
                      await firebaseSignOut();
                    }
                  })} />
                </View>
              </>}
              {accountPage === 'devices' && <View style={styles.card}>
                <Text accessibilityRole="header" style={styles.heading}>My devices</Text>
                <Action label="Reload devices" secondary disabled={busy} onPress={() => run(loadDevices)} />
                {devices?.length === 0 && <Text style={styles.muted}>No active devices.</Text>}
                {devices?.map(device => (
                  <View key={device.installation_id} style={styles.group}>
                    <Text style={styles.muted}>
                      {device.platform === 'IOS' ? 'iOS' : 'Android'} · {device.installation_id.slice(0, 8)} · v{device.app_version}
                    </Text>
                    <Action label="Revoke device" secondary disabled={busy} onPress={() => {
                      Alert.alert('Revoke device?', 'This ends the backend session for this installation.', [
                        {text: 'Cancel', style: 'cancel'},
                        {text: 'Revoke', style: 'destructive', onPress: () => run(() => revokeDevice(device))},
                      ]);
                    }} />
                  </View>
                ))}
              </View>}
              {accountPage === 'privacy' && <View style={styles.card}>
                <Text accessibilityRole="header" style={styles.heading}>Privacy information</Text>
                {privacy ? <>
                  <Text style={styles.label}>Policy</Text>
                  <Text style={styles.muted}>
                    {privacy.policy_status === 'PENDING_APPROVAL' ? 'The privacy policy is pending approval.' : privacy.policy_status}
                  </Text>
                  <Text style={styles.label}>Storage</Text>
                  <Text style={styles.muted}>{privacy.storage}</Text>
                  <Text style={styles.label}>Deletion</Text>
                  <Text style={styles.muted}>{privacy.deletion_available}</Text>
                </> : !busy && <Text style={styles.muted}>Privacy status not loaded.</Text>}
                <Action label="Reload privacy status" secondary disabled={busy} onPress={() => run(showPrivacy)} />
              </View>}
              {accountPage === 'privacy' && <DataExport api={api} />}
              {accountPage === 'delete' && <View style={styles.card}>
                <Text accessibilityRole="header" style={styles.heading}>Request account deletion</Text>
                <Text style={styles.muted}>
                  Your account is deactivated straight away and you are signed out on every device. After 30 days your
                  name, contact details, profile, devices and notification settings are deleted, and your sign-in is removed.
                  Until then you can cancel by signing in again with the same number. Booking and payment records are kept
                  anonymously for the period the law requires. Development build: bookings and payments here are simulated.
                </Text>
                <Text style={styles.label}>Type DELETE to confirm</Text>
                <TextInput accessibilityLabel="Type DELETE to confirm" autoCapitalize="characters" autoCorrect={false}
                  value={confirmation} onChangeText={setConfirmation} style={styles.input} />
                <Action label="Confirm deletion request" disabled={busy || confirmation !== 'DELETE'}
                  onPress={() => run(requestDeletion)} />
              </View>}
            </> : tab === 'Bookings' ? <Bookings api={api} onBusy={scopedLock} notification={pushTarget} /> : tab === 'Partner' ? <Owner api={api} /> : tab === 'Cricket' ? <Cricket key={userId} /> : null}
          </View>
        )}
        {busy && <ActivityIndicator accessibilityLabel="Working" color={palette.action} />}
        {!!message && <Text accessibilityLiveRegion="polite" style={styles.muted}>{message}</Text>}
      </ScrollView>
      {ground && detailsAction && <View style={styles.actionBar}>
        <Action label={detailsAction.label} disabled={busy || childBusy} onPress={detailsAction.onPress} />
      </View>}
      {session && push.banner && <Pressable accessibilityRole="button" accessibilityLiveRegion="polite"
        style={styles.card} onPress={() => { openPush(pushBookingId(push.banner!)); push.dismiss(); }}>
        <Text style={styles.label}>{push.banner.notification?.title ?? 'Booking update'}</Text>
        {!!push.banner.notification?.body && <Text style={styles.muted}>{push.banner.notification.body}</Text>}
      </Pressable>}
      {session && <Navigation active={tab} disabled={busy || childBusy} onSelect={value => {
        if (running.current || childRunning.current) return;
        setGround(null);
        setPushTarget(undefined);
        setMessage('');
        setDraft(null);
        setAccountPage('overview');
        setTab(value);
      }} />}
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

const styles = themed(() => StyleSheet.create({
  hidden: {display: 'none'},
  page: {flex: 1, backgroundColor: palette.background},
  scroll: {flex: 1, backgroundColor: palette.background},
  actionBar: {padding: 12, backgroundColor: palette.surface, borderTopWidth: 1, borderColor: palette.border},
  renewal: {padding: 8, gap: 8, backgroundColor: palette.selected},
  content: {padding: 16, paddingBottom: 32, gap: 16, width: '100%', maxWidth: 560, alignSelf: 'center'},
  heading: {fontSize: 27, fontWeight: '700', color: palette.ink},
  muted: {fontSize: 15, lineHeight: 22, color: palette.muted},
  group: {gap: 12},
  card: {backgroundColor: palette.surface, borderRadius: 20, padding: 20, gap: 12, borderWidth: 1, borderColor: palette.border},
  flex: {flex: 1},
  hero: {alignItems: 'center', backgroundColor: palette.primary, borderRadius: 20, padding: 22, gap: 6, borderWidth: 1, borderColor: palette.border},
  avatar: {backgroundColor: palette.accent, color: palette.onAccent, fontSize: 28, fontWeight: '800', width: 64, height: 64,
    lineHeight: 64, textAlign: 'center', borderRadius: 32, overflow: 'hidden'},
  helper: {fontSize: 13, color: palette.muted},
  devCard: {borderWidth: 2, borderColor: palette.accent, borderStyle: 'dashed'},
  error: {fontSize: 13, color: palette.danger},
  heroTitle: {color: palette.onPrimary, fontSize: 24, fontWeight: '700'},
  heroText: {color: palette.onPrimary, fontSize: 15},
  label: {fontSize: 15, fontWeight: '600', color: palette.ink},
  input: {borderWidth: 1, borderColor: palette.border, borderRadius: 10, padding: 12, color: palette.ink, fontSize: 16},
  button: {alignItems: 'center', borderRadius: 12, backgroundColor: palette.action, padding: 13, minHeight: 48, justifyContent: 'center'},
  buttonText: {color: palette.onAction, fontSize: 16, fontWeight: '600', textAlign: 'center'},
  secondary: {backgroundColor: palette.chip, borderWidth: 1, borderColor: palette.border},
  secondaryText: {color: palette.ink},
  disabled: {opacity: 0.55},
  choices: {flexDirection: 'row', flexWrap: 'wrap', gap: 8},
  chip: {minHeight: 44, justifyContent: 'center', paddingHorizontal: 12, paddingVertical: 10, borderRadius: 12, backgroundColor: palette.chip},
  selected: {backgroundColor: palette.selected, borderWidth: 1, borderColor: palette.accent},
  chipText: {color: palette.ink, fontWeight: '600'},
  swatches: {flexDirection: 'row', gap: 3, marginBottom: 4},
  swatch: {width: 14, height: 14, borderRadius: 7, borderWidth: 1, borderColor: palette.border},
}));
