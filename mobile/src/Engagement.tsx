import {useCallback, useEffect, useState} from 'react';
import {useAppName} from './branding';
import {ActivityIndicator, Pressable, StyleSheet, View} from 'react-native';
import {EmptyState, palette, Text, TextInput, themed} from './ui';
import {friendlyError, requestStatusLabel, supportTopics, validateRequest, validateReview, type SupportTopic} from './engagementUi';
export const engagementPages = ['Support','About','Terms','Notifications','Favorites','Reviews','Coupons','Referrals','Promotions'] as const;
export type EngagementPage = typeof engagementPages[number];
/** API client from App.tsx: throws "Request failed (status)" on errors. */
export type EngagementApi = <T>(path: string, method?: string, body?: object) => Promise<T>;
// Pages backed by the API (CR-020, CR-022). The others remain development previews.
const live: EngagementPage[] = ['Support','Favorites','Reviews','Notifications'];

export default function Engagement({page, api, onGround, onBooking, notificationRevision}: {
  page: EngagementPage; api?: EngagementApi; onGround?: (id: string) => void;
  onBooking?: (id?: string) => void; notificationRevision?: number;
}) {
  const appName = useAppName();
  return <View style={s.group}>
    <Text accessibilityRole="header" style={s.heading}>{page}</Text>
    {!(api && live.includes(page)) && <Text style={s.notice}>Development preview · Changes are temporary. No live service or rewards.</Text>}
    {page === 'Support' && (api ? <Support api={api}/> : <View style={s.card}><Text style={s.title}>How can we help?</Text><Text style={s.body}>Support ticket submission and contact channels are not configured.</Text></View>)}
    {page === 'About' && <View style={s.card}><Text style={s.title}>{appName} · 0.1.0</Text><Text style={s.body}>Find cricket grounds, manage simulated bookings and explore cricket community previews.</Text></View>}
    {page === 'Terms' && <View style={s.card}><Text style={s.title}>Draft — not approved terms</Text><Text style={s.body}>This development build does not create real reservations or financial obligations. Production terms, cancellation rules and legal review are pending.</Text></View>}
    {page === 'Notifications' && (api ? <NotificationHistory api={api} onBooking={onBooking} revision={notificationRevision}/> : <EmptyState title="No notifications" description="Sign in to view booking and payment updates."/>)}
    {page === 'Favorites' && (api ? <Favorites api={api} onGround={onGround}/> : <EmptyState title="No favorites" description="Sign in to save grounds."/>)}
    {page === 'Reviews' && (api ? <Reviews api={api}/> : <EmptyState title="No reviews" description="Sign in to review your matches."/>)}
    {page === 'Coupons' && <View style={s.card}><Text style={s.title}>Sample offer: DEMO10</Text><Text style={s.body}>Illustrative only. Cannot be applied to checkout.</Text></View>}
    {page === 'Referrals' && <View style={s.card}><Text style={s.title}>Invite your cricket friends</Text><Text style={s.body}>Referral codes, invitations and rewards are not enabled.</Text></View>}
    {page === 'Promotions' && <View style={s.card}><Text style={s.title}>Explore cricket weekends</Text><Text style={s.body}>Sample campaign. No active offer or discount.</Text></View>}
  </View>;
}

function Action({label, onPress, selected, disabled, secondary}: {label: string; onPress: () => void; selected?: boolean; disabled?: boolean; secondary?: boolean}) {
  return <Pressable accessibilityRole="button" accessibilityState={{selected, disabled}} disabled={disabled} onPress={onPress}
    style={[s.button, secondary && s.secondary, selected && s.selected, disabled && s.disabled]}><Text style={s.buttonText}>{label}</Text></Pressable>;
}
function Status({busy, error, retry}: {busy: boolean; error: string; retry?: () => void}) {
  return <>{busy && <ActivityIndicator accessibilityLabel="Loading" color={palette.action}/>}
    {!!error && <Text accessibilityLiveRegion="polite" style={s.error}>{error}</Text>}
    {!!error && retry && <Action label="Retry" secondary onPress={retry}/>}</>;
}
const when = (iso: string) => new Date(iso).toLocaleString('en-IN', {timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short'});

type NotificationItem = {
  id: string; title: string; body: string; created_at: string; read_at: string | null; booking_id: string;
};
type HistoryPage = {items: NotificationItem[]; unread_count: number; next_cursor: {before: string; before_id: string} | null};
function NotificationHistory({api, onBooking, revision}: {
  api: EngagementApi; onBooking?: (id?: string) => void; revision?: number;
}) {
  const [items, setItems] = useState<NotificationItem[]>();
  const [cursor, setCursor] = useState<HistoryPage['next_cursor']>(null);
  const [unread, setUnread] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const load = useCallback(async (next?: NonNullable<HistoryPage['next_cursor']>) => {
    setBusy(true);
    setError('');
    try {
      const query = next ? '?' + new URLSearchParams(next).toString() : '';
      const page = await api<HistoryPage>('/notifications' + query);
      setItems(current => next ? [...(current ?? []), ...page.items] : page.items);
      setCursor(page.next_cursor);
      setUnread(page.unread_count);
    } catch {
      setError('Unable to load notifications.');
    } finally {
      setBusy(false);
    }
  }, [api]);
  useEffect(() => { void load(); }, [load, revision]);

  async function read(item?: NotificationItem) {
    setBusy(true);
    setError('');
    try {
      if (item) {
        if (!item.read_at) await api('/notifications/' + encodeURIComponent(item.id) + '/read', 'PATCH');
        onBooking?.(item.booking_id);
      } else {
        await api('/notifications/read-all', 'POST');
        await load();
      }
    } catch {
      setError('Unable to mark notifications as read.');
    } finally {
      setBusy(false);
    }
  }

  return <View style={s.card}>
    <View style={s.row}>
      <Text style={s.title} accessibilityLiveRegion="polite">{unread} unread</Text>
      <Action label="Mark all as read" disabled={busy || unread === 0} onPress={() => void read()} />
    </View>
    <Status busy={busy} error={error} retry={() => void load()}/>
    {items?.length === 0 && <EmptyState title="No notifications yet" description="Booking and payment updates will appear here."/>}
    {items?.map(item => <Pressable key={item.id} accessibilityRole="button" disabled={busy}
      style={s.item} onPress={() => void read(item)}>
      <Text style={s.title}>{item.title}{!item.read_at ? ' · Unread' : ''}</Text>
      <Text style={s.body}>{item.body}</Text>
      <Text style={s.body}>{when(item.created_at)}</Text>
    </Pressable>)}
    {cursor && <Action label="Load more" secondary disabled={busy} onPress={() => void load(cursor)}/>}
  </View>;
}

// ---------- Favorites ----------
type Favourite = {groundId: string; name: string; createdAt: string};
function Favorites({api, onGround}: {api: EngagementApi; onGround?: (id: string) => void}) {
  const [items, setItems] = useState<Favourite[]>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    setBusy(true); setError('');
    try { setItems(await api<Favourite[]>('/favourites')); } catch (e) { setError(friendlyError(e, 'load')); } finally { setBusy(false); }
  }, [api]);
  useEffect(() => { void load(); }, [load]);
  async function remove(id: string) {
    setBusy(true); setError('');
    try { await api('/favourites/' + encodeURIComponent(id), 'DELETE'); setItems(old => old?.filter(f => f.groundId !== id)); }
    catch (e) { setError(friendlyError(e, 'favourite')); } finally { setBusy(false); }
  }
  return <View style={s.card}>
    <Status busy={busy} error={error} retry={load}/>
    {items?.length === 0 && <EmptyState title="No favorites yet" description="Open a ground and tap “Save to favourites”."/>}
    {items?.map(f => <View key={f.groundId} style={s.item}>
      <Text style={s.title}>{f.name}</Text>
      <View style={s.wrap}>
        {onGround && <Action label="Open ground" onPress={() => onGround(f.groundId)}/>}
        <Action label="Remove" secondary disabled={busy} onPress={() => void remove(f.groundId)}/>
      </View>
    </View>)}
  </View>;
}

// ---------- Reviews ----------
type Review = {id: string; rating: number; body: string; hidden: boolean; response: {body: string} | null};
type Reviewable = {bookingId: string; groundId: string; groundName: string; playedAt: string; review: Review | null};
function Reviews({api}: {api: EngagementApi}) {
  const appName = useAppName();
  const [items, setItems] = useState<Reviewable[]>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<string>();
  const [rating, setRating] = useState(0);
  const [text, setText] = useState('');
  const load = useCallback(async () => {
    setBusy(true); setError('');
    try { setItems(await api<Reviewable[]>('/reviews/reviewable')); } catch (e) { setError(friendlyError(e, 'load')); } finally { setBusy(false); }
  }, [api]);
  useEffect(() => { void load(); }, [load]);
  function edit(item: Reviewable) { setEditing(item.bookingId); setRating(item.review?.rating ?? 0); setText(item.review?.body ?? ''); setError(''); }
  async function save(bookingId: string) {
    const problem = validateReview(rating, text);
    if (problem) { setError(problem); return; }
    setBusy(true); setError('');
    try {
      const review = await api<Review>('/bookings/' + encodeURIComponent(bookingId) + '/review', 'PUT', {rating, body: text.trim()});
      setItems(old => old?.map(i => i.bookingId === bookingId ? {...i, review} : i)); setEditing(undefined);
    } catch (e) { setError(friendlyError(e, 'review')); } finally { setBusy(false); }
  }
  return <View style={s.card}>
    <Text style={s.body}>You can review a ground after your match has been played. Reviews are public and show your first name and initial.</Text>
    <Status busy={busy} error={error} retry={editing ? undefined : load}/>
    {items?.length === 0 && <EmptyState title="Nothing to review yet" description="Matches you have played in the last year appear here."/>}
    {items?.map(item => <View key={item.bookingId} style={s.item}>
      <Text style={s.title}>{item.groundName}</Text>
      <Text style={s.muted}>Played {when(item.playedAt)}</Text>
      {editing === item.bookingId ? <>
        <View style={s.wrap}>{[1,2,3,4,5].map(n => <Action key={n} label={n + ' star' + (n === 1 ? '' : 's')} selected={rating === n} onPress={() => setRating(n)}/>)}</View>
        <TextInput accessibilityLabel="Review text" multiline maxLength={500} value={text} onChangeText={setText} style={s.input} placeholder="What was the ground like?"/>
        <View style={s.wrap}><Action label="Post review" disabled={busy} onPress={() => void save(item.bookingId)}/><Action label="Cancel" secondary onPress={() => setEditing(undefined)}/></View>
      </> : item.review ? <>
        <Text style={s.body}>{'★'.repeat(item.review.rating)}{'☆'.repeat(5 - item.review.rating)} · {item.review.body}</Text>
        {item.review.hidden ? <Text style={s.muted}>Hidden by {appName} support. It is not shown to other players.</Text>
          : <Action label="Edit review" secondary disabled={busy} onPress={() => edit(item)}/>}
        {item.review.response && <Text style={s.muted}>Ground owner: {item.review.response.body}</Text>}
      </> : <Action label="Write a review" disabled={busy} onPress={() => edit(item)}/>}
    </View>)}
  </View>;
}

// ---------- Support ----------
type Message = {id: string; kind: 'CUSTOMER' | 'REPLY' | 'OWNER'; body: string; author: string; mine: boolean; createdAt: string};
type Request = {id: string; ref: string; topic: SupportTopic; subject: string; status: string; updatedAt: string; resolution: string | null;
  canReply: boolean; ground: {id: string; name: string} | null; thread?: Message[]};
type BookingChoice = {id: string; booking_reference: string; ground_name: string; start: string};
function Support({api}: {api: EngagementApi}) {
  const appName = useAppName();
  const [items, setItems] = useState<Request[]>();
  const [open, setOpen] = useState<Request>();
  const [creating, setCreating] = useState(false);
  const [bookings, setBookings] = useState<BookingChoice[]>([]);
  const [topic, setTopic] = useState<SupportTopic>();
  const [bookingId, setBookingId] = useState<string>();
  const [subject, setSubject] = useState('');
  const [body, setBody] = useState('');
  const [reply, setReply] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const run = async (action: 'request' | 'reply' | 'load', fn: () => Promise<void>) => {
    setBusy(true); setError('');
    try { await fn(); } catch (e) { setError(friendlyError(e, action)); } finally { setBusy(false); }
  };
  const load = useCallback(() => run('load', async () => setItems(await api<Request[]>('/support/requests'))), [api]);
  useEffect(() => { void load(); }, [load]);
  function startNew() {
    setCreating(true); setTopic(undefined); setBookingId(undefined); setSubject(''); setBody(''); setError('');
    void run('load', async () => {
      const lists = await Promise.all(['COMPLETED', 'UPCOMING'].map(state =>
        api<{items: BookingChoice[]}>('/demo/bookings/history?' + new URLSearchParams({state}).toString())));
      setBookings(lists.flatMap(l => l.items).slice(0, 20));
    });
  }
  function submit() {
    const problem = validateRequest(topic, subject, body, bookingId);
    if (problem) { setError(problem); return; }
    void run('request', async () => {
      const created = await api<Request>('/support/requests', 'POST', {topic, subject: subject.trim(), body: body.trim(), booking_id: bookingId ?? null});
      setCreating(false); setOpen(created); setItems(old => [created, ...(old ?? [])]);
    });
  }
  function show(id: string) { void run('load', async () => setOpen(await api<Request>('/support/requests/' + encodeURIComponent(id)))); }
  function send() {
    if (!open || !reply.trim()) return;
    void run('reply', async () => {
      const updated = await api<Request>('/support/requests/' + encodeURIComponent(open.id) + '/messages', 'POST', {body: reply.trim()});
      setOpen(updated); setReply(''); setItems(old => old?.map(i => i.id === updated.id ? updated : i));
    });
  }
  const needsBooking = !!supportTopics.find(t => t.topic === topic)?.needsBooking;
  if (open) return <View style={s.card}>
    <Text style={s.title}>{open.subject}</Text>
    <Text style={s.muted}>{open.ref} · {requestStatusLabel(open.status)}{open.ground ? ' · ' + open.ground.name : ''}</Text>
    {open.resolution && <Text style={s.body}>Resolution: {open.resolution}</Text>}
    {open.thread?.map(m => <View key={m.id} style={[s.message, m.mine && s.mine]}>
      <Text style={s.muted}>{m.mine ? 'You' : m.author} · {when(m.createdAt)}</Text><Text style={s.body}>{m.body}</Text>
    </View>)}
    <Status busy={busy} error={error}/>
    {open.canReply ? <>
      <TextInput accessibilityLabel="Your reply" multiline maxLength={4000} value={reply} onChangeText={setReply} style={s.input}/>
      <Action label="Send" disabled={busy || !reply.trim()} onPress={send}/>
    </> : <Text style={s.muted}>This request is closed. Open a new one if you still need help.</Text>}
    <Action label="Back to my requests" secondary onPress={() => { setOpen(undefined); setError(''); }}/>
  </View>;
  if (creating) return <View style={s.card}>
    <Text style={s.title}>New request</Text>
    <Text style={s.body}>What is this about?</Text>
    <View style={s.wrap}>{supportTopics.map(t => <Action key={t.topic} label={t.label} selected={topic === t.topic} onPress={() => { setTopic(t.topic); if (!t.needsBooking) setBookingId(undefined); }}/>)}</View>
    {needsBooking && <>
      <Text style={s.body}>Which booking?</Text>
      {bookings.length === 0 && !busy && <Text style={s.muted}>No bookings found. Choose “Something else” instead.</Text>}
      {bookings.map(b => <Action key={b.id} label={`${b.booking_reference} · ${b.ground_name}`} selected={bookingId === b.id} onPress={() => setBookingId(b.id)}/>)}
    </>}
    <TextInput accessibilityLabel="Subject" maxLength={120} value={subject} onChangeText={setSubject} style={s.line} placeholder="Subject"/>
    <TextInput accessibilityLabel="Describe the issue" multiline maxLength={4000} value={body} onChangeText={setBody} style={s.input} placeholder="Describe the issue"/>
    {topic === 'PAYMENT' && <Text style={s.muted}>Our team reviews payment queries. Any refund follows the booking's cancellation policy.</Text>}
    <Status busy={busy} error={error}/>
    <View style={s.wrap}><Action label="Send request" disabled={busy} onPress={submit}/><Action label="Cancel" secondary onPress={() => { setCreating(false); setError(''); }}/></View>
  </View>;
  return <View style={s.card}>
    <Text style={s.title}>How can we help?</Text>
    <Action label="New request" disabled={busy} onPress={startNew}/>
    <Status busy={busy} error={error} retry={load}/>
    {items?.length === 0 && <EmptyState title="No requests" description={`Requests you send to ${appName} support appear here.`}/>}
    {items?.map(r => <Pressable key={r.id} accessibilityRole="button" onPress={() => show(r.id)} style={s.item}>
      <Text style={s.title}>{r.subject}</Text>
      <Text style={s.muted}>{r.ref} · {requestStatusLabel(r.status)} · {when(r.updatedAt)}</Text>
    </Pressable>)}
  </View>;
}

const s=themed(() => StyleSheet.create({group:{gap:12},heading:{fontSize:24,fontWeight:'700',color:palette.ink},notice:{backgroundColor:palette.accent,color:palette.onAccent,padding:12,borderRadius:10},card:{backgroundColor:palette.surface,padding:16,borderRadius:16,gap:12},title:{fontSize:18,fontWeight:'700',color:palette.ink},body:{color:palette.ink,fontSize:16,lineHeight:23,flexShrink:1},muted:{color:palette.ink,opacity:0.75,fontSize:14,lineHeight:20},row:{flexDirection:'row',justifyContent:'space-between',alignItems:'center',gap:8},wrap:{flexDirection:'row',flexWrap:'wrap',gap:8},item:{gap:8,paddingVertical:8,borderTopWidth:1,borderTopColor:palette.border},message:{gap:4,padding:10,borderRadius:10,borderWidth:1,borderColor:palette.border},mine:{alignSelf:'flex-end',maxWidth:'90%'},button:{minHeight:48,justifyContent:'center',padding:12,borderRadius:10,backgroundColor:palette.primary},secondary:{backgroundColor:palette.navy},selected:{backgroundColor:palette.navy,borderWidth:2,borderColor:palette.action},disabled:{opacity:0.5},buttonText:{color:palette.onPrimary,fontWeight:'600'},input:{borderWidth:1,borderColor:palette.border,borderRadius:10,padding:12,minHeight:90,color:palette.ink,textAlignVertical:'top'},line:{borderWidth:1,borderColor:palette.border,borderRadius:10,padding:12,minHeight:48,color:palette.ink},error:{color:palette.danger}}));
