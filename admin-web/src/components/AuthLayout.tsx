import type { ReactNode } from 'react';
import { Box, Card, CardContent, Chip, Stack, Typography } from '@mui/material';

import { SimulatedBanner } from './SimulatedBanner';
import { useAppName } from '../hooks/useAppName';

/** Centered card used by the sign-in flow (ADM-001 to ADM-004). */
export function AuthLayout({ title, subtitle, screenId, children }: { title: string; subtitle?: ReactNode; screenId: string; children: ReactNode }) {
  const appName = useAppName();
  return (
    <Box sx={{ minHeight: '100vh', display: 'flex', flexDirection: 'column', bgcolor: 'background.default' }}>
      <SimulatedBanner />
      <Box component="main" sx={{ flex: 1, display: 'grid', placeItems: 'center', p: 2 }}>
        <Box sx={{ width: '100%', maxWidth: 440 }}>
          <Stack direction="row" spacing={1.5} sx={{ alignItems: 'center', justifyContent: 'center', mb: 3 }}>
            <Box component="img" src="/favicon.svg" alt="" sx={{ width: 40, height: 40 }} />
            <Box>
              <Typography sx={{ fontWeight: 800, fontSize: '1.5rem', color: 'primary.main', lineHeight: 1 }}>{appName}</Typography>
              <Typography variant="caption" color="text.secondary">
                Admin portal
              </Typography>
            </Box>
          </Stack>
          <Card>
            <CardContent sx={{ p: { xs: 3, sm: 4 } }}>
              <Stack direction="row" spacing={1} sx={{ justifyContent: 'space-between', alignItems: 'flex-start', mb: 1 }}>
                <Typography variant="h2" component="h1">
                  {title}
                </Typography>
                <Chip label={screenId} size="small" variant="outlined" sx={{ fontFamily: 'monospace' }} />
              </Stack>
              {subtitle && (
                <Typography color="text.secondary" sx={{ mb: 3 }}>
                  {subtitle}
                </Typography>
              )}
              {children}
            </CardContent>
          </Card>
          <Typography variant="caption" color="text.secondary" sx={{ display: 'block', textAlign: 'center', mt: 3 }}>
            Authorized pitchGo staff only. Access is logged and monitored.
          </Typography>
        </Box>
      </Box>
    </Box>
  );
}
