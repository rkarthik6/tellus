import { useEffect } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Box, Card, CardContent, LinearProgress, Stack, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { BarList, ColumnChart, dayLabel } from '../../components/charts';
import { DateRangeFields } from '../../components/DateRangeFields';
import { PageHeader } from '../../components/PageHeader';
import { StatTile } from '../../components/StatTile';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { BOOKING_STATUSES } from '../../types/admin';
import { formatCount, humanize, sideLabel } from '../../utils/format';

export const formatRate = (r: number | null | undefined) => (r === null || r === undefined ? '—' : `${(r * 100).toFixed(1)}%`);
const hourLabel = (h: number) => `${h % 12 || 12} ${h < 12 ? 'am' : 'pm'}`;
const entries = (o: Record<string, number>, label: (k: string) => string = humanize) =>
  Object.entries(o)
    .sort(([, a], [, b]) => b - a)
    .map(([key, value]) => ({ key, label: label(key), value }));

/** ADM-010. Bookings created in a date range (India time), with breakdowns of the paid ones. */
export function BookingAnalyticsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));

  const q = useQuery({
    queryKey: ['admin', 'analytics', 'bookings', { from, to }],
    queryFn: () => adminData.bookingAnalytics(token, { from, to }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (q.error) handleApiError(q.error);
  }, [q.error, handleApiError]);
  const a = q.data;

  return (
    <>
      <PageHeader
        title="Booking analytics"
        screenId="ADM-010"
        description={
          a
            ? `Bookings created ${dayLabel(a.from)} – ${dayLabel(a.to)} (India time). “Paid” means paid for at some point, including bookings later cancelled.`
            : 'Bookings created in the chosen period (India time).'
        }
      />
      <Card sx={{ mb: 3 }}>
        <Stack direction="row" spacing={2} useFlexGap sx={{ p: 2, flexWrap: 'wrap', alignItems: 'center' }}>
          <DateRangeFields from={from} to={to} onChange={(c) => update(c)} fromLabel="Created from" toLabel="Created to" />
          <Typography variant="body2" color="text.secondary">
            Defaults to the last 30 days. At most 366 days.
          </Typography>
        </Stack>
        {q.isFetching && <LinearProgress aria-label="Loading booking analytics" />}
      </Card>
      {q.isError && <Alert severity="error" sx={{ mb: 2 }}>{errorMessage(q.error)}</Alert>}

      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', lg: 'repeat(4, 1fr)' }, mb: 3 }}>
        <StatTile label="Bookings created" loading={q.isPending} value={a && formatCount(a.totals.created)} hint={a && `${formatCount(a.totals.expired)} expired unpaid`} />
        <StatTile label="Paid" loading={q.isPending} value={a && formatCount(a.totals.paid)} />
        <StatTile label="Payment rate" loading={q.isPending} value={a && formatRate(a.totals.paymentRate)} hint="Paid ÷ created" />
        <StatTile label="Cancellation rate" loading={q.isPending} value={a && formatRate(a.totals.cancellationRate)} hint={a && `${formatCount(a.totals.cancelled)} cancelled ÷ paid`} />
      </Box>

      {a && (
        <Stack spacing={2}>
          <Card>
            <CardContent>
              <Typography variant="h3" sx={{ mb: 2 }}>
                Bookings created per day
              </Typography>
              <ColumnChart
                columns={a.daily.map((d) => ({ key: d.date, label: dayLabel(d.date), value: d.created }))}
                caption="Bookings created per day"
                labelHeader="Date"
                valueHeader="Bookings created"
              />
            </CardContent>
          </Card>

          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', lg: '2fr 1fr' } }}>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  Paid bookings by match start time
                </Typography>
                <ColumnChart
                  columns={a.byStartHour.map((h) => ({ key: String(h.hour), label: hourLabel(h.hour), value: h.count }))}
                  caption="Paid bookings by match start hour, India time"
                  labelHeader="Start hour"
                  valueHeader="Paid bookings"
                  height={140}
                />
              </CardContent>
            </Card>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  How far ahead people book
                </Typography>
                <BarList label="Paid bookings by days between booking and match" rows={a.leadTime.map((l) => ({ key: l.bucket, label: l.bucket, value: l.count }))} />
              </CardContent>
            </Card>
          </Box>

          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', md: 'repeat(2, 1fr)', lg: 'repeat(4, 1fr)' } }}>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  By status
                </Typography>
                <BarList label="Bookings created by current status" rows={BOOKING_STATUSES.map((s) => ({ key: s, label: humanize(s), value: a.byStatus[s] ?? 0 }))} />
              </CardContent>
            </Card>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  By format
                </Typography>
                <BarList label="Paid bookings by match format" rows={entries(a.byFormat, (k) => k)} />
              </CardContent>
            </Card>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  By ball type
                </Typography>
                <BarList label="Paid bookings by ball type" rows={entries(a.byBallType)} />
              </CardContent>
            </Card>
            <Card>
              <CardContent>
                <Typography variant="h3" sx={{ mb: 2 }}>
                  By side
                </Typography>
                <BarList label="Paid bookings by side booked" rows={entries(a.bySide, (k) => (k === 'UNKNOWN' ? 'Unknown' : sideLabel(k)))} />
                <Typography variant="caption" color="text.secondary" component="p" sx={{ mt: 1 }}>
                  New bookings are full ground only since 3 Dec 2026.
                </Typography>
              </CardContent>
            </Card>
          </Box>

          <Card>
            <CardContent sx={{ pb: 0 }}>
              <Typography variant="h3">Top grounds</Typography>
              <Typography variant="body2" color="text.secondary">
                Up to 10 grounds with the most paid bookings in this period.
              </Typography>
            </CardContent>
            <TableContainer>
              <Table size="small" aria-label="Top grounds by paid bookings">
                <TableHead>
                  <TableRow>
                    <TableCell>Ground</TableCell>
                    <TableCell>City</TableCell>
                    <TableCell align="right">Created</TableCell>
                    <TableCell align="right">Paid</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {a.byGround.map((g) => (
                    <TableRow key={g.id ?? g.name}>
                      <TableCell>{g.name}</TableCell>
                      <TableCell>{g.city ?? '—'}</TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatCount(g.created)}</TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatCount(g.paid)}</TableCell>
                    </TableRow>
                  ))}
                  {a.byGround.length === 0 && (
                    <TableRow>
                      <TableCell colSpan={4}>
                        <Typography color="text.secondary" sx={{ py: 2, textAlign: 'center' }}>
                          No bookings in this period.
                        </Typography>
                      </TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </TableContainer>
          </Card>
        </Stack>
      )}
    </>
  );
}
