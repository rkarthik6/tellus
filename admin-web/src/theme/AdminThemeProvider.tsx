import { createContext, useContext, useMemo, useState, type ReactNode } from 'react';
import { CssBaseline, ThemeProvider } from '@mui/material';
import { adminPalettes, createAdminTheme, type AdminPalette } from './theme';

const storageKey = 'pitchgo-admin-color-theme';

function savedPalette(): AdminPalette {
  try {
    const value = localStorage.getItem(storageKey);
    if (value && Object.hasOwn(adminPalettes, value)) return value as AdminPalette;
  } catch {
    // The picker works for the current session even when storage is unavailable.
  }
  return 'forest';
}

const ColorThemeContext = createContext<{ palette: AdminPalette; selectPalette: (palette: AdminPalette) => void } | null>(null);

export function AdminThemeProvider({ children }: { children: ReactNode }) {
  const [palette, setPalette] = useState(savedPalette);
  const theme = useMemo(() => createAdminTheme(palette), [palette]);
  const value = useMemo(() => ({
    palette,
    selectPalette(next: AdminPalette) {
      setPalette(next);
      try {
        localStorage.setItem(storageKey, next);
      } catch {
        // Storage is optional.
      }
    },
  }), [palette]);

  return (
    <ColorThemeContext.Provider value={value}>
      <ThemeProvider theme={theme}>
        <CssBaseline />
        {children}
      </ThemeProvider>
    </ColorThemeContext.Provider>
  );
}

export function useAdminColorTheme() {
  const value = useContext(ColorThemeContext);
  if (!value) throw new Error('Color theme controls need AdminThemeProvider');
  return value;
}
