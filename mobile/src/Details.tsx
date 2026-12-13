import {useEffect, useState} from 'react';
import {palette, EmptyState, Text, TextInput, themed} from './ui';
import {dateError,calendarDays,dayLabel,weekOf,sessionStarted} from './bookingUi';
import {indiaToday} from './discovery';
import Checkout, {type CheckoutSelection} from './Checkout';
import GroundExtras from './GroundExtras';
import type {Rating} from './engagementUi';
import {ActivityIndicator, Image, Pressable, StyleSheet, View} from 'react-native';

type Api = <T>(path: string, method?: string, body?: object) => Promise<T>;
type Ball = 'TENNIS' | 'LEATHER';
type Format = 'T10' | 'T20';
type Side = 'TEAM_A' | 'TEAM_B' | 'FULL';
const pictures = {
  field: require('../assets/field.png'),
  pitch: require('../assets/pitch.png'),
  pavilion: require('../assets/pavilion.png'),
};
type GalleryItem = keyof typeof pictures;
type Ground = {
  name: string; area: string; city: string; price_minor: number; description: string;
  facilities: string[]; playing_areas: {id: string; name: string}[];
  ball_types: Ball[]; formats: Format[]; gallery: GalleryItem[]; rating?: Rating;
};
type Session = {
  id: string; start: string; end: string; team_a: boolean; team_b: boolean; full_ground: boolean;
  price_minor: Record<Side, number>;
};
const labels = {TEAM_A: 'Team A', TEAM_B: 'Team B', FULL: 'Full ground'};
const galleryLabels = {field: 'Ground', pitch: 'Pitch', pavilion: 'Pavilion'};
const currency = new Intl.NumberFormat('en-IN', {style: 'currency', currency: 'INR'});
const isoDate = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
});

function Choice({label, accessibilityLabel, active = false, disabled = false, onPress}: {
  label: string; accessibilityLabel?: string; active?: boolean; disabled?: boolean; onPress: () => void;
}) {
  return <Pressable accessibilityRole="button" accessibilityLabel={accessibilityLabel} accessibilityState={{selected: active, disabled}}
    disabled={disabled} style={[styles.chip, active && styles.selected, disabled && styles.disabled]}
    onPress={onPress}><Text style={styles.label}>{label}</Text></Pressable>;
}

export type DetailsAction = {label: string; onPress: () => void} | null;

export default function Details({api, id, initialDate, initialBall, onBusy, onAction}: {
  api: Api; id: string; initialDate?: string; initialBall?: string; onBusy: (value: boolean) => void;
  /** D04: the screen pins this action above the tab bar so it is visible for any selected slot. */
  onAction?: (action: DetailsAction) => void;
}) {
  const [ground, setGround] = useState<Ground>();
  const [ball, setBall] = useState<Ball>();
  const [format, setFormat] = useState<Format>('T20');
  const [area, setArea] = useState('pitch-1');
  const [day, setDay] = useState(initialDate || isoDate.format(new Date()));
  const [image, setImage] = useState<GalleryItem>('field');
  const [slots, setSlots] = useState<Session[]>();
  const [choice, setChoice] = useState<{id: string; side: Side; price: number}>();
  const [groundError, setGroundError] = useState('');
  const [slotError, setSlotError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [refresh, setRefresh] = useState(0);
  const [checkout, setCheckout] = useState<CheckoutSelection>();
  const path = '/grounds/' + encodeURIComponent(id);
  useEffect(() => {
    onAction?.(choice && ball && !checkout ? {
      label: `Continue to demo checkout · ${currency.format(choice.price / 100)}`,
      onPress: () => setCheckout({ground_id: id, match_date: day, area, ball, format, session_id: choice.id, side: choice.side}),
    } : null);
  }, [onAction, choice, ball, checkout, id, day, area, format]);
  useEffect(() => () => onAction?.(null), [onAction]);
  const today = indiaToday();
  const [week, setWeek] = useState(() => weekOf(day, today));
  const validation = dateError(day,today);
  const validDate = !validation;

  useEffect(() => {
    let active = true;
    setGroundError('');
    setGround(undefined);
    setChoice(undefined);
    void api<Ground>(path).then(value => {
      if (!active) return;
      setGround(value);
      setImage(value.gallery[0]);
      setArea(value.playing_areas[0].id);
      setBall(value.ball_types.find(item => item === initialBall) ?? value.ball_types[0]);
    }).catch(() => { if (active) setGroundError('Unable to load ground details.'); });
    return () => { active = false; };
  }, [api, attempt, initialBall, path]);

  useEffect(() => {
    setSlots(undefined);
    setChoice(undefined);
    setSlotError('');
    if (!ground || !ball || !validDate) return;
    let active = true;
    const query = new URLSearchParams({match_date: day, area, ball, format});
    void api<{sessions: Session[]}>(path + '/availability?' + query.toString()).then(value => {
      if (active) setSlots(value.sessions);
    }).catch(() => { if (active) setSlotError('Unable to load sample slots. Check the date or retry.'); });
    return () => { active = false; };
  }, [api, area, refresh, ball, day, format, ground, path, validDate]);

  if (checkout && ground) {
    return <Checkout onBusy={onBusy} api={api} selection={checkout} groundName={ground.name} back={() => {setCheckout(undefined); setRefresh(v => v + 1);}} />;
  }

  return <View style={styles.group}>
    {groundError ? <Text accessibilityLiveRegion="polite">{groundError}</Text> : null}
    {!ground && !groundError && <ActivityIndicator accessibilityLabel="Loading ground" />}
    {ground && <>
      <Image source={pictures[image]} style={styles.image} accessibilityLabel={galleryLabels[image] + ' illustration'} />
      <View style={styles.row}>{ground.gallery.map(item => (
        <Choice key={item} label={galleryLabels[item]} active={image === item} onPress={() => setImage(item)} />
      ))}</View>
      <Text accessibilityRole="header" style={styles.title}>{ground.name}</Text>
      <Text style={styles.label}>{ground.area}, {ground.city}</Text>
      <Text style={styles.label}>{ground.description}</Text>
      <Text style={styles.label}>{currency.format(ground.price_minor / 100)} per full sample session</Text>
      <GroundExtras api={api} id={id} rating={ground.rating} />
      <Text style={styles.heading}>Facilities</Text>
      <View style={styles.row}>{ground.facilities.map(f=><View key={f} style={styles.card}><Text style={styles.label}>✓ {f}</Text></View>)}</View>
      <Text style={styles.heading}>Playing area</Text>
      <View style={styles.row}>{ground.playing_areas.map(item => (
        <Choice key={item.id} label={item.name} active={area === item.id} onPress={() => {setChoice(undefined);setArea(item.id)}} />
      ))}</View>
      <Text style={styles.heading}>Ball type</Text>
      <View style={styles.row}>{ground.ball_types.map(item => (
        <Choice key={item} label={item === 'TENNIS' ? 'Tennis ball' : 'Leather ball'} active={ball === item} onPress={() => {setChoice(undefined);setBall(item)}} />
      ))}</View>
      <Text style={styles.heading}>Match format</Text>
      <View style={styles.row}>{ground.formats.map(item => (
        <Choice key={item} label={item} active={format === item} onPress={() => {setChoice(undefined);setFormat(item)}} />
      ))}</View>
      <Text style={styles.heading}>Match date</Text>
      <View style={styles.card}><View style={styles.row}><Choice label="Previous week" disabled={week===0} onPress={()=>setWeek(w=>Math.max(0,w-7))}/><Choice label="Next week" disabled={week>=84} onPress={()=>setWeek(w=>w+7)}/></View><View style={styles.row}>{calendarDays(today,week).map(d=><Choice key={d} label={dayLabel(d)} accessibilityLabel={d} active={day===d} onPress={()=>{setChoice(undefined);setDay(d)}}/>)}</View></View>
      <TextInput accessibilityLabel="Match date in YYYY-MM-DD format" placeholder="YYYY-MM-DD"
        maxLength={10} value={day} onChangeText={v=>{setChoice(undefined);setDay(v);if(!dateError(v,today))setWeek(weekOf(v,today))}} style={styles.chip} />
      <Text accessibilityRole="header" style={styles.title}>Sample sessions</Text>
      <Text style={styles.label}>India Standard Time · Indicative pricing · Preview only</Text>
      {!validDate && <Text style={styles.label}>{validation}</Text>}
      {slotError ? <Text accessibilityLiveRegion="polite">{slotError}</Text> : null}
      {ball && validDate && !slots && !slotError && <ActivityIndicator accessibilityLabel="Loading slots" />}
      {slots?.length === 0 && <EmptyState title="No sessions" description="Choose another match date."/>}
      {slots?.map(slot => {
        // The availability API still lists today's sessions that have started; the quote API rejects them.
        const started = sessionStarted(day, slot.start);
        // Full-ground bookings only (2026-12-03).
        const sides: {side: Side; available: boolean}[] = [{side: 'FULL', available: slot.full_ground && !started}];
        return <View key={slot.id} style={styles.card}>
          <Text style={styles.heading}>{slot.start} – {slot.end}{started ? ' · Started' : ''}</Text>
          <View style={styles.row}>{sides.map(({side, available}) => (
            <Choice key={side} label={labels[side] + (available ? ' · ' + currency.format(slot.price_minor[side] / 100) : ' · Unavailable')}
              disabled={!available} active={choice?.id === slot.id && choice.side === side}
              onPress={() => setChoice({id: slot.id, side, price: slot.price_minor[side]})} />
          ))}</View>
          {/* D04: confirmation stays in the chosen card; the Continue action is pinned above the tab bar. */}
          {choice?.id === slot.id && <>
            <Text accessibilityLiveRegion="polite" style={styles.heading}>
              Selected {labels[choice.side]} · {currency.format(choice.price / 100)}
            </Text>
          </>}
        </View>;
      })}
    </>}
    {(groundError || slotError) && <Choice label="Retry" onPress={() => groundError ? setAttempt(value => value + 1) : setRefresh(value => value + 1)} />}
  </View>;
}

const styles = themed(() => StyleSheet.create({
  group: {gap: 12}, row: {flexDirection: 'row', flexWrap: 'wrap', gap: 8},
  image: {width: '100%', height: 180, borderRadius: 16},
  title: {fontSize: 23, fontWeight: '700', color: palette.ink},
  heading: {fontSize: 16, fontWeight: '700', color: palette.ink},
  label: {fontSize: 14, color: palette.muted},
  chip: {minHeight:44, justifyContent:'center', backgroundColor: palette.surface, borderWidth: 1, borderColor: palette.border, borderRadius: 10, padding: 10},
  selected: {backgroundColor: palette.selected}, disabled: {opacity: 0.55},
  card: {borderRadius: 15, backgroundColor: palette.surface, padding: 13, gap: 8},
}));
