import type { ReactNode } from 'react';
import { Link as RouterLink } from 'react-router';
import { Link, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Typography } from '@mui/material';
import { StatusChip } from '../../components/StatusChip';
import type { CustomerSummary } from '../../types/admin';
import { formatCount, formatDateTime } from '../../utils/format';

/** Customer rows with masked contact details. `empty` shows when there are no rows (null while loading). */
export function CustomersTable({ rows, empty, label = 'Customers' }: { rows: CustomerSummary[]; empty: ReactNode; label?: string }) {
  return (
    <TableContainer>
      <Table size="small" aria-label={label}>
        <TableHead>
          <TableRow>
            <TableCell>Name</TableCell>
            <TableCell>Email</TableCell>
            <TableCell>Phone</TableCell>
            <TableCell>Status</TableCell>
            <TableCell align="right">Bookings</TableCell>
            <TableCell>Last booking</TableCell>
            <TableCell>Joined</TableCell>
          </TableRow>
        </TableHead>
        <TableBody>
          {rows.map((c) => (
            <TableRow key={c.id} hover>
              <TableCell>
                <Link component={RouterLink} to={`/users/${c.id}`} underline="hover">
                  {c.displayName}
                </Link>
              </TableCell>
              <TableCell sx={{ fontFamily: 'monospace' }}>{c.email ?? '—'}</TableCell>
              <TableCell sx={{ fontFamily: 'monospace', whiteSpace: 'nowrap' }}>{c.phone ?? '—'}</TableCell>
              <TableCell>
                <StatusChip status={c.status} />
              </TableCell>
              <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatCount(c.bookings)}</TableCell>
              <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(c.lastBookingAt)}</TableCell>
              <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(c.createdAt)}</TableCell>
            </TableRow>
          ))}
          {empty !== null && rows.length === 0 && (
            <TableRow>
              <TableCell colSpan={7}>
                <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                  {empty}
                </Typography>
              </TableCell>
            </TableRow>
          )}
        </TableBody>
      </Table>
    </TableContainer>
  );
}
