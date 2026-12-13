import { useEffect, type ReactNode } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { useQuery } from '@tanstack/react-query';
import {
  Alert,
  Box,
  Breadcrumbs,
  Button,
  Card,
  CardContent,
  Link,
  Skeleton,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableRow,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { ApiError, errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { Field } from '../../components/Field';
import { PageHeader } from '../../components/PageHeader';
import { StatusChip } from '../../components/StatusChip';
import type { BookingDetail } from '../../types/admin';
import { formatDateTime, formatMatchTime, formatMoney, sideLabel } from '../../utils/format';
import { BookingStatus } from './BookingsTable';

function Section({ title, children, action }: { title: string; children: ReactNode; action?: ReactNode }) {
  return (
    <Card>
      <CardContent>
        <Stack direction="row" sx={{ justifyContent: 'space-between', alignItems: 'center', mb: 2 }}>
          <Typography variant="h3">{title}</Typography>
          {action}
        </Stack>
        {children}
      </CardContent>
    </Card>
  );
}

const grid = { display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', md: 'repeat(3, 1fr)' } } as const;

/** ADM-042. One booking, read-only. Provider references and refund records need finance:view (decided by the server). */
export function BookingDetailPage() {
  const { bookingId = '' } = useParams();
  const { token, admin } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const detail = useQuery({
    queryKey: ['admin', 'booking', bookingId],
    queryFn: () => adminData.booking(token, bookingId),
    retry: (n, e) => !(e instanceof ApiError && [403, 404, 422].includes(e.status)) && n < 2,
  });
  useEffect(() => {
    if (detail.error) handleApiError(detail.error);
  }, [detail.error, handleApiError]);

  const b = detail.data;
  const notFound = detail.error instanceof ApiError && (detail.error.status === 404 || detail.error.status === 422);

  return (
    <>
      <Breadcrumbs sx={{ mb: 1 }}>
        <Link component={RouterLink} to="/bookings" underline="hover" color="inherit">
          Bookings
        </Link>
        <Typography color="text.primary">{b ? formatDateTime(b.startsAt) : 'Booking'}</Typography>
      </Breadcrumbs>
      <PageHeader
        title="Booking details"
        screenId="ADM-042"
        description={b ? <>Booking <Box component="span" sx={{ fontFamily: 'monospace' }}>{b.id}</Box>. Viewing it is recorded in the audit log.</> : 'Viewing a booking is recorded in the audit log.'}
        actions={b && (
          <Button component={RouterLink} to={`/bookings/${b.id}/session`} variant="outlined">
            Match session
          </Button>
        )}
      />
      {notFound && <Alert severity="warning">This booking doesn't exist.</Alert>}
      {detail.isError && !notFound && <Alert severity="error">{errorMessage(detail.error)}</Alert>}
      {detail.isPending && <Skeleton variant="rounded" height={200} />}
      {b && <Detail b={b} canOpenCustomers={admin.permissions.includes('users:view')} />}
    </>
  );
}

function Detail({ b, canOpenCustomers }: { b: BookingDetail; canOpenCustomers: boolean }) {
  return (
    <Stack spacing={3}>
      <Section title="Match">
        <Box sx={grid}>
          <Field label="Status">
            <BookingStatus booking={b} />
          </Field>
          <Field label="When">{formatMatchTime(b.startsAt, b.endsAt)}</Field>
          <Field label="Ground">{[b.ground.name, b.area.name, b.ground.city].filter(Boolean).join(' · ') || '—'}</Field>
          <Field label="Side">{sideLabel(b.side)}</Field>
          <Field label="Team name">{b.teamName ?? '—'}</Field>
          <Field label="Format and ball">{b.format} · {b.ballType.toLowerCase()} ball</Field>
          <Field label="Booked">{formatDateTime(b.createdAt)}</Field>
          <Field label="Hold">{b.hold ? <><StatusChip status={b.hold.status} /> expires {formatDateTime(b.hold.expiresAt)}</> : '—'}</Field>
        </Box>
      </Section>

      <Section
        title="Customer"
        action={canOpenCustomers && (
          <Button component={RouterLink} to={`/users/${b.customer.id}`} size="small">
            Open customer
          </Button>
        )}
      >
        <Box sx={grid}>
          <Field label="Name">{b.customer.displayName}</Field>
          <Field label="Email">{b.customer.email ?? '—'}</Field>
          <Field label="Phone">{b.customer.phone ?? '—'}</Field>
          <Field label="Account">
            <StatusChip status={b.customer.status} />
          </Field>
        </Box>
        <Typography variant="caption" color="text.secondary" sx={{ display: 'block', mt: 2 }}>
          Contact details are partly hidden here. The customer page shows them in full.
        </Typography>
      </Section>

      <Box sx={{ display: 'grid', gap: 3, gridTemplateColumns: { xs: '1fr', lg: '1fr 1fr' }, alignItems: 'start' }}>
        <Section title="Price">
          <Table size="small" aria-label="Price lines">
            <TableBody>
              {b.price.lines.map((l, i) => (
                <TableRow key={i}>
                  <TableCell>{l.description}</TableCell>
                  <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(l.amountMinor)}</TableCell>
                </TableRow>
              ))}
              <TableRow>
                <TableCell sx={{ fontWeight: 600 }}>Total</TableCell>
                <TableCell align="right" sx={{ fontWeight: 600, fontVariantNumeric: 'tabular-nums' }}>{formatMoney(b.totalMinor)}</TableCell>
              </TableRow>
            </TableBody>
          </Table>
          {b.price.snapshot && (
            <Typography variant="caption" color="text.secondary" sx={{ display: 'block', mt: 1 }}>
              Price snapshot v{b.price.snapshot.version}
              {b.price.snapshot.policyVersion !== null && `, cancellation policy v${b.price.snapshot.policyVersion}`}.
            </Typography>
          )}
        </Section>

        <Section title="Payment">
          {!b.payment ? (
            <Typography color="text.secondary">No payment was taken for this booking.</Typography>
          ) : (
            <Stack spacing={2}>
              <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: 'repeat(2, 1fr)' }}>
                <Field label="Captured">{formatMoney(b.payment.capturedMinor)}</Field>
                <Field label="Refunded">{formatMoney(b.payment.refundedMinor)}</Field>
              </Box>
              <Table size="small" aria-label="Payment orders">
                <TableHead>
                  <TableRow>
                    <TableCell>Order</TableCell>
                    <TableCell>Status</TableCell>
                    <TableCell align="right">Amount</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {b.payment.orders.map((o) => (
                    <TableRow key={o.id}>
                      <TableCell sx={{ fontFamily: 'monospace', fontSize: 13 }}>
                        {o.providerOrderId ?? '••••'}
                        {o.attempts.map((a, i) => (
                          <Typography key={i} variant="caption" color="text.secondary" component="div">
                            Attempt: {a.status.toLowerCase()}
                            {a.providerPaymentId && ` · ${a.providerPaymentId}`}
                          </Typography>
                        ))}
                      </TableCell>
                      <TableCell>
                        <StatusChip status={o.status} />
                      </TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(o.amountMinor)}</TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
              {b.payment.refunds ? (
                b.payment.refunds.length > 0 && (
                  <Table size="small" aria-label="Refunds">
                    <TableHead>
                      <TableRow>
                        <TableCell>Refund</TableCell>
                        <TableCell>Status</TableCell>
                        <TableCell align="right">Amount</TableCell>
                      </TableRow>
                    </TableHead>
                    <TableBody>
                      {b.payment.refunds.map((r) => (
                        <TableRow key={r.id}>
                          <TableCell>{formatDateTime(r.updatedAt)}</TableCell>
                          <TableCell>{r.status ? <StatusChip status={r.status} /> : 'Awaiting provider'}</TableCell>
                          <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(r.amountMinor)}</TableCell>
                        </TableRow>
                      ))}
                    </TableBody>
                  </Table>
                )
              ) : (
                <Typography variant="caption" color="text.secondary">
                  Provider references and refund records are shown to finance roles only.
                </Typography>
              )}
              <Typography variant="caption" color="text.secondary">
                Razorpay test mode — no real funds moved.
              </Typography>
            </Stack>
          )}
        </Section>
      </Box>

      {b.cancellation && (
        <Section title="Cancellation">
          <Box sx={grid}>
            <Field label="Requested">{formatDateTime(b.cancellation.requestedAt)}</Field>
            <Field label="Reason">{b.cancellation.reason ?? '—'}</Field>
            <Field label="Refund due">{formatMoney(b.cancellation.refundMinor)}</Field>
          </Box>
        </Section>
      )}

      {b.reschedules.length > 0 && (
        <Section title="Reschedules">
          <Table size="small" aria-label="Reschedules">
            <TableHead>
              <TableRow>
                <TableCell>From</TableCell>
                <TableCell>To</TableCell>
                <TableCell>Status</TableCell>
              </TableRow>
            </TableHead>
            <TableBody>
              {b.reschedules.map((r) => (
                <TableRow key={r.id}>
                  <TableCell>{formatMatchTime(r.from?.startsAt, r.from?.endsAt)}</TableCell>
                  <TableCell>{formatMatchTime(r.to?.startsAt, r.to?.endsAt)}</TableCell>
                  <TableCell>
                    <StatusChip status={r.status} />
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </Section>
      )}

      <Section title="Status history">
        <Table size="small" aria-label="Status history">
          <TableHead>
            <TableRow>
              <TableCell>When</TableCell>
              <TableCell>Status</TableCell>
              <TableCell>By</TableCell>
            </TableRow>
          </TableHead>
          <TableBody>
            {b.statusHistory.map((h, i) => (
              <TableRow key={i}>
                <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(h.changedAt)}</TableCell>
                <TableCell>
                  <StatusChip status={h.status} />
                </TableCell>
                <TableCell>{h.actor}</TableCell>
              </TableRow>
            ))}
            {b.statusHistory.length === 0 && (
              <TableRow>
                <TableCell colSpan={3}>
                  <Typography color="text.secondary">No status changes recorded.</Typography>
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </Section>
    </Stack>
  );
}
