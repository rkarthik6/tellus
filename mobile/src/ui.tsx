import {useSafeAreaInsets} from 'react-native-safe-area-context';
import {useAppName} from './branding';
import {
  Pressable, StyleSheet, Text as RNText, TextInput as RNTextInput, View,
  type TextInputProps, type TextProps,
} from 'react-native';

type Palette = {
  primary: string; onPrimary: string;   // header, hero cards
  action: string; onAction: string;     // primary CTA
  link: string;                         // action-coloured text (links, prices) on background/surface
  accent: string; onAccent: string;     // highlights, notices, app name in the header
  navy: string;                         // dark secondary buttons (text: onPrimary)
  background: string; surface: string;  // canvas, cards
  ink: string; muted: string; border: string;
  chip: string; selected: string;       // secondary buttons / chips, selected chip
  danger: string;
};

export type ThemeName = 'gold' | 'midnight' | 'obsidian' | 'forest' | 'royal';

export const themes: Record<ThemeName, {label: string; palette: Palette}> = {
  // Default. Bright gold is for fills (buttons, header highlights); text on light cards uses the darker `link` gold.
  gold: {label: 'Golden Pavilion', palette: {
    primary: '#1F1A12', onPrimary: '#FFFFFF', action: '#F5A524', onAction: '#1F1A12', link: '#8A6100',
    accent: '#F5A524', onAccent: '#1F1A12', navy: '#3A3226',
    background: '#FBF8F1', surface: '#FFFFFF', ink: '#1F1A12', muted: '#5F5546', border: '#E6DCC8',
    chip: '#F3ECDD', selected: '#FCE7B2', danger: '#B42318',
  }},
  midnight: {label: 'Midnight Pavilion', palette: {
    primary: '#1A1F25', onPrimary: '#F4F5F7', action: '#F5A524', onAction: '#14171B', link: '#F5A524',
    accent: '#F5A524', onAccent: '#14171B', navy: '#2A3038',
    background: '#0F1216', surface: '#1A1F25', ink: '#F1F3F5', muted: '#A3ACB6', border: '#323A44',
    chip: '#242A31', selected: '#4A3810', danger: '#FF7A7A',
  }},
  obsidian: {label: 'Dark Obsidian', palette: {
    primary: '#17211B', onPrimary: '#EEF5EF', action: '#B8F34A', onAction: '#0C120E', link: '#B8F34A',
    accent: '#B8F34A', onAccent: '#0C120E', navy: '#24332A',
    background: '#0C120E', surface: '#161E19', ink: '#EEF5EF', muted: '#9DB0A3', border: '#2B3B30',
    chip: '#1F2A23', selected: '#344D18', danger: '#FF7A7A',
  }},
  forest: {label: 'Light Forest', palette: {
    primary: '#0F3D2E', onPrimary: '#FFFFFF', action: '#0F5A3F', onAction: '#FFFFFF', link: '#0F5A3F',
    accent: '#C6F04A', onAccent: '#0F3D2E', navy: '#102A43',
    background: '#F1F5F1', surface: '#FFFFFF', ink: '#14372B', muted: '#4A6357', border: '#C5D6CB',
    chip: '#E3EDE6', selected: '#D4F39A', danger: '#B42318',
  }},
  royal: {label: 'Royal Turf', palette: {
    primary: '#0F2942', onPrimary: '#FFFFFF', action: '#10B981', onAction: '#0B131E', link: '#10B981',
    accent: '#10B981', onAccent: '#0B131E', navy: '#0F2942',
    background: '#F8FAFC', surface: '#FFFFFF', ink: '#0B131E', muted: '#475569', border: '#CBD5E1',
    chip: '#EEF2F6', selected: '#C7F2E0', danger: '#E11D48',
  }},
};
export const themeNames = Object.keys(themes) as ThemeName[];
export const defaultTheme: ThemeName = 'gold';

// One mutable palette object: inline `palette.x` reads always see the active theme.
export const palette: Palette = {...themes[defaultTheme].palette};
let themeVersion = 0;
export function applyTheme(name: ThemeName) {
  Object.assign(palette, themes[name].palette);
  themeVersion++;
}
// Lazy style sheet that is rebuilt after a theme change; callers re-render via App's theme state.
export function themed<T extends object>(make: () => T): T {
  let built = -1;
  let cache = {} as T;
  return new Proxy({} as T, {
    get(_, key) {
      if (built !== themeVersion) { cache = make(); built = themeVersion; }
      return (cache as any)[key];
    },
  });
}

// Theme-aware defaults so unstyled text and inputs stay readable on dark themes.
export function Text(props: TextProps) {
  return <RNText {...props} style={[{color: palette.ink}, props.style]} />;
}
export function TextInput(props: TextInputProps) {
  return <RNTextInput placeholderTextColor={palette.muted} selectionColor={palette.accent} {...props}
    style={[{color: palette.ink, backgroundColor: palette.surface}, props.style]} />;
}

export const customerTabs = ['Home', 'Grounds', 'Bookings', 'Profile'] as const;
type CustomerTab = typeof customerTabs[number];
export type Destination = CustomerTab | 'Partner' | 'Cricket';

export function Header({title, back}: {title: string; back?: () => void}) {
  const {top} = useSafeAreaInsets();
  const appName = useAppName();
  return (
    <View style={[styles.header, {paddingTop: 16 + top}]}>
      {back && (
        <Pressable accessibilityRole="button" accessibilityLabel="Back" onPress={back} style={styles.back}>
          <Text style={styles.backText}>‹ Back</Text>
        </Pressable>
      )}
      <Text style={styles.brand}>{appName}</Text>
      <Text accessibilityRole="header" style={styles.onPrimary}>{title}</Text>
    </View>
  );
}

export function Navigation({active, onSelect, disabled = false}: {
  active: Destination;
  disabled?: boolean;
  onSelect: (tab: CustomerTab) => void;
}) {
  return (
    <View style={styles.nav} accessibilityRole="tablist">
      {customerTabs.map(tab => {
        const selected = active === tab;
        return (
          <Pressable key={tab} accessibilityRole="tab" accessibilityState={{selected, disabled}} disabled={disabled}
            onPress={() => onSelect(tab)} style={[styles.tab, selected && styles.active, disabled && styles.navDisabled]}>
            <Text style={[styles.label, selected && styles.activeLabel]}>{tab}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

export function EmptyState({title, description}: {title: string; description: string}) {
  return (
    <View style={styles.empty}>
      <Text accessibilityRole="header" style={styles.emptyTitle}>{title}</Text>
      <Text style={styles.description}>{description}</Text>
    </View>
  );
}

const styles = themed(() => StyleSheet.create({
  header: {backgroundColor: palette.primary, padding: 16, gap: 4, borderBottomWidth: 1, borderColor: palette.border},
  brand: {color: palette.accent, fontSize: 26, fontWeight: '800'},
  onPrimary: {color: palette.onPrimary, fontWeight: '600'},
  backText: {color: palette.accent, fontWeight: '700'},
  back: {minHeight: 44, paddingHorizontal: 6, justifyContent: 'center', alignSelf: 'flex-start'},
  nav: {flexDirection: 'row', backgroundColor: palette.surface, padding: 8, gap: 4, borderTopWidth: 1, borderColor: palette.border},
  tab: {flex: 1, minHeight: 48, justifyContent: 'center', alignItems: 'center', borderRadius: 14},
  active: {backgroundColor: palette.action},
  activeLabel: {color: palette.onAction},
  navDisabled: {opacity: 0.6},
  label: {color: palette.muted, fontSize: 12, fontWeight: '600', textAlign: 'center', flexShrink: 1},
  empty: {backgroundColor: palette.surface, borderRadius: 18, padding: 24, gap: 8, alignItems: 'center'},
  emptyTitle: {color: palette.ink, fontSize: 18, fontWeight: '700', textAlign: 'center'},
  description: {color: palette.muted, textAlign: 'center', lineHeight: 21},
}));
