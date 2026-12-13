import {SafeAreaProvider, SafeAreaView} from 'react-native-safe-area-context';
import {useCallback, useEffect, useState} from 'react';
import * as Crypto from 'expo-crypto';
import * as SecureStore from 'expo-secure-store';
import {ActivityIndicator, Image, Modal, Pressable, ScrollView, StyleSheet, View} from 'react-native';

import {palette, EmptyState, Text, TextInput, themed} from './ui';

type Api = <T>(path: string, method?: string, body?: object) => Promise<T>;
type Cities = {cities: string[]; selected_city: string};
type Dashboard = {
  city: string;
  banners: {id: string; title: string; subtitle: string; ball_type: 'LEATHER' | 'TENNIS'}[];
  featured_grounds: {id: string; name: string; area: string; city: string; price_minor: number; sample_open_slots: number}[];
  services: {id: string; title: string}[];
};


const rupees = new Intl.NumberFormat('en-IN', {style: 'currency', currency: 'INR', maximumFractionDigits: 2});

export default function Home({api, userId, onGrounds, onGround, onPartner, onNotifications}: {api: Api; userId: string; onGrounds: () => void; onGround: (id: string) => void; onPartner: () => void; onNotifications: () => void}) {
  const [data, setData] = useState<Dashboard | null>(null);
  const [cities, setCities] = useState<string[]>([]);
  const [picker, setPicker] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(true);

  const load = useCallback(async (isCurrent: () => boolean) => {
    setBusy(true);
    setError('');
    try {
      const settings = await api<Cities>('/cities');
      const digest = await Crypto.digestStringAsync(Crypto.CryptoDigestAlgorithm.SHA256, userId);
      const cached = await SecureStore.getItemAsync('pitchgo.city.' + digest).catch(() => null);
      const city = cached && settings.cities.includes(cached) ? cached : settings.selected_city;
      if (!isCurrent()) return;
      if (city !== settings.selected_city) {
        await api('/users/me/selected-city', 'PATCH', {city});
      }
      const dashboard = await api<Dashboard>('/home');
      if (isCurrent()) {
        setCities(settings.cities);
        setData(dashboard);
      }
    } catch {
      if (isCurrent()) setError('Unable to load the dashboard.');
    } finally {
      if (isCurrent()) setBusy(false);
    }
  }, [api, userId]);

  useEffect(() => {
    let active = true;
    void load(() => active);
    return () => { active = false; };
  }, [load]);

  async function choose(city: string) {
    setPicker(false);
    setBusy(true);
    setError('');
    try {
      await api('/users/me/selected-city', 'PATCH', {city});
      const digest = await Crypto.digestStringAsync(Crypto.CryptoDigestAlgorithm.SHA256, userId);
      await SecureStore.setItemAsync('pitchgo.city.' + digest, city).catch(() => {
        setError('City updated. This device could not save the preference.');
      });
      setData(await api<Dashboard>('/home'));
    } catch {
      setError('Unable to complete the city update.');
    } finally {
      setBusy(false);
    }
  }


  return (
    <View style={styles.group}>
      <View style={styles.row}>
        <Pressable accessibilityRole="button" disabled={busy || !cities.length} onPress={() => setPicker(true)}>
          <Text style={styles.label}>Selected city</Text>
          <Text style={styles.heading}>{data?.city ?? 'Select city'} ▾</Text>
        </Pressable>
        <Pressable accessibilityRole="button" onPress={onNotifications}>
          <Text style={styles.link}>Notifications</Text>
        </Pressable>
      </View>
      <Modal transparent visible={picker} animationType="fade" onRequestClose={() => setPicker(false)}>
        <SafeAreaProvider><SafeAreaView style={styles.overlay}>
          <View style={styles.sheet}>
            <Text accessibilityRole="header" style={styles.heading}>Select city</Text>
            {cities.map(city => (
              <Pressable key={city} accessibilityRole="button"
                accessibilityState={{selected: city === data?.city}} style={styles.card}
                onPress={() => void choose(city)}>
                <Text style={styles.link}>{city}{city === data?.city ? ' ✓' : ''}</Text>
              </Pressable>
            ))}
            <Pressable accessibilityRole="button" onPress={() => setPicker(false)}>
              <Text style={styles.link}>Cancel</Text>
            </Pressable>
          </View>
        </SafeAreaView></SafeAreaProvider>
      </Modal>
      {busy && <ActivityIndicator accessibilityLabel="Loading dashboard" color={palette.action} />}
      {!!error && <>
        <Text accessibilityLiveRegion="polite" style={styles.label}>{error}</Text>
        <Pressable accessibilityRole="button" disabled={busy} onPress={() => void load(() => true)}>
          <Text style={styles.link}>Retry dashboard</Text>
        </Pressable>
      </>}
      {data && <>
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.carousel}>
          {data.banners.map(banner => (
            <Pressable key={banner.id} accessibilityRole="button" onPress={onGrounds}
              style={[styles.banner, banner.ball_type === 'TENNIS' && styles.tennis]}>
              <Text style={styles.accent}>{banner.ball_type === 'LEATHER' ? 'Leather-ball cricket' : 'Tennis-ball cricket'}</Text>
              <Image source={require('../assets/pitch.png')} style={styles.bannerImage} accessibilityLabel="Illustrative cricket pitch"/><Text style={styles.bannerTitle}>{banner.title}</Text>
              <Text style={styles.onBanner}>{banner.subtitle}</Text>
            </Pressable>
          ))}
        </ScrollView>
        <Pressable accessibilityRole="button" style={[styles.card,styles.partner]} onPress={onPartner}>
          <Text style={styles.heading}>List your cricket ground</Text>
          <Text style={styles.link}>Owner onboarding →</Text>
        </Pressable>
        <View style={styles.row}>
          <Text accessibilityRole="header" style={styles.heading}>Featured grounds</Text>
          <Pressable accessibilityRole="button" onPress={onGrounds}><Text style={styles.link}>View all →</Text></Pressable>
        </View>
        <Text style={styles.label}>Development sample grounds and availability</Text>
        {!data.featured_grounds.length&&<EmptyState title="No featured grounds" description="Explore other grounds or change your city."/>}
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.carousel}>
          {data.featured_grounds.map(ground => (
            <Pressable key={ground.id} accessibilityRole="button" style={[styles.card, styles.ground]} onPress={() => onGround(ground.id)}>
              <Image source={require('../assets/field.png')} style={styles.groundImage} accessibilityLabel="Illustrative cricket field"/><Text style={styles.heading}>{ground.name}</Text>
              <Text style={styles.label}>{ground.area}, {ground.city}</Text>
              <Text style={styles.link}>{rupees.format(ground.price_minor / 100)}</Text>
              <Text style={ground.sample_open_slots?styles.link:styles.label}>{ground.sample_open_slots} sample slots available</Text>
            </Pressable>
          ))}
        </ScrollView>
        <Text accessibilityRole="header" style={styles.heading}>More cricket services</Text>
        {data.services.map(service => (
          <View key={service.id} style={[styles.card, styles.service]}>
            <Text style={styles.onBanner}>{service.title}</Text>
            <Text style={styles.accent}>Coming soon</Text>
          </View>
        ))}
      </>}
    </View>
  );
}

const styles = themed(() => StyleSheet.create({
  bannerImage:{width:'100%',height:82,borderRadius:10,resizeMode:'cover'},groundImage:{width:'100%',height:95,borderRadius:10,resizeMode:'cover'},partner:{borderWidth:1,borderColor:palette.accent,backgroundColor:palette.surface},service:{backgroundColor:palette.primary},group: {gap: 14},
  row: {flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8},
  heading: {fontSize: 19, fontWeight: '700', color: palette.ink},
  label: {fontSize: 14, color: palette.muted},
  link: {color: palette.action, fontWeight: '700', paddingVertical: 12},
  carousel: {gap: 12},
  card: {backgroundColor: palette.surface, borderRadius: 15, padding: 15, gap: 6},
  ground: {width: 224},
  banner: {backgroundColor: palette.primary, width: 265, borderRadius: 19, gap: 8, padding: 20},
  tennis: {backgroundColor: palette.navy},
  bannerTitle: {color: palette.onPrimary, fontSize: 25, fontWeight: '800'},
  onBanner: {color: palette.onPrimary, fontSize: 15},
  accent: {color: palette.accent, fontSize: 13, fontWeight: '700'},
  overlay: {flex: 1, backgroundColor: '#0007', justifyContent: 'center', padding: 24},
  sheet: {backgroundColor: palette.background, borderRadius: 20, padding: 20, gap: 9, maxWidth: 480, width: '100%', alignSelf: 'center'},
}));
