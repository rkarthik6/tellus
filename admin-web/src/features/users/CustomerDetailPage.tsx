import { useEffect } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { useQuery } from '@tanstack/react-query';
import {
  Alert,
  Box,
  Breadcrumbs,
  Button,
  Card,
  CardContent,
  Chip,
  Link,
  Skeleton,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableContainer,
  TableHead,
  TableRow,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { ApiError, errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { Field } from '../../components/Field';
import { PageHeader } from '../../components/PageHeader';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { BOOKING_STATUSES } from '../../types/admin';
import { formatCount, formatDateTime, formatMoney, humanize } from '../../utils/format';

/** ADM-014. One customer: contact details (audited on every view), devices and recent bookings. Read-only in this slice. */
export function CustomerDetailPage() {
  const { customerId = '' } = useParams();
  const { token, admin } = useSignedInAdmin();
  const canOpenBookings = admin.permissions.includes('bookings:view');
  const canSeeTransactions = admin.permissions.includes('finance:view');
  const canSeeActivity = admin.permissions.includes('audit:view');
  const { handleApiError } = useAuth();
  const detail = useQuery({
    queryKey: ['admin', 'customer', customerId],
    queryFn: () => adminData.customer(token, customerId),
    retry: (count, e) => !(e instanceof ApiError && [403, 404, 422].includes(e.status)) && count < 2,
    // Contact details: fetch fresh each visit rather than serving a cached copy.
    gcTime: 0,
  });
  useEffect(() => {
    if (detail.error) handleApiError(detail.error);
  }, [detail.error, handleApiError]);

  const c = detail.data;
  const notFound = detail.error instanceof ApiError && (detail.error.status === 404 || detail.error.status === 422);

  return (
    <>
      <Breadcrumbs sx={{ mb: 1 }}>
        <Link component={RouterLink} to="/users" underline="hover" color="inherit">
          Customers
        </Link>
        <Typography color="text.primary">{c?.displayName ?? 'Customer'}</Typography>
      </Breadcrumbs>
      <PageHeader
        title={c?.displayName ?? 'Customer details'}
        screenId="ADM-014"
        description="Viewing this page is recorded in the audit log."
        actions={
          c && (
            <>
              <Button component={RouterLink} to={`/users/${c.id}/bookings`} variant="outlined" size="small">
                All bookings
              </Button>
              {canSeeTransactions && (
                <Button component={RouterLink} to={`/users/${c.id}/transactions`} variant="outlined" size="small">
                  Transactions
                </Button>
              )}
              {canSeeActivity && (
                <Button component={RouterLink} to={`/users/activity?customer=${c.id}`} variant="outlined" size="small">
                  Activity
                </Button>
              )}
            </>
          )
        }
      />

      {notFound && <Alert severity="warning">This customer doesn't exist, or the account belongs to an administrator.</Alert>}
      {detail.isError && !notFound && <Alert severity="error">{errorMessage(detail.error)}</Alert>}
      {detail.isPending && <Skeleton variant="rounded" height={160} />}

      {c && (
        <Stack spacing={3}>
          <Card>
            <CardContent>
              <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', md: 'repeat(4, 1fr)' } }}>
                <Field label="Status">
                  <StatusChip status={c.status} />
                </Field>
                <Field label="Email">{c.email ?? '—'}</Field>
                <Field label="Phone">{c.phone ?? '—'}</Field>
                <Field label="Customer ID">
                  <Box component="span" sx={{ fontFamily: 'monospace', fontSize: 13 }}>{c.id}</Box>
                </Field>
                <Field label="Joined">{formatDateTime(c.createdAt)}</Field>
                <Field label="Signed-in devices">{formatCount(c.devices.active)}</Field>
                <Field label="Last seen in the app">{formatDateTime(c.devices.lastSeenAt)}</Field>
                <Field label="Roles">
                  <Stack direction="row" spacing={0.5} sx={{ flexWrap: 'wrap' }}>
                    {c.roles.length ? c.roles.map((r) => <Chip key={r} size="small" label={humanize(r)} />) : '—'}
                  </Stack>
                </Field>
              </Box>
            </CardContent>
          </Card>

          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(3, 1fr)' } }}>
            <StatTile label="Bookings" value={formatCount(c.bookingSummary.total)} />
            <StatTile label="Confirmed booking value" value={formatMoney(c.bookingSummary.confirmedMinor)} hint="Confirmed and completed" />
            <StatTile
              label="Cancelled or expired"
              value={formatCount((c.bookingSummary.byStatus.CANCELLED ?? 0) + (c.bookingSummary.byStatus.EXPIRED ?? 0))}
            />
          </Box>

          <Card>
            <CardContent sx={{ pb: 0 }}>
              <Typography variant="h3">Recent bookings</Typography>
              <Stack direction="row" spacing={1} sx={{ mt: 1, flexWrap: 'wrap', rowGap: 1 }}>
                {BOOKING_STATUSES.filter((s) => c.bookingSummary.byStatus[s]).map((s) => (
                  <Chip key={s} size="small" variant="outlined" label={`${humanize(s)}: ${c.bookingSummary.byStatus[s]}`} />
                ))}
              </Stack>
            </CardContent>
            <TableContainer>
              <Table size="small" aria-label="Recent bookings">
                <TableHead>
                  <TableRow>
                    <TableCell>Ground</TableCell>
                    <TableCell>Match starts</TableCell>
                    <TableCell>Format</TableCell>
                    <TableCell>Status</TableCell>
                    <TableCell align="right">Amount</TableCell>
                    <TableCell>Booked</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {c.recentBookings.map((b) => (
                    <TableRow key={b.id}>
                      <TableCell>
                        {canOpenBookings ? (
                          <Link component={RouterLink} to={`/bookings/${b.id}`} underline="hover">
                            {b.groundName ?? 'Booking'}
                          </Link>
                        ) : (
                          (b.groundName ?? '—')
                        )}
                      </TableCell>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(b.startsAt)}</TableCell>
                      <TableCell>{b.format ?? '—'}</TableCell>
                      <TableCell>
                        <StatusChip status={b.status} />
                      </TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(b.totalMinor)}</TableCell>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(b.createdAt)}</TableCell>
                    </TableRow>
                  ))}
                  {c.recentBookings.length === 0 && (
                    <TableRow>
                      <TableCell colSpan={6}>
                        <Typography color="text.secondary" sx={{ py: 2, textAlign: 'center' }}>
                          No bookings yet.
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
