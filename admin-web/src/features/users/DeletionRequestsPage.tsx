import { useEffect } from 'react';
import { Link as RouterLink } from 'react-router';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import {
  Alert,
  Card,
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
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import { DELETION_STATUSES, type DeletionStatus } from '../../types/admin';
import { formatCount, formatDateTime, humanize } from '../../utils/format';

/** ADM-018. Account deletion requests from the app. Read-only until the deletion pipeline is built. */
export function DeletionRequestsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { limit, page, offset, update, pick } = useListParams();
  const status = pick<DeletionStatus>('status', DELETION_STATUSES);

  const list = useQuery({
    queryKey: ['admin', 'deletion-requests', { status, limit, page }],
    queryFn: () => adminData.deletionRequests(token, { status, limit, offset }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);
  const rows = list.data?.items ?? [];

  return (
    <>
      <PageHeader
        title="Account deletion requests"
        screenId="ADM-018"
        description={
          list.data
            ? `${formatCount(list.data.open)} ${list.data.open === 1 ? 'request is' : 'requests are'} waiting${status ? ' in this view' : ''}. Requests come from the app's Delete account screen.`
            : "Requests come from the app's Delete account screen."
        }
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Read-only. The deletion pipeline that removes or anonymises a customer's data is not built yet, so nothing here deletes anything.
      </Alert>
      <Card>
        <Stack direction="row" sx={{ p: 2 }}>
          <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 200 }}>
            <MenuItem value="">All statuses</MenuItem>
            {DELETION_STATUSES.map((s) => (
              <MenuItem key={s} value={s}>
                {humanize(s)}
              </MenuItem>
            ))}
          </TextField>
        </Stack>
        {list.isFetching && <LinearProgress aria-label="Loading deletion requests" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <TableContainer>
          <Table size="small" aria-label="Deletion requests">
            <TableHead>
              <TableRow>
                <TableCell>Customer</TableCell>
                <TableCell>Account</TableCell>
                <TableCell>Request</TableCell>
                <TableCell>Requested</TableCell>
                <TableCell>Scheduled for</TableCell>
                <TableCell>Completed</TableCell>
                <TableCell align="right">Steps done</TableCell>
              </TableRow>
            </TableHead>
            <TableBody>
              {rows.map((d) => (
                <TableRow key={d.id} hover>
                  <TableCell>
                    <Link component={RouterLink} to={`/users/${d.customer.id}`} underline="hover">
                      {d.customer.displayName}
                    </Link>
                  </TableCell>
                  <TableCell>
                    <StatusChip status={d.customer.status} />
                  </TableCell>
                  <TableCell>
                    <StatusChip status={d.status} />
                  </TableCell>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(d.requestedAt)}</TableCell>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(d.scheduledAt)}</TableCell>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(d.completedAt)}</TableCell>
                  <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatCount(d.actions)}</TableCell>
                </TableRow>
              ))}
              {list.isSuccess && rows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7}>
                    <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                      {status ? 'No requests with this status.' : 'No deletion requests yet.'}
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
