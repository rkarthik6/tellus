import type { ReactNode } from 'react';
import { Card, CardContent, Skeleton, Typography } from '@mui/material';

export function StatTile({ label, value, hint, loading }: { label: string; value: ReactNode; hint?: ReactNode; loading?: boolean }) {
  return (
    <Card>
      <CardContent>
        <Typography variant="body2" color="text.secondary">
          {label}
        </Typography>
        <Typography component="p" sx={{ fontSize: 28, fontWeight: 600, mt: 0.5, fontVariantNumeric: 'tabular-nums' }}>
          {loading ? <Skeleton width={80} /> : value}
        </Typography>
        {hint && (
          <Typography variant="caption" color="text.secondary">
            {hint}
          </Typography>
        )}
      </CardContent>
    </Card>
  );
}
