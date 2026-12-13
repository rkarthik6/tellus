import { useEffect } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import {
  Alert,
  Box,
  Breadcrumbs,
  Card,
  LinearProgress,
  Link,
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
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import { formatDateTime, formatMoney, humanize } from '../../utils/format';

/** ADM-016. One customer's payments and refunds. Needs finance:view; every view is written to the audit log. */
export function CustomerTransactionsPage() {
  const { customerId = '' } = useParams();
  const { token, admin } = useSignedInAdmin();
  const canOpenBookings = admin.permissions.includes('bookings:view');
  const { handleApiError } = useAuth();
  const { limit, page, offset, update } = useListParams();

  const list = useQuery({
    queryKey: ['admin', 'customer-transactions', customerId, { limit, page }],
    queryFn: () => adminData.customerTransactions(token, customerId, { limit, offset }),
    placeholderData: keepPreviousData,
    retry: (count, e) => !(e instanceof ApiError && [403, 404, 422].includes(e.status)) && count < 2,
    gcTime: 0,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);
  const notFound = list.error instanceof ApiError && (list.error.status === 404 || list.error.status === 422);
  const d = list.data;

  return (
    <>
      <Breadcrumbs sx={{ mb: 1 }}>
        <Link component={RouterLink} to="/users" underline="hover" color="inherit">
          Customers
        </Link>
        <Link component={RouterLink} to={`/users/${customerId}`} underline="hover" color="inherit">
          {d?.customer.displayName ?? 'Customer'}
        </Link>
        <Typography color="text.primary">Transactions</Typography>
      </Breadcrumbs>
      <PageHeader
        title={d ? `${d.customer.displayName}: transactions` : 'Customer transaction history'}
        screenId="ADM-016"
        description="Payments and refunds for this customer's bookings, newest first. Viewing this page is recorded in the audit log. Razorpay test mode: no real money has moved."
      />
      {notFound && <Alert severity="warning">This customer doesn't exist, or the account belongs to an administrator.</Alert>}
      {!notFound && (
        <Stack spacing={2}>
          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)' } }}>
            <StatTile label="Captured payments" loading={list.isPending} value={d && formatMoney(d.totals.paidMinor)} />
            <StatTile label="Refunds" loading={list.isPending} value={d && formatMoney(d.totals.refundedMinor)} />
          </Box>
          <Card>
            {list.isFetching && <LinearProgress aria-label="Loading transactions" />}
            {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
            <TableContainer>
              <Table size="small" aria-label="Transactions">
                <TableHead>
                  <TableRow>
                    <TableCell>When</TableCell>
                    <TableCell>Type</TableCell>
                    <TableCell>Status</TableCell>
                    <TableCell align="right">Amount</TableCell>
                    <TableCell>Provider reference</TableCell>
                    <TableCell>Booking</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {(d?.items ?? []).map((t) => (
                    <TableRow key={`${t.kind}-${t.id}`}>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(t.at)}</TableCell>
                      <TableCell>{humanize(t.kind)}</TableCell>
                      <TableCell>
                        <StatusChip status={t.status} />
                      </TableCell>
                      <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>
                        {t.kind === 'REFUND' ? '−' : ''}
                        {formatMoney(t.amountMinor)}
                      </TableCell>
                      <TableCell sx={{ fontFamily: 'monospace', fontSize: 13 }}>{t.reference ?? '—'}</TableCell>
                      <TableCell>
                        {canOpenBookings ? (
                          <Link component={RouterLink} to={`/bookings/${t.bookingId}`} underline="hover">
                            Open booking
                          </Link>
                        ) : (
                          <Box component="span" sx={{ fontFamily: 'monospace', fontSize: 13 }}>{t.bookingId.slice(0, 8)}</Box>
                        )}
                      </TableCell>
                    </TableRow>
                  ))}
                  {list.isSuccess && d!.items.length === 0 && (
                    <TableRow>
                      <TableCell colSpan={6}>
                        <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                          No payments or refunds yet.
                        </Typography>
                      </TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </TableContainer>
            <ListPagination total={d?.total ?? 0} page={page} limit={limit} update={update} />
          </Card>
        </Stack>
      )}
    </>
  );
}
