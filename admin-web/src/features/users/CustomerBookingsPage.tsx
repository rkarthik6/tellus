import { useEffect } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Breadcrumbs, Card, LinearProgress, Link, MenuItem, Stack, TextField, Typography } from '@mui/material';
import { adminData } from '../../api';
import { ApiError, errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { useListParams } from '../../hooks/useListParams';
import { BOOKING_STATUSES } from '../../types/admin';
import { humanize } from '../../utils/format';
import { BookingsTable } from '../bookings/BookingsTable';

const noRetry = (count: number, e: Error) => !(e instanceof ApiError && [403, 404, 422].includes(e.status)) && count < 2;

/** ADM-015. Every booking one customer has made, newest match first. */
export function CustomerBookingsPage() {
  const { customerId = '' } = useParams();
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { limit, page, offset, update, pick } = useListParams();
  const status = pick('status', BOOKING_STATUSES);

  const list = useQuery({
    queryKey: ['admin', 'customer-bookings', customerId, { status, limit, page }],
    queryFn: () => adminData.customerBookings(token, customerId, { status, limit, offset }),
    placeholderData: keepPreviousData,
    retry: noRetry,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);
  const notFound = list.error instanceof ApiError && (list.error.status === 404 || list.error.status === 422);
  const name = list.data?.customer.displayName;

  return (
    <>
      <Breadcrumbs sx={{ mb: 1 }}>
        <Link component={RouterLink} to="/users" underline="hover" color="inherit">
          Customers
        </Link>
        <Link component={RouterLink} to={`/users/${customerId}`} underline="hover" color="inherit">
          {name ?? 'Customer'}
        </Link>
        <Typography color="text.primary">Bookings</Typography>
      </Breadcrumbs>
      <PageHeader title={name ? `${name}: bookings` : 'Customer booking history'} screenId="ADM-015" description="Every booking this customer has made, newest match first." />
      {notFound ? (
        <Alert severity="warning">This customer doesn't exist, or the account belongs to an administrator.</Alert>
      ) : (
        <Card>
          <Stack direction="row" sx={{ p: 2 }}>
            <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 200 }}>
              <MenuItem value="">All statuses</MenuItem>
              {BOOKING_STATUSES.map((s) => (
                <MenuItem key={s} value={s}>
                  {humanize(s)}
                </MenuItem>
              ))}
            </TextField>
          </Stack>
          {list.isFetching && <LinearProgress aria-label="Loading bookings" />}
          {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
          <BookingsTable
            rows={list.data?.items ?? []}
            label="Customer bookings"
            empty={list.isSuccess ? (status ? 'No bookings with this status.' : 'This customer has no bookings yet.') : ''}
          />
          <ListPagination total={list.data?.total ?? 0} page={page} limit={limit} update={update} />
        </Card>
      )}
    </>
  );
}
