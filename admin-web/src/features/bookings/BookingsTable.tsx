import type { ReactNode } from 'react';
import { Link as RouterLink } from 'react-router';
import { Link, Stack, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Tooltip, Typography } from '@mui/material';
import { StatusChip } from '../../components/StatusChip';
import { useSignedInAdmin } from '../../auth/AuthContext';
import type { BookingSummary } from '../../types/admin';
import { formatMatchTime, formatMoney, sideLabel } from '../../utils/format';

/** Status chip that also flags confirmed matches the completion job hasn't closed yet. */
export function BookingStatus({ booking }: { booking: Pick<BookingSummary, 'status' | 'matchEnded'> }) {
  if (booking.status === 'CONFIRMED' && booking.matchEnded) {
    return (
      <Tooltip title="The match has ended. The job that marks bookings completed isn't running yet, so this booking is still CONFIRMED.">
        <span>
          <StatusChip status="CONFIRMED" label="Confirmed · ended" />
        </span>
      </Tooltip>
    );
  }
  return <StatusChip status={booking.status} />;
}

export function BookingsTable({ rows, label, empty }: { rows: BookingSummary[]; label: string; empty: ReactNode }) {
  const { admin } = useSignedInAdmin();
  const canOpenCustomers = admin.permissions.includes('users:view');
  return (
    <TableContainer>
      <Table size="small" aria-label={label}>
        <TableHead>
          <TableRow>
            <TableCell>Match</TableCell>
            <TableCell>Ground</TableCell>
            <TableCell>Side and team</TableCell>
            <TableCell>Customer</TableCell>
            <TableCell>Status</TableCell>
            <TableCell align="right">Amount</TableCell>
          </TableRow>
        </TableHead>
        <TableBody>
          {rows.map((b) => (
            <TableRow key={b.id} hover>
              <TableCell sx={{ whiteSpace: 'nowrap' }}>
                <Link component={RouterLink} to={`/bookings/${b.id}`} underline="hover">
                  {formatMatchTime(b.startsAt, b.endsAt)}
                </Link>
                <Typography variant="caption" color="text.secondary" component="div">
                  {b.format} · {b.ballType.toLowerCase()} ball
                </Typography>
              </TableCell>
              <TableCell>
                {b.ground.name ?? '—'}
                <Typography variant="caption" color="text.secondary" component="div">
                  {[b.area.name, b.ground.city].filter(Boolean).join(' · ')}
                </Typography>
              </TableCell>
              <TableCell>
                {sideLabel(b.side)}
                <Typography variant="caption" color="text.secondary" component="div">
                  {b.teamName ?? '—'}
                </Typography>
              </TableCell>
              <TableCell>
                {canOpenCustomers ? (
                  <Link component={RouterLink} to={`/users/${b.customer.id}`} underline="hover">
                    {b.customer.displayName}
                  </Link>
                ) : (
                  b.customer.displayName
                )}
              </TableCell>
              <TableCell>
                <BookingStatus booking={b} />
              </TableCell>
              <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>
                {formatMoney(b.totalMinor)}
              </TableCell>
            </TableRow>
          ))}
          {rows.length === 0 && (
            <TableRow>
              <TableCell colSpan={6}>
                <Stack sx={{ py: 3, alignItems: 'center' }}>
                  <Typography color="text.secondary">{empty}</Typography>
                </Stack>
              </TableCell>
            </TableRow>
          )}
        </TableBody>
      </Table>
    </TableContainer>
  );
}
