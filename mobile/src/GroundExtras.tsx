import {useEffect, useState} from 'react';
import {Pressable, StyleSheet, View} from 'react-native';
import {palette, Text, themed} from './ui';
import {friendlyError, ratingLabel, type Rating} from './engagementUi';

type Api = <T>(path: string, method?: string, body?: object) => Promise<T>;
type Review = {id: string; rating: number; body: string; author: string; createdAt: string; response: {body: string} | null};

/** Rating, favourite toggle and latest reviews on the ground details screen (CR-020). */
export default function GroundExtras({api, id, rating}: {api: Api; id: string; rating: Rating}) {
  const [saved, setSaved] = useState<boolean>();
  const [reviews, setReviews] = useState<Review[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  useEffect(() => {
    let active = true;
    void api<{groundId: string}[]>('/favourites').then(list => { if (active) setSaved(list.some(f => f.groundId === id)); }).catch(() => {});
    void api<{items: Review[]}>('/grounds/' + encodeURIComponent(id) + '/reviews?limit=3').then(page => { if (active) setReviews(page.items); }).catch(() => {});
    return () => { active = false; };
  }, [api, id]);
  async function toggle() {
    setBusy(true); setError('');
    try {
      await api('/favourites/' + encodeURIComponent(id), saved ? 'DELETE' : 'PUT');
      setSaved(!saved);
    } catch (e) { setError(friendlyError(e, 'favourite')); } finally { setBusy(false); }
  }
  return <View style={s.group}>
    <Text style={s.label}>{ratingLabel(rating)}</Text>
    {saved !== undefined && <Pressable accessibilityRole="button" accessibilityState={{selected: saved, disabled: busy}} disabled={busy}
      onPress={() => void toggle()} style={[s.chip, saved && s.selected]}>
      <Text style={s.label}>{saved ? '★ Saved to favourites' : '☆ Save to favourites'}</Text>
    </Pressable>}
    {!!error && <Text accessibilityLiveRegion="polite" style={s.error}>{error}</Text>}
    {reviews.map(r => <View key={r.id} style={s.card}>
      <Text style={s.label}>{'★'.repeat(r.rating)}{'☆'.repeat(5 - r.rating)} · {r.author}</Text>
      <Text style={s.label}>{r.body}</Text>
      {r.response && <Text style={s.muted}>Ground owner: {r.response.body}</Text>}
    </View>)}
  </View>;
}
const s = themed(() => StyleSheet.create({group:{gap:8},label:{color:palette.ink,fontSize:16,lineHeight:22},muted:{color:palette.ink,opacity:0.75,fontSize:14},chip:{alignSelf:'flex-start',minHeight:44,justifyContent:'center',paddingHorizontal:14,borderRadius:22,borderWidth:1,borderColor:palette.border},selected:{backgroundColor:palette.selected},card:{gap:4,padding:12,borderRadius:12,backgroundColor:palette.surface},error:{color:palette.danger}}));
