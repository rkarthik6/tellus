import {calendarDays, dateError, dayLabel, weekOf, remaining} from './bookingUi';
import {indiaToday} from './discovery';
import {historyState, visibleHistory, adjustment, quoteValid, canChange} from './historyUi';
import {EmptyState, palette, Text, TextInput, themed} from './ui';
import {useCallback, useEffect, useRef, useState} from 'react';
import * as Crypto from 'expo-crypto';
import {ActivityIndicator, Pressable, StyleSheet, View} from 'react-native';

type Api = <T>(path: string, method?: string, body?: object) => Promise<T>;
type Selection = {
  ground_id: string; match_date: string; area: string; ball: string;
  format: string; session_id: string; side: 'TEAM_A' | 'TEAM_B' | 'FULL'; team_name: string;
};
type Booking = {
  id: string; revision: number; booking_reference: string | null; ground_name: string;
  status: 'CONFIRMED' | 'COMPLETED' | 'CANCELLED' | 'PAYMENT_FAILED'; city: string;
  start: string; end: string; total_minor: number; selection: Selection;
  transactions: Transaction[];
};
type Transaction = {id: string; kind: 'PAYMENT' | 'REFUND'; amount_minor: number; booking_reference?: string; created_at?: number};
type Slot = {id: string; start: string; end: string; team_a: boolean; team_b: boolean; full_ground: boolean};
type Offer = {id: string; difference_minor: number; total_minor: number; expires_at: number};
const base = '/demo/bookings';
const tabs = ['Upcoming', 'Completed', 'Cancelled', 'Refunds', 'Transactions'] as const;
const sides = {TEAM_A: 'Team A', TEAM_B: 'Team B', FULL: 'Full ground'};
const money = new Intl.NumberFormat('en-IN', {style: 'currency', currency: 'INR'});
const rupees = (amount: number) => money.format(amount / 100);

function Action({label, onPress, disabled = false}: {label: string; onPress: () => void; disabled?: boolean}) {
  return <Pressable accessibilityRole="button" disabled={disabled} accessibilityState={{disabled}}
    onPress={onPress} style={[styles.action, disabled && styles.disabled]}>
    <Text style={styles.label}>{label}</Text>
  </Pressable>;
}

export default function Bookings({api,onBusy,notification}: {api: Api;onBusy:(value:boolean)=>void;notification?: {bookingId?: string}}) {
  const [tab, setTab] = useState<typeof tabs[number]>('Upcoming');
  const [query, setQuery] = useState('');
  const [search, setSearch] = useState('');
  const [records, setRecords] = useState<Booking[]>([]);
  const [transactions, setTransactions] = useState<Transaction[]>([]);
  const [detail, setDetail] = useState<Booking | null>(null);
  const [replacement, setReplacement] = useState<Booking | null>(null);
  const [ground, setGround] = useState('');
  const [day, setDay] = useState('');
  const [week, setWeek] = useState(0);
  const [now, setNow] = useState(Date.now());
  const [cancelTarget, setCancelTarget] = useState<Booking|null>(null);
  useEffect(()=>{const timer=setInterval(()=>setNow(Date.now()),1000);return ()=>clearInterval(timer);},[]);
  const today=indiaToday();
  const chooseDay=(value:string)=>{setDay(value);setSlots([]);setOffer(null);};
  const [slots, setSlots] = useState<Slot[]>([]);
  const [offer, setOffer] = useState<Offer | null>(null);
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const pending = useRef(false);
  const requestIds = useRef(new Map<string, string>());

  function key(operation: string) {
    const existing = requestIds.current.get(operation);
    if (existing) return existing;
    const created = Crypto.randomUUID();
    requestIds.current.set(operation, created);
    return created;
  }

  const load = useCallback(async (active: () => boolean) => {
    setLoading(true);
    setError('');
    try {
      if (tab === 'Refunds' || tab === 'Transactions') {
        const result = await api<{items: Transaction[]}>(base + '/' + tab.toLowerCase());
        if (active()) setTransactions(result.items);
      } else {
        const result = await api<{items: Booking[]}>(base + '/history?' + new URLSearchParams({
          state: historyState(tab), q: search,
        }).toString());
        if (active()) setRecords(visibleHistory(result.items,tab));
      }
    } catch {
      if (active()) setError('Unable to load demo bookings. Check that the simulator is enabled.');
    } finally {
      if (active()) setLoading(false);
    }
  }, [api, search, tab]);

  useEffect(() => {
    let active = true;
    void load(() => active);
    return () => { active = false; };
  }, [load, attempt]);


  const handledNotification = useRef<typeof notification>(undefined);
  const latestApi = useRef(api);
  latestApi.current = api;
  useEffect(() => {
    if (!notification || handledNotification.current === notification) return;
    handledNotification.current = notification;
    const id = notification.bookingId;
    setDetail(null);
    setReplacement(null);
    setCancelTarget(null);
    if (!id) return;
    let active = true;
    void latestApi.current<Booking>(base + '/history/' + encodeURIComponent(id))
      .then(record => { if (active) setDetail(record); })
      .catch(() => { if (active) setError('This booking is unavailable.'); });
    return () => { active = false; };
  }, [notification]);
  async function run(operation: () => Promise<void>) {
    if (pending.current) return;
    pending.current = true;
    onBusy(true);
    setBusy(true);
    setError('');
    try {
      await operation();
    } catch {
      setError('The demo request failed. Refresh to check current booking or slot status.');
    } finally {
      pending.current = false;
      onBusy(false);
      setBusy(false);
    }
  }

  function closeMove() {
    setReplacement(null);
    setSlots([]);
    setOffer(null);
  }

  async function startMove(record: Booking) {
    // B1: reschedule stays on the booked ground (each ground is its own organisation on the server).
    setGround(record.selection.ground_id);
    setDay(dateError(record.selection.match_date)?indiaToday():record.selection.match_date);
    setWeek(weekOf(record.selection.match_date,indiaToday()));
    setReplacement(record);
    setSlots([]);
    setOffer(null);
  }

  async function findSlots(record: Booking) {
    setOffer(null); setSlots([]);
    const invalid=dateError(day); if(invalid){setError(invalid);return;}
    const data = await api<{sessions: Slot[]}>('/grounds/' + encodeURIComponent(ground) + '/availability?' + new URLSearchParams({
      match_date: day, area: 'pitch-1', ball: record.selection.ball, format: record.selection.format,
    }).toString());
    const flag = {TEAM_A: 'team_a', TEAM_B: 'team_b', FULL: 'full_ground'} as const;
    setSlots(data.sessions.filter(slot => slot.id !== record.selection.session_id && slot[flag[record.selection.side]]));
    if (!data.sessions.some(slot => slot.id !== record.selection.session_id && slot[flag[record.selection.side]])) {
      setError('No matching replacement sessions for this date.');
    }
  }

  function confirmCancel(record: Booking) {
    setCancelTarget(record);
  }
  async function cancel(record:Booking){
    await api(base + '/' + record.id + '/cancel','POST',{
      expected_revision:record.revision,request_id:key('cancel:'+record.id+':'+record.revision),
    });
    setCancelTarget(null);setDetail(null);setTab('Cancelled');setAttempt(v=>v+1);
  }

  return <View style={styles.group}>
    <Text accessibilityRole="header" style={styles.title}>My bookings</Text>
    <Text>Development bookings and simulated transactions</Text>
    <View style={styles.row}>{tabs.map(value => (
      <Action key={value} label={value} disabled={busy || value === tab} onPress={() => {
        setDetail(null); setCancelTarget(null); closeMove(); setTab(value); setRecords([]); setTransactions([]);
      }} />
    ))}</View>
    {cancelTarget ? <View style={styles.card}>
      <Text accessibilityRole="header" style={styles.title}>Cancel booking?</Text>
      <Text>{cancelTarget.ground_name} · {cancelTarget.booking_reference}</Text>
      <Text>Expected refund: {rupees(cancelTarget.total_minor)}</Text>
      <Text>Razorpay test-mode payments are refunded to the test payment method (no real money). Simulated payments move no funds. The server confirms the cancellation and the refund amount.</Text>
      <Action label="Confirm cancellation" disabled={busy} onPress={()=>run(()=>cancel(cancelTarget))}/>
      <Action label="Keep booking" disabled={busy} onPress={()=>setCancelTarget(null)}/>
    </View> : replacement ? <View style={styles.card}>
      <Text style={styles.title}>Reschedule booking</Text>
      <Text>Select a new date and session at {replacement.ground_name}.</Text>
      <Text>Retained: {sides[replacement.selection.side]} · {replacement.selection.ball} · {replacement.selection.format}</Text>
      <View style={styles.row}><Action label="Previous week" disabled={busy||week===0} onPress={()=>setWeek(v=>Math.max(0,v-7))}/><Action label="Next week" disabled={busy||week>=84} onPress={()=>setWeek(v=>v+7)}/></View>
      <View style={styles.row}>{calendarDays(today,week).map(d=><Action key={d} label={dayLabel(d)+(day===d?' ✓':'')} disabled={busy} onPress={()=>chooseDay(d)}/>)}</View>
      <TextInput accessibilityLabel="Replacement date" placeholder="YYYY-MM-DD" maxLength={10}
        editable={!busy} value={day} style={styles.input} onChangeText={chooseDay} />
      {!!dateError(day,today) && <Text accessibilityLiveRegion="polite" style={{color:palette.muted}}>{dateError(day,today)}</Text>}
      <Action label="Find replacement sessions" disabled={busy || !!dateError(day,today) || !ground}
        onPress={() => run(() => findSlots(replacement))} />
      <View style={styles.row}>{slots.map(slot => <Action key={slot.id} label={slot.start + ' – ' + slot.end}
        disabled={busy} onPress={() => run(async () => {
          setOffer(await api<Offer>(base + '/' + replacement.id + '/reschedule-quote', 'POST', {
            ...replacement.selection, ground_id: ground, match_date: day, area: 'pitch-1', session_id: slot.id,
          }));
        })} />)}</View>
      {offer && <>
        <Text>Original total {rupees(replacement.total_minor)}</Text>
        <Text>Replacement total {rupees(offer.total_minor)}</Text>
        <Text>{adjustment(offer.difference_minor)} · {rupees(Math.abs(offer.difference_minor))}</Text>
        <Text>Quote expires in {remaining(offer.expires_at,now)} seconds. Original booking remains if the server rejects the change.</Text>
        <Action label="Confirm simulated reschedule" disabled={busy || !quoteValid(offer.expires_at,now)} onPress={() => run(async () => {
          if(!quoteValid(offer.expires_at,Date.now())){setError('Quote expired. Select a session again.');return;}
          await api(base + '/' + replacement.id + '/reschedule', 'POST', {
            request_id: key('move:' + offer.id), quote_id: offer.id,
          });
          closeMove(); setDetail(null); setAttempt(value => value + 1);
        })} />
      </>}
      <Action label="Back to bookings" disabled={busy} onPress={closeMove} />
    </View> : detail ? <View style={styles.card}>
      <Text style={styles.title}>{detail.ground_name}</Text>
      <Text>{detail.booking_reference ?? detail.id} · {detail.status}</Text>
      <Text>{detail.selection.match_date} · {detail.start} – {detail.end} IST</Text>
      <Text>{detail.selection.team_name} · {sides[detail.selection.side]} · {detail.selection.ball} · {detail.selection.format}</Text>
      <Text>Simulated total {rupees(detail.total_minor)}</Text>
      {detail.transactions?.map(transaction => (
        <Text key={transaction.id}>{transaction.kind === 'PAYMENT' ? 'Payment' : 'Refund'} · {rupees(transaction.amount_minor)}</Text>
      ))}
      <Action label="Back to bookings" disabled={busy} onPress={() => setDetail(null)} />
    </View> : tab === 'Refunds' || tab === 'Transactions' ? <>
      {!loading && !error && !transactions.length && <EmptyState
        title={`No simulated ${tab.toLowerCase()}`} description="Simulated payments and refunds appear here." />}
      {!loading && !error && transactions.map(item => <View key={item.id} style={styles.card}>
        <Text style={styles.title}>{item.kind === 'REFUND' ? 'Simulated refund' : 'Simulated payment'}</Text>
        <Text>{rupees(item.amount_minor)} · {item.booking_reference}</Text><Text>Reference: {item.id}</Text><Text>Recorded in simulator · {item.created_at ? new Date(item.created_at*1000).toLocaleString() : "Date unavailable"}</Text>
      </View>)}
    </> : <>
      <TextInput accessibilityLabel="Search bookings" placeholder="Ground, team or booking reference"
        maxLength={100} value={query} onChangeText={setQuery} onSubmitEditing={() => setSearch(query.trim())} style={styles.input} />
      <Action label="Search bookings" disabled={busy} onPress={() => setSearch(query.trim())} />
      {!loading && !error && !records.length && <EmptyState
        title={search ? 'No matching bookings' : tab === 'Upcoming' ? 'No upcoming bookings' : 'No past bookings'}
        description={search ? 'Try a different ground, team or reference.' : 'Your simulated bookings appear here.'} />}
      {!loading && !error && records.map(record => <View key={record.id} style={styles.card}>
        <Text style={styles.title}>{record.ground_name}</Text>
        <Text>{record.booking_reference} · {record.status}</Text>
        <Text>{record.selection.match_date} · {record.start} – {record.end} IST</Text>
        <Text>{record.selection.team_name} · {sides[record.selection.side]}</Text>
        <Text>{record.city} · {record.selection.ball} · {record.selection.format}</Text>
        <Text>Simulated total {rupees(record.total_minor)}</Text>
        <Action label="View details" disabled={busy} onPress={() => run(async () =>
          setDetail(await api<Booking>(base + '/history/' + record.id)))} />
        {canChange(record.status,record.selection.match_date,record.start,now) && <View style={styles.row}>
          <Action label="Reschedule" disabled={busy} onPress={() => run(() => startMove(record))} />
          <Action label="Cancel booking" disabled={busy} onPress={() => confirmCancel(record)} />
        </View>}
      </View>)}
    </>}
    {(loading || busy) && <ActivityIndicator accessibilityLabel="Loading booking information" color={palette.action}/>}
    {!!error && <Text accessibilityLiveRegion="polite">{error}</Text>}
    <Action label="Refresh bookings" disabled={busy || loading} onPress={() => {
      setDetail(null); setCancelTarget(null); closeMove(); setAttempt(value => value + 1);
    }} />
  </View>;
}

const styles = themed(() => StyleSheet.create({
  group: {gap: 12}, row: {flexDirection: 'row', flexWrap: 'wrap', gap: 8},
  title: {fontSize: 20, fontWeight: '700', color: palette.ink},
  card: {backgroundColor: palette.surface, borderRadius: 16, padding: 16, gap: 9},
  input: {backgroundColor: palette.surface, borderColor: palette.border, borderWidth: 1, borderRadius: 10, padding: 12},
  action: {backgroundColor: palette.chip, borderRadius: 10, padding: 12, minHeight: 44, justifyContent: 'center'},
  label: {color: palette.ink, fontWeight: '600'},
  disabled: {opacity: 0.55},
}));
