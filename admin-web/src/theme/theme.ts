import { createTheme } from '@mui/material/styles';

/** Shares the brand palette with the mobile app (mobile/src/ui.tsx). */
export const brand = {
  primary: '#064534',
  action: '#087F5B',
  navy: '#102A43',
  background: '#EDF4EE',
  surface: '#FFFFFF',
  accent: '#F5D88B',
  ink: '#14372B',
  muted: '#355145',
  border: '#AAC8B5',
  danger: '#A12626',
} as const;

export const SIDEBAR_WIDTH = 280;


export const adminPalettes = {
  forest: { label: 'Forest', primary: brand.primary, secondary: brand.action, background: '#F4F8F5', ink: brand.ink, muted: brand.muted, divider: '#D5E4DA' },
  ocean: { label: 'Ocean', primary: '#174D78', secondary: '#176D8A', background: '#F2F7FC', ink: '#183249', muted: '#465D72', divider: '#D5E3EF' },
  iris: { label: 'Iris', primary: '#58409C', secondary: '#754FAE', background: '#F7F4FC', ink: '#322650', muted: '#605476', divider: '#E2DAF0' },
  ember: { label: 'Ember', primary: '#883B15', secondary: '#965019', background: '#FBF5ED', ink: '#402B1E', muted: '#695143', divider: '#EDDDCA' },
  rose: { label: 'Rose', primary: '#8B3155', secondary: '#A33F65', background: '#FBF3F6', ink: '#452437', muted: '#704F61', divider: '#EEDAE3' },
} as const;

export type AdminPalette = keyof typeof adminPalettes;

export function createAdminTheme(palette: AdminPalette) {
  const colors = adminPalettes[palette];
  return createTheme({
    palette: {
      primary: { main: colors.primary, contrastText: '#FFFFFF' },
      secondary: { main: colors.secondary },
      error: { main: brand.danger },
      background: { default: colors.background, paper: brand.surface },
      text: { primary: colors.ink, secondary: colors.muted },
      divider: colors.divider,
    },
    shape: { borderRadius: 10 },
    typography: {
      fontFamily: '"Inter", "Segoe UI", system-ui, -apple-system, Roboto, sans-serif',
      h1: { fontSize: '1.75rem', fontWeight: 700 },
      h2: { fontSize: '1.375rem', fontWeight: 700 },
      h3: { fontSize: '1.125rem', fontWeight: 600 },
      button: { textTransform: 'none', fontWeight: 600 },
    },
    components: {
      MuiCssBaseline: {
        styleOverrides: { body: { '--admin-accent': colors.primary, '--admin-tint': colors.background } },
      },
      MuiButton: { defaultProps: { disableElevation: true } },
      MuiListItemButton: {
        styleOverrides: {
          root: {
            '@media (prefers-reduced-motion: no-preference)': {
              transition: 'background-color 140ms ease, color 140ms ease',
            },
          },
        },
      },
      MuiPaper: { styleOverrides: { root: { backgroundImage: 'none' } } },
      MuiCard: {
        defaultProps: { variant: 'outlined' },
        styleOverrides: {
          root: {
            minWidth: 0,
            '@media (prefers-reduced-motion: no-preference)': {
              transition: 'border-color 180ms ease, background-color 180ms ease, box-shadow 180ms ease',
            },
            '@media (hover: hover)': {
              '&:hover': { borderColor: colors.primary, boxShadow: '0 3px 14px rgba(16, 42, 67, .06)' },
            },
          },
        },
      },
      MuiTextField: { defaultProps: { fullWidth: true } },
    },
  });
}

export const theme = createAdminTheme('forest');
