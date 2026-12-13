import {useCallback, useEffect, useState} from 'react';
import {Pressable, StyleSheet, View} from 'react-native';
import {EmptyState, palette, Text, TextInput, themed} from './ui';
import {friendlyError, requestStatusLabel} from './engagementUi';

type Api = <T>(path: string, method?: string, body?: object) => Promise<T>;
type Review = {id: string; rating: number; body: string; author: string; groundId: string | null; response: {body: string} | null};
type Complaint = {id: string; ref: string; subject: string; status: string; customer: string; ground: {name: string} | null;
  thread: {id: string; kind: string; body: string; author: string}[]};

/** Owner replies to reviews (CR-020) and to ground complaints customers opened in the app (CR-022). */
export default function OwnerFeedback({api}: {api: Api}) {
  const [reviews, setReviews] = useState<Review[]>();
  const [complaints, setComplaints] = useState<Complaint[]>();
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    setError('');
    try {
      const [r, c] = await Promise.all([api<{items: Review[]}>('/owner/reviews'), api<{items: Complaint[]}>('/owner/complaints?view=OPEN')]);
      setReviews(r.items); setComplaints(c.items);
    } catch (e) { setError(friendlyError(e, 'load')); }
  }, [api]);
  useEffect(() => { void load(); }, [load]);
  const draft = (key: string) => drafts[key] ?? '';
  async function send(key: string, path: string, method: string) {
    const body = draft(key).trim();
    if (body.length < 2) { setError('Write at least 2 characters.'); return; }
    setBusy(true); setError('');
    try { await api(path, method, {body}); setDrafts(d => ({...d, [key]: ''})); await load(); }
    catch (e) { setError(friendlyError(e, 'reply')); } finally { setBusy(false); }
  }
  const box = (key: string, label: string, path: string, method: string) => <>
    <TextInput accessibilityLabel={label} multiline maxLength={500} value={draft(key)} onChangeText={v => setDrafts(d => ({...d, [key]: v}))} style={s.input}/>
    <Pressable accessibilityRole="button" accessibilityState={{disabled: busy}} disabled={busy} onPress={() => void send(key, path, method)} style={s.button}>
      <Text style={s.buttonText}>{label}</Text></Pressable>
  </>;
  return <View style={s.card}>
    <Text style={s.heading}>Reviews and complaints</Text>
    {!!error && <Text accessibilityLiveRegion="polite" style={s.error}>{error}</Text>}
    {reviews?.length === 0 && complaints?.length === 0 && <EmptyState title="Nothing to answer" description="Player reviews and complaints about your grounds appear here."/>}
    {reviews?.map(r => <View key={r.id} style={s.item}>
      <Text style={s.label}>{'★'.repeat(r.rating)}{'☆'.repeat(5 - r.rating)} · {r.author}</Text>
      <Text style={s.label}>{r.body}</Text>
      {r.response && <Text style={s.muted}>Your response: {r.response.body}</Text>}
      {box('r' + r.id, r.response ? 'Update response' : 'Respond publicly', '/owner/reviews/' + r.id + '/response', 'PUT')}
    </View>)}
    {complaints?.map(c => <View key={c.id} style={s.item}>
      <Text style={s.label}>{c.subject} · {c.ground?.name}</Text>
      <Text style={s.muted}>{c.ref} · {requestStatusLabel(c.status)} · {c.customer}</Text>
      {c.thread.map(m => <Text key={m.id} style={s.muted}>{m.author}: {m.body}</Text>)}
      {box('c' + c.id, 'Reply to player', '/owner/complaints/' + c.id + '/messages', 'POST')}
    </View>)}
  </View>;
}
const s = themed(() => StyleSheet.create({card:{backgroundColor:palette.surface,padding:16,borderRadius:16,gap:12},heading:{fontSize:18,fontWeight:'700',color:palette.ink},label:{color:palette.ink,fontSize:16,lineHeight:22},muted:{color:palette.ink,opacity:0.75,fontSize:14},item:{gap:8,paddingTop:8,borderTopWidth:1,borderTopColor:palette.border},input:{borderWidth:1,borderColor:palette.border,borderRadius:10,padding:12,minHeight:70,color:palette.ink,textAlignVertical:'top'},button:{minHeight:48,justifyContent:'center',padding:12,borderRadius:10,backgroundColor:palette.primary},buttonText:{color:palette.onPrimary,fontWeight:'600'},error:{color:palette.danger}}));
