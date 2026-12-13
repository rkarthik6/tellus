import type { ReactNode } from 'react';
import { Box, Chip, Stack, Typography } from '@mui/material';

export function PageHeader({ title, screenId, description, actions }: { title: string; screenId?: string; description?: ReactNode; actions?: ReactNode }) {
  return (
    <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2} sx={{ mb: 3, alignItems: { sm: 'flex-start' }, justifyContent: 'space-between' }}>
      <Box>
        <Stack direction="row" spacing={1} sx={{ alignItems: 'center', flexWrap: 'wrap' }}>
          <Typography variant="h1">{title}</Typography>
          {screenId && <Chip label={screenId} size="small" variant="outlined" sx={{ fontFamily: 'monospace' }} />}
        </Stack>
        {description && (
          <Typography color="text.secondary" sx={{ mt: 0.5, maxWidth: 720 }}>
            {description}
          </Typography>
        )}
      </Box>
      {actions && <Stack direction="row" spacing={1}>{actions}</Stack>}
    </Stack>
  );
}
