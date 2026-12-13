import { useEffect } from 'react';
import { Link as RouterLink } from 'react-router';
import { useQuery } from '@tanstack/react-query';
import { Alert, Box, Button, Card, CardContent, Chip, Skeleton, Stack, Typography } from '@mui/material';
import Refresh from '@mui/icons-material/Refresh';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import type { PendingAction, PendingActionKey } from '../../types/admin';
import { formatCount, formatDateTime } from '../../utils/format';

/** Where each item is worked on. Some of these screens are still planned. */
const TARGETS: Record<PendingActionKey, { to: string; action: string }> = {
  ownerApplications: { to: '/owners/applications', action: 'Review applications' },
  awaitingCompletion: { to: '/bookings/completed', action: 'Open completed bookings' },
  lapsedHolds: { to: '/bookings/expired-holds', action: 'Open expired holds' },
  refundsAwaitingProvider: { to: '/finance/refunds', action: 'Open refunds' },
  deletionRequests: { to: '/users/deletion-requests', action: 'Open deletion requests' },
  securityEvents: { to: '/security/incidents', action: 'Open security incidents' },
  adminLockouts: { to: '/security/login-attempts', action: 'Open login attempts' },
};

const SEVERITY: Record<PendingAction['severity'], { label: string; color: 'error' | 'warning' | 'default' }> = {
  HIGH: { label: 'High priority', color: 'error' },
  MEDIUM: { label: 'Medium priority', color: 'warning' },
  LOW: { label: 'Low priority', color: 'default' },
};
const ORDER = { HIGH: 0, MEDIUM: 1, LOW: 2 };

/** ADM-012. Counts of work waiting for someone. The server includes only items the admin has permission for. */
export function PendingActionsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const q = useQuery({ queryKey: ['admin', 'pending-actions'], queryFn: () => adminData.pendingActions(token), refetchInterval: 60_000 });
  useEffect(() => {
    if (q.error) handleApiError(q.error);
  }, [q.error, handleApiError]);

  const items = [...(q.data?.items ?? [])].sort((a, b) => Number(b.count > 0) - Number(a.count > 0) || ORDER[a.severity] - ORDER[b.severity]);
  const waiting = items.filter((i) => i.count > 0).length;

  return (
    <>
      <PageHeader
        title="Pending actions"
        screenId="ADM-012"
        description={
          q.data
            ? `${waiting ? `${waiting} of ${items.length}` : 'None of the'} queues you can see have work waiting. Updated ${formatDateTime(q.data.generatedAt)}.`
            : 'Work waiting for an admin, limited to what your role can see.'
        }
        actions={
          <Button startIcon={<Refresh />} variant="outlined" onClick={() => void q.refetch()} disabled={q.isFetching}>
            Refresh
          </Button>
        }
      />
      {q.isError && <Alert severity="error">{errorMessage(q.error)}</Alert>}
      {q.isPending && <Skeleton variant="rounded" height={240} />}
      {q.isSuccess && items.length === 0 && <Alert severity="info">Your role has no queues to watch here.</Alert>}

      <Stack component="ul" aria-label="Pending actions" spacing={1.5} sx={{ listStyle: 'none', p: 0, m: 0 }}>
        {items.map((i) => {
          const target = TARGETS[i.key];
          const sev = SEVERITY[i.severity];
          return (
            <Card component="li" key={i.key} variant="outlined" sx={{ opacity: i.count ? 1 : 0.75 }}>
              <CardContent sx={{ display: 'flex', gap: 2, alignItems: 'center', flexWrap: 'wrap', '&:last-child': { pb: 2 } }}>
                <Typography component="p" sx={{ fontSize: 28, fontWeight: 600, minWidth: 56, textAlign: 'right', fontVariantNumeric: 'tabular-nums' }}>
                  {formatCount(i.count)}
                </Typography>
                <Box sx={{ flex: 1, minWidth: 220 }}>
                  <Typography sx={{ fontWeight: 500 }}>{i.label}</Typography>
                  <Chip size="small" label={i.count ? sev.label : 'Nothing waiting'} color={i.count ? sev.color : 'default'} variant="outlined" sx={{ mt: 0.5 }} />
                </Box>
                {target && (
                  <Button component={RouterLink} to={target.to} variant={i.count ? 'contained' : 'text'} size="small">
                    {target.action}
                  </Button>
                )}
              </CardContent>
            </Card>
          );
        })}
      </Stack>
    </>
  );
}
