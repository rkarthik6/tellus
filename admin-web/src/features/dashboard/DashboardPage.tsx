import { useEffect } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Alert, Box, Button, Card, CardContent, Stack, Typography } from '@mui/material';
import Refresh from '@mui/icons-material/Refresh';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ColumnChart, dayLabel } from '../../components/charts';
import { PageHeader } from '../../components/PageHeader';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { BOOKING_STATUSES } from '../../types/admin';
import { formatCount, formatDateTime, formatMoney } from '../../utils/format';

/** ADM-009. Platform overview. Money tiles appear only for admins with finance:view (decided by the server). */
export function DashboardPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const metrics = useQuery({ queryKey: ['admin', 'dashboard'], queryFn: () => adminData.dashboard(token), refetchInterval: 60_000 });
  useEffect(() => {
    if (metrics.error) handleApiError(metrics.error);
  }, [metrics.error, handleApiError]);

  const m = metrics.data;
  const loading = metrics.isPending;

  return (
    <>
      <PageHeader
        title="Dashboard"
        screenId="ADM-009"
        description={m ? `Live figures from the pitchGo database. Updated ${formatDateTime(m.generatedAt)}.` : 'Live figures from the pitchGo database.'}
        actions={
          <Button startIcon={<Refresh />} variant="outlined" onClick={() => void metrics.refetch()} disabled={metrics.isFetching}>
            Refresh
          </Button>
        }
      />
      {metrics.isError && <Alert severity="error" sx={{ mb: 2 }}>{errorMessage(metrics.error)}</Alert>}

      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', lg: 'repeat(4, 1fr)' }, mb: 3 }}>
        <StatTile label="Customers" loading={loading} value={m && formatCount(m.customers.total)} hint={m && `${formatCount(m.customers.newLast7Days)} joined in the last 7 days`} />
        <StatTile label="Bookings created today" loading={loading} value={m && formatCount(m.bookings.today)} hint="India time" />
        <StatTile label="Upcoming confirmed bookings" loading={loading} value={m && formatCount(m.bookings.upcoming)} />
        <StatTile label="Grounds" loading={loading} value={m && formatCount(m.venues.grounds)} hint={m && `${formatCount(m.venues.organizations)} organizations`} />
      </Box>

      {m?.money && (
        <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(3, 1fr)' }, mb: 3 }}>
          <StatTile label="Confirmed booking value" value={formatMoney(m.money.confirmedBookingMinor)} hint="Confirmed and completed bookings" />
          <StatTile label="Payments captured" value={formatMoney(m.money.capturedMinor)} hint="Razorpay test mode — no real funds" />
          <StatTile label="Refunded" value={formatMoney(m.money.refundedMinor)} />
        </Box>
      )}

      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', lg: '2fr 1fr' } }}>
        <Card>
          <CardContent>
            <Typography variant="h3" sx={{ mb: 2 }}>
              Bookings created per day, last 14 days
            </Typography>
            {m ? (
              <ColumnChart
                columns={m.bookings.last14Days.map((d) => ({ key: d.date, label: dayLabel(d.date), value: d.count }))}
                caption="Bookings created per day, last 14 days"
                labelHeader="Date"
                valueHeader="Bookings"
              />
            ) : (
              <Box sx={{ height: 180 }} />
            )}
          </CardContent>
        </Card>
        <Card>
          <CardContent>
            <Typography variant="h3" sx={{ mb: 2 }}>
              All bookings by status
            </Typography>
            <Stack spacing={1.25}>
              {BOOKING_STATUSES.map((s) => (
                <Stack key={s} direction="row" sx={{ justifyContent: 'space-between', alignItems: 'center' }}>
                  <StatusChip status={s} />
                  <Typography sx={{ fontVariantNumeric: 'tabular-nums' }}>{m ? formatCount(m.bookings.byStatus[s] ?? 0) : '—'}</Typography>
                </Stack>
              ))}
            </Stack>
          </CardContent>
        </Card>
      </Box>
    </>
  );
}
