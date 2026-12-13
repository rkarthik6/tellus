import { useEffect } from 'react';
import { Link as RouterLink } from 'react-router';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import {
  Alert,
  Card,
  Chip,
  LinearProgress,
  Link,
  MenuItem,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableContainer,
  TableHead,
  TableRow,
  TextField,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { dayLabel } from '../../components/charts';
import { DateRangeFields } from '../../components/DateRangeFields';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { ACTIVITY_KINDS, type ActivityKind } from '../../types/admin';
import { formatDateTime } from '../../utils/format';

const KIND_LABELS: Record<ActivityKind, string> = {
  SIGN_IN: 'Sign-in',
  SIGN_OUT: 'Sign-out',
  BOOKING: 'Booking',
  PRIVACY: 'Privacy request',
  ADMIN_VIEW: 'Viewed by admin',
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** ADM-019. What customers did in the app, and which admins looked at their records. Needs audit:view. */
export function CustomerActivityPage() {
  const { token, admin } = useSignedInAdmin();
  const canOpenBookings = admin.permissions.includes('bookings:view');
  const canOpenCustomers = admin.permissions.includes('users:view');
  const { params, limit, page, offset, update, pick } = useListParams();
  const { handleApiError } = useAuth();
  const customerInput = params.get('customer') ?? '';
  const customer = UUID.test(customerInput) ? customerInput.toLowerCase() : null;
  const kind = pick<ActivityKind>('kind', ACTIVITY_KINDS);
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));

  const list = useQuery({
    queryKey: ['admin', 'customer-activity', { customer, kind, from, to, limit, page }],
    queryFn: () => adminData.customerActivity(token, { customer, kind, from, to, limit, offset }),
    placeholderData: keepPreviousData,
    enabled: !customerInput || customer !== null,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);
  const rows = list.data?.items ?? [];

  return (
    <>
      <PageHeader
        title="Customer activity logs"
        screenId="ADM-019"
        description={
          list.data
            ? `${dayLabel(list.data.from)} – ${dayLabel(list.data.to)} (India time), newest first. App sign-ins, booking changes, privacy requests, and admins viewing customer records.`
            : 'App sign-ins, booking changes, privacy requests, and admins viewing customer records.'
        }
      />
      <Card>
        <Stack direction="row" spacing={2} useFlexGap sx={{ p: 2, flexWrap: 'wrap' }}>
          <SearchField value={customerInput} onCommit={(v) => update({ customer: v?.trim() ?? null, page: null })} placeholder="Customer ID" />
          <TextField select label="Activity" value={kind ?? ''} onChange={(e) => update({ kind: e.target.value || null, page: null })} sx={{ minWidth: 180 }}>
            <MenuItem value="">All activity</MenuItem>
            {ACTIVITY_KINDS.map((k) => (
              <MenuItem key={k} value={k}>
                {KIND_LABELS[k]}
              </MenuItem>
            ))}
          </TextField>
          <DateRangeFields from={from} to={to} onChange={(c) => update({ ...c, page: null })} />
        </Stack>
        {customerInput && !customer && (
          <Alert severity="warning" sx={{ mx: 2, mb: 2 }}>
            Enter a full customer ID. You can copy it from the customer's page.
          </Alert>
        )}
        {list.isFetching && <LinearProgress aria-label="Loading activity" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <TableContainer>
          <Table size="small" aria-label="Customer activity">
            <TableHead>
              <TableRow>
                <TableCell>When</TableCell>
                <TableCell>Customer</TableCell>
                <TableCell>Activity</TableCell>
                <TableCell>Details</TableCell>
              </TableRow>
            </TableHead>
            <TableBody>
              {rows.map((e, i) => (
                <TableRow key={`${e.at}-${e.kind}-${i}`}>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(e.at)}</TableCell>
                  <TableCell>
                    {canOpenCustomers ? (
                      <Link component={RouterLink} to={`/users/${e.customer.id}`} underline="hover">
                        {e.customer.displayName}
                      </Link>
                    ) : (
                      e.customer.displayName
                    )}
                  </TableCell>
                  <TableCell>
                    <Chip size="small" variant="outlined" label={KIND_LABELS[e.kind]} />
                  </TableCell>
                  <TableCell>
                    {e.summary}
                    {e.ref && canOpenBookings && (
                      <>
                        {' · '}
                        <Link component={RouterLink} to={`/bookings/${e.ref.id}`} underline="hover">
                          Open booking
                        </Link>
                      </>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {list.isSuccess && rows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={4}>
                    <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                      No activity matches these filters.
                    </Typography>
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </TableContainer>
        <ListPagination total={list.data?.total ?? 0} page={page} limit={limit} update={update} />
      </Card>
    </>
  );
}
