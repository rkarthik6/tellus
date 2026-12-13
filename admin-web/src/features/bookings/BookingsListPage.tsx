import { useEffect } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Card, LinearProgress, MenuItem, Stack, TextField } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { DateRangeFields } from '../../components/DateRangeFields';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { BOOKING_STATUSES, type BookingView } from '../../types/admin';
import { humanize } from '../../utils/format';
import { BookingsTable } from './BookingsTable';

interface ViewConfig {
  view: BookingView;
  screenId: string;
  title: string;
  description: string;
  empty: string;
}

const VIEWS: Record<BookingView, ViewConfig> = {
  ALL: {
    view: 'ALL',
    screenId: 'ADM-041',
    title: 'All bookings',
    description: 'Every booking on the platform, newest match first. Read-only: changes go through the booking engine.',
    empty: 'No bookings match these filters.',
  },
  UPCOMING: {
    view: 'UPCOMING',
    screenId: 'ADM-043',
    title: 'Upcoming bookings',
    description: 'Confirmed bookings whose match hasn’t started, soonest first.',
    empty: 'No upcoming confirmed bookings.',
  },
  COMPLETED: {
    view: 'COMPLETED',
    screenId: 'ADM-044',
    title: 'Completed bookings',
    description:
      'Matches that have been played. Until the completion job runs, bookings whose match has ended stay CONFIRMED; they are included here and marked “ended”.',
    empty: 'No completed bookings.',
  },
  CANCELLED: {
    view: 'CANCELLED',
    screenId: 'ADM-045',
    title: 'Cancelled bookings',
    description: 'Bookings cancelled after payment. Open one to see the refund.',
    empty: 'No cancelled bookings.',
  },
};

function BookingsList({ config }: { config: ViewConfig }) {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const status = config.view === 'ALL' ? pick('status', BOOKING_STATUSES) : null;
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));

  const list = useQuery({
    queryKey: ['admin', 'bookings', config.view, { q, status, from, to, limit, page }],
    queryFn: () => adminData.bookings(token, { view: config.view, q, status, from, to, limit, offset }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);

  return (
    <>
      <PageHeader title={config.title} screenId={config.screenId} description={config.description} />
      <Card>
        <Stack direction="row" spacing={2} useFlexGap sx={{ p: 2, flexWrap: 'wrap' }}>
          <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Customer, team, ground or booking ID" />
          {config.view === 'ALL' && (
            <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 180 }}>
              <MenuItem value="">All statuses</MenuItem>
              {BOOKING_STATUSES.map((s) => (
                <MenuItem key={s} value={s}>
                  {humanize(s)}
                </MenuItem>
              ))}
            </TextField>
          )}
          <DateRangeFields
            from={from}
            to={to}
            fromLabel="Match from"
            toLabel="Match to"
            onChange={(c) => update({ ...c, page: null })}
          />
        </Stack>
        {list.isFetching && <LinearProgress aria-label="Loading bookings" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <BookingsTable rows={list.data?.items ?? []} label={config.title} empty={list.isSuccess ? (q || status || from || to ? 'No bookings match these filters.' : config.empty) : ''} />
        <ListPagination total={list.data?.total ?? 0} page={page} limit={limit} update={update} />
      </Card>
    </>
  );
}

export const AllBookingsPage = () => <BookingsList config={VIEWS.ALL} />;
export const UpcomingBookingsPage = () => <BookingsList config={VIEWS.UPCOMING} />;
export const CompletedBookingsPage = () => <BookingsList config={VIEWS.COMPLETED} />;
export const CancelledBookingsPage = () => <BookingsList config={VIEWS.CANCELLED} />;
