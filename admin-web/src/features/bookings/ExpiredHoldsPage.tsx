import { useEffect } from 'react';
import { Link as RouterLink } from 'react-router';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Card, LinearProgress, Link, Stack, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Tooltip, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { DateRangeFields } from '../../components/DateRangeFields';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { StatusChip } from '../../components/StatusChip';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { formatDateTime, formatMatchTime, formatMoney, sideLabel } from '../../utils/format';

/** ADM-046. Holds that ran out before the customer paid. */
export function ExpiredHoldsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, limit, page, offset, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));
  const list = useQuery({
    queryKey: ['admin', 'expired-holds', { from, to, limit, page }],
    queryFn: () => adminData.expiredHolds(token, { from, to, limit, offset }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);
  const rows = list.data?.items ?? [];

  return (
    <>
      <PageHeader
        title="Expired booking holds"
        screenId="ADM-046"
        description="A hold reserves a slot for 10 minutes while the customer pays. These ran out first, so the slot went back on sale."
      />
      {list.data && list.data.lapsed > 0 && (
        <Alert severity="info" sx={{ mb: 2 }}>
          {list.data.lapsed} hold{list.data.lapsed === 1 ? ' is' : 's are'} past expiry but not yet marked expired (“lapsed”). They no longer block the slot.
          The sweeper that marks them is not scheduled yet.
        </Alert>
      )}
      <Card>
        <Stack direction="row" spacing={2} useFlexGap sx={{ p: 2, flexWrap: 'wrap' }}>
          <DateRangeFields from={from} to={to} fromLabel="Expired from" toLabel="Expired to" onChange={(c) => update({ ...c, page: null })} />
        </Stack>
        {list.isFetching && <LinearProgress aria-label="Loading holds" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <TableContainer>
          <Table size="small" aria-label="Expired holds">
            <TableHead>
              <TableRow>
                <TableCell>Expired</TableCell>
                <TableCell>Status</TableCell>
                <TableCell>Match</TableCell>
                <TableCell>Ground</TableCell>
                <TableCell>Side and team</TableCell>
                <TableCell>Customer</TableCell>
                <TableCell align="right">Quoted</TableCell>
              </TableRow>
            </TableHead>
            <TableBody>
              {rows.map((h) => (
                <TableRow key={h.id} hover>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>{formatDateTime(h.expiresAt)}</TableCell>
                  <TableCell>
                    {h.status === 'LAPSED' ? (
                      <Tooltip title="Past expiry, not yet swept. It no longer blocks the slot.">
                        <span>
                          <StatusChip status="LAPSED" />
                        </span>
                      </Tooltip>
                    ) : (
                      <StatusChip status="EXPIRED" />
                    )}
                  </TableCell>
                  <TableCell sx={{ whiteSpace: 'nowrap' }}>
                    {h.booking ? (
                      <Link component={RouterLink} to={`/bookings/${h.booking.id}`} underline="hover">
                        {formatMatchTime(h.startsAt, h.endsAt)}
                      </Link>
                    ) : (
                      formatMatchTime(h.startsAt, h.endsAt)
                    )}
                  </TableCell>
                  <TableCell>
                    {h.ground.name ?? '—'}
                    <Typography variant="caption" color="text.secondary" component="div">
                      {h.area.name}
                    </Typography>
                  </TableCell>
                  <TableCell>
                    {sideLabel(h.side)}
                    <Typography variant="caption" color="text.secondary" component="div">
                      {h.teamName ?? '—'}
                    </Typography>
                  </TableCell>
                  <TableCell>{h.customer.displayName}</TableCell>
                  <TableCell align="right" sx={{ fontVariantNumeric: 'tabular-nums' }}>{formatMoney(h.totalMinor)}</TableCell>
                </TableRow>
              ))}
              {list.isSuccess && rows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7}>
                    <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                      {from || to ? 'No holds expired in this range.' : 'No expired holds.'}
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
