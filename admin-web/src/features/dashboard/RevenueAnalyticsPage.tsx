import { useEffect } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Box, Card, CardContent, LinearProgress, Stack, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ColumnChart, dayLabel } from '../../components/charts';
import { DateRangeFields } from '../../components/DateRangeFields';
import { PageHeader } from '../../components/PageHeader';
import { StatTile } from '../../components/StatTile';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { formatCount, formatMoney } from '../../utils/format';

/** ADM-011. Booking value and refunds over a date range. Needs finance:view. Test mode only: no real money moves. */
export function RevenueAnalyticsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));

  const q = useQuery({
    queryKey: ['admin', 'analytics', 'revenue', { from, to }],
    queryFn: () => adminData.revenueAnalytics(token, { from, to }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (q.error) handleApiError(q.error);
  }, [q.error, handleApiError]);
  const r = q.data;

  return (
    <>
      <PageHeader
        title="Revenue analytics"
        screenId="ADM-011"
        description={r ? `${dayLabel(r.from)} – ${dayLabel(r.to)} (India time). ${r.basis}` : 'Booking value and refunds in the chosen period.'}
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Payments run in Razorpay test mode. These figures are booking values, not settled funds.
      </Alert>
      <Card sx={{ mb: 3 }}>
        <Stack direction="row" spacing={2} useFlexGap sx={{ p: 2, flexWrap: 'wrap', alignItems: 'center' }}>
          <DateRangeFields from={from} to={to} onChange={(c) => update(c)} />
          <Typography variant="body2" color="text.secondary">
            Defaults to the last 30 days. At most 366 days.
          </Typography>
        </Stack>
        {q.isFetching && <LinearProgress aria-label="Loading revenue analytics" />}
      </Card>
      {q.isError && <Alert severity="error" sx={{ mb: 2 }}>{errorMessage(q.error)}</Alert>}

      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', lg: 'repeat(4, 1fr)' }, mb: 3 }}>
        <StatTile label="Booked" loading={q.isPending} value={r && formatMoney(r.totals.bookedMinor)} hint={r && `${formatCount(r.totals.paidBookings)} paid bookings`} />
        <StatTile label="Refunded" loading={q.isPending} value={r && formatMoney(r.totals.refundedMinor)} />
        <StatTile label="Net" loading={q.isPending} value={r && formatMoney(r.totals.netMinor)} hint="Booked − refunded" />
        <StatTile label="Average booking" loading={q.isPending} value={r && formatMoney(r.totals.averageBookingMinor)} />
      </Box>

      {r && (
        <Stack spacing={2}>
          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', lg: '2fr 1fr' } }}>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  Booked per day
                </Typography>
                <ColumnChart
                  columns={r.daily.map((d) => ({ key: d.date, label: dayLabel(d.date), value: d.bookedMinor }))}
                  caption="Booking value per day"
                  labelHeader="Date"
                  valueHeader="Booked"
                  format={formatMoney}
                />
              </CardContent>
            </Card>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  Refunded per day
                </Typography>
                <ColumnChart
                  columns={r.daily.map((d) => ({ key: d.date, label: dayLabel(d.date), value: d.refundedMinor }))}
                  caption="Refunds per day"
                  labelHeader="Date"
                  valueHeader="Refunded"
                  format={formatMoney}
                />
              </CardContent>
            </Card>
          </Box>

          <Card>
            <CardContent sx={{ pb: 0 }}>
              <Typography variant="h3">Top grounds by booking value</Typography>
            </CardContent>
            <TableContainer>
              <Table size="small" aria-label="Top grounds by booking value">
                <TableHead>
                  <TableRow>
                    <TableCell>Ground</TableCell>
                    <TableCell>City</TableCell>
                    <TableCell align="right">Paid bookings</TableCell>
                    <TableCell align="right">Booked</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {r.byGround.map((g) => (
                    <TableRow key={g.id ?? g.name}>
                      <TableCell>{g.name}</TableCell>
                      <TableCell>{g.city ?? '—'}</TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatCount(g.bookings)}</TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(g.bookedMinor)}</TableCell>
                    </TableRow>
                  ))}
                  {r.byGround.length === 0 && (
                    <TableRow>
                      <TableCell colSpan={4}>
                        <Typography color="text.secondary" sx={{ py: 2, textAlign: 'center' }}>
                          No paid bookings in this period.
                        </Typography>
                      </TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </TableContainer>
          </Card>

          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)' } }}>
            <StatTile label="Captured at the provider, all time" value={formatMoney(r.provider.capturedMinor)} hint="Not dated yet, so not limited to this period" />
            <StatTile label="Refunded at the provider, all time" value={formatMoney(r.provider.refundedMinor)} hint="Not dated yet, so not limited to this period" />
          </Box>
        </Stack>
      )}
    </>
  );
}
