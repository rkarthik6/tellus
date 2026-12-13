/** Phase 6 monitors, ADM-047–049. Read-only: admins never change bookings outside the booking engine. */
import { Link as RouterLink } from 'react-router';
import { Alert, Box, Button, Card, Chip, Link, Stack, Typography } from '@mui/material';
import { adminData } from '../../api';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import type { BookingSummary } from '../../types/admin';
import type { ConflictCheck, ManualBooking, RescheduleEntry, SlotRef } from '../../types/bookingOps';
import { formatDateTime, formatMatchTime, formatMoney, sideLabel } from '../../utils/format';
import { DataTable, Loaded, useAdminQuery, type Column } from '../partners/ui';

const bookingLink = (id: string, text: string) => (
  <Link component={RouterLink} to={`/bookings/${id}`} underline="hover">
    {text}
  </Link>
);

const slotText = (s: SlotRef | null) => (s ? formatMatchTime(s.startsAt, s.endsAt) : '—');

const rescheduleColumns: Column<RescheduleEntry>[] = [
  { label: 'Booking', render: (r) => bookingLink(r.booking.id, r.booking.teamName ?? 'Booking') },
  { label: 'Customer', render: (r) => r.booking.customer.displayName },
  { label: 'Ground', render: (r) => r.to?.ground.name ?? r.from?.ground.name ?? '—' },
  { label: 'From', render: (r) => slotText(r.from), nowrap: true },
  { label: 'To', render: (r) => slotText(r.to), nowrap: true },
  { label: 'Booking status', render: (r) => <StatusChip status={r.booking.status} /> },
  { label: 'Change', render: (r) => <StatusChip status={r.status} /> },
];

/** ADM-047. */
export function ReschedulesPage() {
  const { params, limit, page, offset, update } = useListParams();
  const q = params.get('q') ?? '';
  const list = useAdminQuery(['reschedules', { q, limit, page }], (t) => adminData.reschedules(t, { q, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader
        title="Reschedule requests"
        screenId="ADM-047"
        description="Customers move their own bookings to another slot on the same ground. The booking engine checks availability and price, so there is nothing to approve here. Newest slot first."
      />
      <DataTable
        label="Reschedules"
        query={list}
        columns={rescheduleColumns}
        rowKey={(r) => r.id}
        empty={q ? 'No reschedules match this search.' : 'No booking has been rescheduled yet.'}
        pagination={{ page, limit, update }}
        filters={<SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Customer, team, ground or booking ID" />}
      />
    </>
  );
}

const manualColumns: Column<ManualBooking>[] = [
  { label: 'Match', render: (b) => bookingLink(b.id, formatMatchTime(b.startsAt, b.endsAt)), nowrap: true },
  { label: 'Ground', render: (b) => `${b.ground.name ?? '—'} · ${b.area.name}` },
  { label: 'Customer (as entered)', render: (b) => b.customerLabel },
  { label: 'Entered by', render: (b) => b.staff.displayName },
  { label: 'Side', render: (b) => sideLabel(b.side) },
  { label: 'Status', render: (b) => <StatusChip status={b.status} /> },
  { label: 'Amount', render: (b) => formatMoney(b.totalMinor), align: 'right' },
];

/** ADM-048. */
export function ManualBookingsPage() {
  const { params, limit, page, offset, update } = useListParams();
  const q = params.get('q') ?? '';
  const list = useAdminQuery(['manual-bookings', { q, limit, page }], (t) => adminData.manualBookings(t, { q, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader
        title="Manual booking management"
        screenId="ADM-048"
        description="Bookings a ground's staff entered for walk-in or phone customers. They use the same availability checks as app bookings. Platform admins don't create bookings; real bookings stay disabled until their release gate is met."
      />
      <DataTable
        label="Manual bookings"
        query={list}
        columns={manualColumns}
        rowKey={(b) => b.id}
        empty={q ? 'No manual bookings match this search.' : 'Ground staff have not entered any manual bookings yet.'}
        pagination={{ page, limit, update }}
        filters={<SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Customer label, team or ground" />}
      />
    </>
  );
}

const SEVERITY: Record<ConflictCheck['severity'], 'error' | 'warning' | 'info'> = { HIGH: 'error', MEDIUM: 'warning', LOW: 'info' };

const conflictColumns: Column<BookingSummary & { detail?: string }>[] = [
  { label: 'Match', render: (b) => bookingLink(b.id, formatMatchTime(b.startsAt, b.endsAt)), nowrap: true },
  { label: 'Ground', render: (b) => `${b.ground.name ?? '—'} · ${b.area.name}` },
  { label: 'Customer', render: (b) => b.customer.displayName },
  { label: 'Status', render: (b) => <StatusChip status={b.status} /> },
  { label: 'Why', render: (b) => b.detail ?? '—' },
];

function CheckCard({ check }: { check: ConflictCheck }) {
  const clear = check.count === 0;
  return (
    <Card component="section" aria-label={check.title} sx={{ p: 2 }}>
      <Stack direction="row" spacing={1} sx={{ alignItems: 'center', flexWrap: 'wrap', mb: 1 }}>
        <Typography variant="h3" sx={{ flex: 1 }}>
          {check.title}
        </Typography>
        <Chip size="small" color={clear ? 'success' : SEVERITY[check.severity]} label={clear ? 'Clear' : `${check.count} found`} />
      </Stack>
      <Typography variant="body2" color="text.secondary" sx={{ mb: clear ? 0 : 2 }}>
        {check.help}
      </Typography>
      {check.code === 'LAPSED_HOLDS' && check.count > 0 && (
        <Button component={RouterLink} to="/bookings/expired-holds" size="small">
          Open expired holds
        </Button>
      )}
      {check.items.length > 0 && (
        <DataTable
          label={check.title}
          query={{ data: check.items, isFetching: false, isError: false, isSuccess: true, error: null }}
          columns={conflictColumns}
          rowKey={(b) => b.id}
          empty=""
        />
      )}
      {check.count > check.items.length && check.items.length > 0 && (
        <Typography variant="body2" color="text.secondary" sx={{ mt: 1 }}>
          Showing the first {check.items.length} of {check.count}.
        </Typography>
      )}
    </Card>
  );
}

/** ADM-049. */
export function BookingConflictsPage() {
  const report = useAdminQuery(['booking-conflicts'], (t) => adminData.bookingConflicts(t));
  const open = report.data?.checks.filter((c) => c.count > 0 && c.severity === 'HIGH').length ?? 0;
  return (
    <>
      <PageHeader
        title="Booking conflict monitoring"
        screenId="ADM-049"
        description="Checks live bookings against closures, ground status and slot reservations. The database prevents double bookings; these checks catch what changed afterwards."
        actions={
          <Button onClick={() => void report.refetch()} disabled={report.isFetching}>
            Check again
          </Button>
        }
      />
      <Loaded query={report}>
        {(r) => (
          <Stack spacing={2}>
            <Alert severity={open ? 'error' : 'success'}>
              {open ? `${open} high-priority check${open === 1 ? '' : 's'} need attention.` : 'No high-priority conflicts.'} Checked {formatDateTime(r.checkedAt)}.
            </Alert>
            <Box sx={{ display: 'grid', gap: 2 }}>
              {r.checks.map((c) => (
                <CheckCard key={c.code} check={c} />
              ))}
            </Box>
          </Stack>
        )}
      </Loaded>
    </>
  );
}
