/**
 * Customer support, ADM-083–089. Data: backend/database/admin_support_desk.sql (migration 0038).
 *
 * Admins log tickets and disputes from calls and emails; since 0042 customers also open requests in the app (channel
 * APP) and see replies there (never internal notes). Owners answer ground complaints from their workspace.
 * SLA timers, escalation and dispute recommendations come from backend/database/customer_support.sql (0042).
 * A payment dispute records and tracks the disagreement; it never refunds (refunds stay disabled). A recommendation
 * is recorded for the finance maker-checker flow only.
 */
import { useEffect, useState } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { Alert, Autocomplete, Box, Button, Card, Checkbox, Chip, FormControlLabel, Link, MenuItem, Stack, TextField, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import {
  TICKET_CATEGORIES,
  TICKET_PRIORITIES,
  TICKET_STATUSES,
  RECOMMENDATIONS,
  type MessageKind,
  type Recommendation,
  type Review,
  type Ticket,
  type TicketCategory,
  type TicketDetail,
  type TicketPriority,
  type TicketStatus,
} from '../../types/engagement';
import { formatCount, formatDateTime, formatMatchTime, formatMoney, humanize } from '../../utils/format';
import { CodeSelect, StateChip } from '../marketing/common';
import { ConfirmDialog, Crumbs, DataTable, GroundPicker, grid, KeyValue, Loaded, Section, useAdminAction, useAdminQuery, type Column } from '../partners/ui';

const CATEGORY_LABELS: Record<TicketCategory, string> = {
  GENERAL: 'General',
  BOOKING_DISPUTE: 'Booking dispute',
  PAYMENT_DISPUTE: 'Payment dispute',
  GROUND_COMPLAINT: 'Ground complaint',
};
const CATEGORY_PATHS: Record<TicketCategory, string> = {
  GENERAL: '/support/tickets',
  BOOKING_DISPUTE: '/support/booking-disputes',
  PAYMENT_DISPUTE: '/support/payment-disputes',
  GROUND_COMPLAINT: '/support/ground-complaints',
};
const KIND_LABELS: Record<MessageKind, string> = {
  NOTE: 'Internal note',
  CUSTOMER: 'Customer said',
  REPLY: 'Reply to customer',
  EVENT: 'Change',
  OWNER: 'Ground owner replied',
};
const RECOMMENDATION_LABELS: Record<Recommendation, string> = {
  NO_ACTION: 'No action',
  REFUND_FULL: 'Full refund',
  REFUND_PARTIAL: 'Partial refund',
  RESCHEDULE: 'Offer a reschedule',
  GOODWILL: 'Goodwill gesture',
  OWNER_ACTION: 'Ground owner to act',
};

/** Overdue / escalated / first response status, for tables and the detail page. */
function SlaChips({ t }: { t: Ticket }) {
  const open = t.status !== 'RESOLVED' && t.status !== 'CLOSED';
  return (
    <Stack direction="row" spacing={0.5} sx={{ flexWrap: 'wrap', gap: 0.5 }}>
      {open && t.sla.overdue && <Chip size="small" color="error" label="Overdue" />}
      {t.escalated && <Chip size="small" color="warning" label="Escalated" />}
      {t.channel === 'APP' && <Chip size="small" variant="outlined" label="From app" />}
      {open && !t.sla.overdue && !t.escalated && <Typography variant="caption" color="text.secondary">{t.sla.firstResponseAt ? 'Answered' : `Reply by ${formatDateTime(t.sla.firstResponseDueAt)}`}</Typography>}
    </Stack>
  );
}
const NO_REFUND = 'Recording a payment dispute never refunds or changes the payment. Refunds stay disabled until their release gate is met.';

const ticketLink = (t: Ticket) => (
  <Link component={RouterLink} to={`/support/tickets/${t.id}`} underline="hover">
    {t.ref}
  </Link>
);

const subjectOf = (t: Ticket) => (
  <>
    <Typography variant="body2" sx={{ fontWeight: 600 }}>{t.subject}</Typography>
    <Typography variant="caption" color="text.secondary">
      {CATEGORY_LABELS[t.category]}
      {t.booking ? ` · ${t.booking.ground.name ?? 'Booking'}` : t.ground ? ` · ${t.ground.name}` : ''}
    </Typography>
  </>
);

const ticketColumns: Column<Ticket>[] = [
  { label: 'Ticket', render: ticketLink, nowrap: true },
  { label: 'Subject', render: subjectOf },
  { label: 'Customer', render: (t) => t.customer?.displayName ?? '—' },
  { label: 'Priority', render: (t) => <StateChip state={t.priority} /> },
  { label: 'Status', render: (t) => <StateChip state={t.status} /> },
  { label: 'SLA', render: (t) => <SlaChips t={t} /> },
  { label: 'Assigned to', render: (t) => t.assignedTo?.displayName ?? 'Unassigned' },
  { label: 'Updated', render: (t) => formatDateTime(t.updatedAt), nowrap: true },
];

/** Search-as-you-type customer picker (users:view). */
function CustomerPicker({ value, onChange }: { value: { id: string; name: string } | null; onChange: (c: { id: string; name: string } | null) => void }) {
  const [input, setInput] = useState('');
  const [q, setQ] = useState('');
  useEffect(() => {
    const t = setTimeout(() => setQ(input), 300);
    return () => clearTimeout(t);
  }, [input]);
  const list = useAdminQuery(['customer-picker', q], (token) => adminData.customers(token, { q, limit: 20, offset: 0 }), { keepPrevious: true });
  const options = (list.data?.items ?? []).map((c) => ({ id: c.id, name: c.displayName }));
  return (
    <Autocomplete
      sx={{ minWidth: 280 }}
      options={options}
      value={value}
      onChange={(_, v) => onChange(v)}
      inputValue={input}
      onInputChange={(_, v) => setInput(v)}
      filterOptions={(x) => x}
      isOptionEqualToValue={(a, b) => a.id === b.id}
      getOptionLabel={(o) => o.name}
      getOptionKey={(o) => o.id}
      loading={list.isFetching}
      renderInput={(params) => <TextField {...params} label="Customer (optional)" placeholder="Search customers" />}
    />
  );
}

function NewTicketForm({ category: fixed, onClose }: { category: TicketCategory | null; onClose: () => void }) {
  const [category, setCategory] = useState<TicketCategory>(fixed ?? 'GENERAL');
  const [subject, setSubject] = useState('');
  const [priority, setPriority] = useState<TicketPriority>('NORMAL');
  const [booking, setBooking] = useState('');
  const [ground, setGround] = useState<{ id: string; name: string } | null>(null);
  const [customer, setCustomer] = useState<{ id: string; name: string } | null>(null);
  const [amount, setAmount] = useState('');
  const [body, setBody] = useState('');
  const needsBooking = category === 'BOOKING_DISPUTE' || category === 'PAYMENT_DISPUTE';
  const save = useAdminAction(
    (t, _: void) =>
      adminData.createTicket(t, {
        category,
        subject: subject.trim(),
        priority,
        bookingId: needsBooking ? booking.trim() : null,
        groundId: category === 'GROUND_COMPLAINT' ? (ground?.id ?? null) : null,
        customerId: needsBooking ? null : (customer?.id ?? null),
        disputedMinor: category === 'PAYMENT_DISPUTE' && amount.trim() ? Math.round(Number(amount) * 100) : null,
        body: body.trim(),
      }),
    onClose,
  );
  const valid =
    subject.trim().length >= 3 &&
    body.trim().length >= 1 &&
    (!needsBooking || booking.trim().length > 0) &&
    (category !== 'GROUND_COMPLAINT' || !!ground) &&
    (!amount.trim() || Number(amount) >= 0);
  return (
    <Card sx={{ p: 2, mb: 2 }} component="section" aria-label="New ticket">
      <Typography variant="h3" sx={{ mb: 2 }}>
        Log a {fixed ? CATEGORY_LABELS[fixed].toLowerCase() : 'ticket'}
      </Typography>
      <Stack spacing={2}>
        <Stack direction={{ xs: 'column', md: 'row' }} spacing={2}>
          {!fixed && <CodeSelect label="Category" value={category} options={TICKET_CATEGORIES} labels={CATEGORY_LABELS} onChange={(v) => setCategory(v ?? 'GENERAL')} minWidth={200} />}
          <TextField label="Subject" value={subject} onChange={(e) => setSubject(e.target.value)} slotProps={{ htmlInput: { maxLength: 120 } }} sx={{ flex: 1 }} />
          <CodeSelect label="Priority" value={priority} options={TICKET_PRIORITIES} onChange={(v) => setPriority(v ?? 'NORMAL')} minWidth={140} />
        </Stack>
        <Stack direction={{ xs: 'column', md: 'row' }} spacing={2} sx={{ alignItems: { md: 'flex-start' } }}>
          {needsBooking && (
            <TextField label="Booking ID or DEMO- reference" value={booking} onChange={(e) => setBooking(e.target.value)} sx={{ minWidth: 360 }} helperText="The customer is taken from the booking" />
          )}
          {category === 'GROUND_COMPLAINT' && <GroundPicker value={ground} onChange={setGround} />}
          {!needsBooking && <CustomerPicker value={customer} onChange={setCustomer} />}
          {category === 'PAYMENT_DISPUTE' && (
            <TextField label="Amount in dispute (₹, optional)" type="number" value={amount} onChange={(e) => setAmount(e.target.value)} slotProps={{ htmlInput: { min: 0, step: 0.01 } }} />
          )}
        </Stack>
        {category === 'PAYMENT_DISPUTE' && <Alert severity="info">{NO_REFUND}</Alert>}
        <TextField label="What the customer reported" value={body} onChange={(e) => setBody(e.target.value)} multiline minRows={3} slotProps={{ htmlInput: { maxLength: 4000 } }} />
      </Stack>
      {save.isError && (
        <Alert severity="error" sx={{ mt: 2 }}>
          {errorMessage(save.error)}
        </Alert>
      )}
      <Stack direction="row" spacing={2} sx={{ mt: 2 }}>
        <Button variant="contained" disabled={!valid || save.isPending} onClick={() => save.mutate()}>
          Log ticket
        </Button>
        <Button onClick={onClose} disabled={save.isPending}>
          Cancel
        </Button>
      </Stack>
    </Card>
  );
}

function TicketsList({ category, id, title, description }: { category: TicketCategory | null; id: string; title: string; description: string }) {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const viewParam = pick('view', ['OPEN', 'DONE', 'ALL'] as const) ?? 'OPEN';
  const view = viewParam === 'ALL' ? null : viewParam;
  const filterCategory = category ?? pick<TicketCategory>('category', TICKET_CATEGORIES);
  const queue = category ? null : pick('queue', ['OVERDUE', 'ESCALATED'] as const);
  const list = useAdminQuery(['support-tickets', { filterCategory, view, q, queue, limit, page }], (t) => adminData.supportTickets(t, { category: filterCategory, view, q, queue, limit, offset }), { keepPrevious: true });
  const [adding, setAdding] = useState(false);
  return (
    <>
      <PageHeader
        title={title}
        screenId={id}
        description={description}
        actions={list.data?.canManage && !adding ? <Button variant="contained" onClick={() => setAdding(true)}>Log {category ? CATEGORY_LABELS[category].toLowerCase() : 'ticket'}</Button> : undefined}
      />
      {category === 'PAYMENT_DISPUTE' && <Alert severity="info" sx={{ mb: 2 }}>{NO_REFUND}</Alert>}
      {adding && <NewTicketForm category={category} onClose={() => setAdding(false)} />}
      <DataTable
        label={title}
        query={list}
        columns={ticketColumns}
        rowKey={(t) => t.id}
        empty={q ? 'No tickets match this search.' : view === 'OPEN' ? 'Nothing open. Good work.' : 'No tickets yet.'}
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Subject, customer, SUP- or DEMO- reference" />
            <CodeSelect label="Show" value={viewParam} options={['OPEN', 'DONE', 'ALL'] as const} labels={{ OPEN: 'Open', DONE: 'Resolved and closed', ALL: 'All' }} onChange={(v) => update({ view: v === 'OPEN' ? null : v, page: null })} />
            {!category && <CodeSelect label="Category" value={filterCategory} options={TICKET_CATEGORIES} labels={CATEGORY_LABELS} allLabel="All" onChange={(v) => update({ category: v, page: null })} />}
            {!category && <CodeSelect label="Queue" value={queue} options={['OVERDUE', 'ESCALATED'] as const} labels={{ OVERDUE: 'Overdue', ESCALATED: 'Escalated' }} allLabel="All tickets" onChange={(v) => update({ queue: v, page: null })} />}
          </>
        }
      />
    </>
  );
}

/** ADM-084. */
export const TicketsPage = () => (
  <TicketsList category={null} id="ADM-084" title="Support tickets" description="Every ticket and dispute, open ones first by priority. Customers open requests in the app; admins log the ones that arrive by phone or email. The Overdue and Escalated queues list open tickets oldest first." />
);
/** ADM-086. */
export const BookingDisputesPage = () => (
  <TicketsList category="BOOKING_DISPUTE" id="ADM-086" title="Booking disputes" description="Disagreements about a booking: the slot, the ground on the day, or a cancellation. Bookings themselves are not changed from here." />
);
/** ADM-087. */
export const PaymentDisputesPage = () => (
  <TicketsList category="PAYMENT_DISPUTE" id="ADM-087" title="Payment disputes" description="Disagreements about a booking's payment, with the amount in question." />
);
/** ADM-088. */
export const GroundComplaintsPage = () => (
  <TicketsList category="GROUND_COMPLAINT" id="ADM-088" title="Ground complaints" description="Complaints about a ground's condition, facilities or staff." />
);

// ---------- ADM-083 dashboard ----------

/** ADM-083. */
export function SupportDashboardPage() {
  const dash = useAdminQuery(['support-dashboard'], (t) => adminData.supportDashboard(t));
  const d = dash.data;
  return (
    <>
      <PageHeader title="Support dashboard" screenId="ADM-083" description="Open tickets and disputes, what needs attention first, and review moderation." />
      <Loaded query={dash}>
        {(data) => (
          <Stack spacing={3}>
            <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr 1fr', md: 'repeat(4, 1fr)' } }}>
              {TICKET_CATEGORIES.map((c) => (
                <Card key={c} sx={{ p: 2 }}>
                  <Link component={RouterLink} to={CATEGORY_PATHS[c]} underline="hover">
                    <Typography variant="body2">{CATEGORY_LABELS[c]}</Typography>
                  </Link>
                  <Typography variant="h2">{formatCount(data.byCategory[c].open)} open</Typography>
                  <Typography variant="caption" color="text.secondary">
                    {data.byCategory[c].urgent} high or urgent · {data.byCategory[c].resolved7d} resolved in 7 days
                  </Typography>
                </Card>
              ))}
            </Box>
            <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr 1fr', md: 'repeat(4, 1fr)' } }}>
              <StatTile label="Unassigned open tickets" value={formatCount(data.unassigned)} />
              <StatTile label="Assigned to me" value={formatCount(data.mine)} />
              <StatTile label="Oldest open since" value={data.oldestOpenAt ? formatDateTime(data.oldestOpenAt) : '—'} />
              <StatTile label="Median time to resolve (30 days)" value={data.medianResolutionHours === null ? '—' : `${data.medianResolutionHours} h`} />
            </Box>
            <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr 1fr', md: 'repeat(3, 1fr)' } }}>
              <Card sx={{ p: 2 }}>
                <Link component={RouterLink} to="/support/tickets?queue=OVERDUE" underline="hover"><Typography variant="body2">Overdue (past an SLA target)</Typography></Link>
                <Typography variant="h2" color={data.overdue ? 'error' : undefined}>{formatCount(data.overdue)}</Typography>
              </Card>
              <Card sx={{ p: 2 }}>
                <Link component={RouterLink} to="/support/tickets?queue=ESCALATED" underline="hover"><Typography variant="body2">Escalated</Typography></Link>
                <Typography variant="h2">{formatCount(data.escalated)}</Typography>
              </Card>
              <StatTile label="Open requests from the app" value={formatCount(data.fromApp)} />
            </Box>
            <Section title="By status">
              <Stack direction="row" spacing={1} sx={{ flexWrap: 'wrap', gap: 1 }}>
                {TICKET_STATUSES.map((s) => (
                  <StateChip key={s} state={s} label={`${humanize(s)}: ${formatCount(data.byStatus[s])}`} />
                ))}
                <Link component={RouterLink} to="/support/reviews?view=HIDDEN" underline="hover" sx={{ ml: 2 }}>
                  {formatCount(data.hiddenReviews)} hidden reviews
                </Link>
              </Stack>
            </Section>
            <Section title="Recently updated open tickets">
              <DataTable label="Recent tickets" query={{ data: data.recent, isFetching: false, isError: false, isSuccess: true, error: null }} columns={ticketColumns} rowKey={(t) => t.id} empty="Nothing open." />
            </Section>
          </Stack>
        )}
      </Loaded>
      {d && !d.canManage && (
        <Typography variant="body2" color="text.secondary" sx={{ mt: 2 }}>
          You can view support. Handling tickets needs support:manage.
        </Typography>
      )}
    </>
  );
}

// ---------- ADM-085 ticket detail ----------

function UpdatePanel({ ticket }: { ticket: TicketDetail }) {
  const assignees = useAdminQuery(['support-assignees'], (t) => adminData.supportAssignees(t));
  const [status, setStatus] = useState<TicketStatus>(ticket.status);
  const [priority, setPriority] = useState<TicketPriority>(ticket.priority);
  const [assignee, setAssignee] = useState(ticket.assignedTo?.id ?? '');
  const [resolution, setResolution] = useState(ticket.resolution ?? '');
  useEffect(() => {
    setStatus(ticket.status);
    setPriority(ticket.priority);
    setAssignee(ticket.assignedTo?.id ?? '');
    setResolution(ticket.resolution ?? '');
  }, [ticket.version, ticket.status, ticket.priority, ticket.assignedTo?.id, ticket.resolution]);
  const save = useAdminAction((t, _: void) =>
    adminData.updateTicket(t, ticket.id, { version: ticket.version, status, priority, assigneeId: assignee || null, resolution: resolution.trim() || null }),
  );
  const done = status === 'RESOLVED' || status === 'CLOSED';
  const options = [...(assignees.data ?? [])];
  if (ticket.assignedTo && !options.some((o) => o.id === ticket.assignedTo!.id)) options.push(ticket.assignedTo);
  const valid = !done || resolution.trim().length >= 3;
  return (
    <Section title="Handle">
      <Stack spacing={2}>
        <Stack direction={{ xs: 'column', md: 'row' }} spacing={2}>
          <CodeSelect label="Status" value={status} options={TICKET_STATUSES} onChange={(v) => setStatus(v ?? ticket.status)} />
          <CodeSelect label="Priority" value={priority} options={TICKET_PRIORITIES} onChange={(v) => setPriority(v ?? ticket.priority)} minWidth={140} />
          <TextField select label="Assigned to" value={assignee} onChange={(e) => setAssignee(e.target.value)} sx={{ minWidth: 220 }}>
            <MenuItem value="">Unassigned</MenuItem>
            {options.map((o) => (
              <MenuItem key={o.id} value={o.id}>
                {o.displayName}
              </MenuItem>
            ))}
          </TextField>
        </Stack>
        {done && (
          <TextField label="Resolution (required)" value={resolution} onChange={(e) => setResolution(e.target.value)} multiline minRows={2} slotProps={{ htmlInput: { maxLength: 1000 } }} helperText={status === 'CLOSED' ? 'Closed tickets cannot be reopened.' : 'A resolved ticket can be reopened.'} />
        )}
        {save.isError && <Alert severity="error">{errorMessage(save.error)}</Alert>}
        <Box>
          <Button variant="contained" disabled={!valid || save.isPending} onClick={() => save.mutate()}>
            Save changes
          </Button>
        </Box>
      </Stack>
    </Section>
  );
}

function AddMessage({ ticket }: { ticket: TicketDetail }) {
  const [kind, setKind] = useState<Exclude<MessageKind, 'EVENT' | 'OWNER'>>('NOTE');
  const [body, setBody] = useState('');
  const add = useAdminAction((t, _: void) => adminData.addTicketMessage(t, ticket.id, kind, body.trim()), () => setBody(''));
  return (
    <Stack spacing={2} sx={{ mt: 2 }}>
      <Stack direction={{ xs: 'column', md: 'row' }} spacing={2}>
        <CodeSelect label="Type" value={kind} options={['NOTE', 'CUSTOMER', 'REPLY'] as const} labels={KIND_LABELS} onChange={(v) => setKind(v ?? 'NOTE')} minWidth={220} />
        <TextField label="Message" value={body} onChange={(e) => setBody(e.target.value)} multiline minRows={2} fullWidth slotProps={{ htmlInput: { maxLength: 4000 } }} sx={{ flex: 1, minWidth: 240 }} helperText={kind === 'REPLY' ? (ticket.channel === 'APP' ? 'The customer sees this reply in the app and gets a notification.' : 'Log a reply you gave by phone or email. Nothing is sent from here.') : kind === 'NOTE' ? 'Internal: never shown to the customer.' : undefined} />
      </Stack>
      {add.isError && <Alert severity="error">{errorMessage(add.error)}</Alert>}
      <Box>
        <Button variant="outlined" disabled={!body.trim() || add.isPending} onClick={() => add.mutate()}>
          Add to thread
        </Button>
      </Box>
    </Stack>
  );
}

function FlagPanel({ ticket }: { ticket: TicketDetail }) {
  const [escalated, setEscalated] = useState(ticket.escalated);
  const [recommendation, setRecommendation] = useState<Recommendation | null>(ticket.recommendation);
  const [amount, setAmount] = useState(ticket.recommendedMinor !== null ? String(ticket.recommendedMinor / 100) : '');
  useEffect(() => {
    setEscalated(ticket.escalated);
    setRecommendation(ticket.recommendation);
    setAmount(ticket.recommendedMinor !== null ? String(ticket.recommendedMinor / 100) : '');
  }, [ticket.version, ticket.escalated, ticket.recommendation, ticket.recommendedMinor]);
  const partial = recommendation === 'REFUND_PARTIAL';
  const minor = partial && amount.trim() ? Math.round(Number(amount) * 100) : null;
  const save = useAdminAction((t, _: void) =>
    adminData.flagTicket(t, ticket.id, { version: ticket.version, escalated, recommendation, recommendedMinor: minor }),
  );
  const valid = !partial || (minor !== null && Number.isFinite(minor) && minor >= 0);
  return (
    <Section title="Escalation and recommendation">
      <Stack spacing={2}>
        <FormControlLabel control={<Checkbox checked={escalated} onChange={(e) => setEscalated(e.target.checked)} />} label="Escalated (needs a senior decision)" />
        {ticket.category !== 'GENERAL' && (
          <Stack direction={{ xs: 'column', md: 'row' }} spacing={2}>
            <CodeSelect label="Recommendation" value={recommendation} options={RECOMMENDATIONS} labels={RECOMMENDATION_LABELS} allLabel="None" onChange={(v) => setRecommendation(v)} minWidth={220} />
            {partial && <TextField label="Amount (₹)" value={amount} onChange={(e) => setAmount(e.target.value)} type="number" slotProps={{ htmlInput: { min: 0, step: '0.01' } }} />}
          </Stack>
        )}
        <Alert severity="info">A recommendation is recorded for the finance team. Nothing is refunded from support; refunds stay disabled until their release gate is met.</Alert>
        {save.isError && <Alert severity="error">{errorMessage(save.error)}</Alert>}
        <Box>
          <Button variant="outlined" disabled={!valid || save.isPending} onClick={() => save.mutate()}>
            Save escalation
          </Button>
        </Box>
      </Stack>
    </Section>
  );
}

/** ADM-085. */
export function TicketDetailPage() {
  const { ticketId = '' } = useParams();
  const ticket = useAdminQuery(['support-ticket', ticketId], (t) => adminData.supportTicket(t, ticketId));
  return (
    <>
      <Crumbs items={[['Support tickets', '/support/tickets'], [ticket.data?.ref ?? 'Ticket']]} />
      <PageHeader title={ticket.data ? `${ticket.data.ref}: ${ticket.data.subject}` : 'Ticket details'} screenId="ADM-085" />
      <Loaded query={ticket}>
        {(t) => (
          <Stack spacing={3}>
            <Section title="Details">
              <Box sx={grid}>
                <KeyValue label="Category">{CATEGORY_LABELS[t.category]}</KeyValue>
                <KeyValue label="Source">{t.channel === 'APP' ? `Customer app (${humanize(t.topic ?? 'OTHER')})` : 'Logged by an admin'}</KeyValue>
                <KeyValue label="SLA"><SlaChips t={t} /></KeyValue>
                <KeyValue label="First response">{t.sla.firstResponseAt ? formatDateTime(t.sla.firstResponseAt) : `Due ${formatDateTime(t.sla.firstResponseDueAt)}`}{t.sla.firstResponseBreached ? ' (late)' : ''}</KeyValue>
                <KeyValue label="Resolution due">{formatDateTime(t.sla.resolutionDueAt)}{t.sla.resolutionBreached ? ' (late)' : ''}</KeyValue>
                {t.recommendation && <KeyValue label="Recommendation (recorded only)">{RECOMMENDATION_LABELS[t.recommendation]}{t.recommendedMinor !== null ? ` · ${formatMoney(t.recommendedMinor)}` : ''}</KeyValue>}
                <KeyValue label="Status"><StateChip state={t.status} /></KeyValue>
                <KeyValue label="Priority"><StateChip state={t.priority} /></KeyValue>
                <KeyValue label="Customer">{t.customer?.displayName ?? '—'}</KeyValue>
                <KeyValue label="Contact (masked)">{t.contact ? [t.contact.phone, t.contact.email].filter(Boolean).join(' · ') || '—' : '—'}</KeyValue>
                <KeyValue label="Assigned to">{t.assignedTo?.displayName ?? 'Unassigned'}</KeyValue>
                <KeyValue label="Logged">{`${formatDateTime(t.createdAt)}${t.createdBy ? ` by ${t.createdBy}` : ''}`}</KeyValue>
                <KeyValue label="Updated">{formatDateTime(t.updatedAt)}</KeyValue>
                {t.resolvedAt && <KeyValue label="Resolved">{formatDateTime(t.resolvedAt)}</KeyValue>}
                {t.resolution && <KeyValue label="Resolution">{t.resolution}</KeyValue>}
              </Box>
            </Section>
            {(t.booking || t.ground || t.payment) && (
              <Section title="Related">
                <Box sx={grid}>
                  {t.booking && (
                    <KeyValue label="Booking">
                      <Link component={RouterLink} to={`/bookings/${t.booking.id}`} underline="hover">
                        {t.booking.ref}
                      </Link>
                      <Typography variant="body2" color="text.secondary">
                        {t.booking.ground.name ?? '—'} · {formatMatchTime(t.booking.startsAt, t.booking.endsAt)} · <StatusChip status={t.booking.status} />
                      </Typography>
                    </KeyValue>
                  )}
                  {t.ground && <KeyValue label="Ground"><Link component={RouterLink} to={`/grounds/${t.ground.id}`} underline="hover">{t.ground.name}</Link></KeyValue>}
                  {t.payment && (
                    <KeyValue label="Payment (read-only)">
                      {formatMoney(t.payment.amountMinor)} · {humanize(t.payment.status)}
                      <Typography variant="caption" color="text.secondary" component="div" sx={{ fontFamily: 'monospace' }}>
                        {t.payment.providerOrderId}
                      </Typography>
                    </KeyValue>
                  )}
                  {t.disputedMinor !== null && <KeyValue label="Amount in dispute">{formatMoney(t.disputedMinor)}</KeyValue>}
                </Box>
                {t.category === 'PAYMENT_DISPUTE' && <Alert severity="info" sx={{ mt: 2 }}>{NO_REFUND}</Alert>}
              </Section>
            )}
            <Section title="Thread">
              <Stack spacing={1.5}>
                {t.thread.map((m) => (
                  <Box key={m.id} sx={{ borderLeft: 3, borderColor: m.kind === 'EVENT' ? 'divider' : m.kind === 'NOTE' ? 'warning.main' : 'primary.main', pl: 1.5 }}>
                    <Typography variant="caption" color="text.secondary">
                      {KIND_LABELS[m.kind]} · {m.author.displayName} · {formatDateTime(m.createdAt)}
                    </Typography>
                    <Typography variant="body2" sx={{ whiteSpace: 'pre-wrap', fontStyle: m.kind === 'EVENT' ? 'italic' : undefined }}>
                      {m.body}
                    </Typography>
                  </Box>
                ))}
              </Stack>
              {t.canManage && t.status !== 'CLOSED' && <AddMessage ticket={t} />}
            </Section>
            {t.canManage && t.status !== 'CLOSED' && <UpdatePanel ticket={t} />}
            {t.canManage && t.status !== 'CLOSED' && <FlagPanel ticket={t} />}
            {t.status === 'CLOSED' && <Typography color="text.secondary">This ticket is closed and can no longer be changed.</Typography>}
          </Stack>
        )}
      </Loaded>
    </>
  );
}

// ---------- ADM-089 review moderation ----------

/** ADM-089. */
export function ReviewModerationPage() {
  const { limit, page, offset, update, pick } = useListParams();
  const view = pick('view', ['VISIBLE', 'HIDDEN'] as const);
  const ratingParam = pick('rating', ['1', '2', '3', '4', '5'] as const);
  const rating = ratingParam ? Number(ratingParam) : null;
  const list = useAdminQuery(['support-reviews', { view, rating, limit, page }], (t) => adminData.supportReviews(t, { view, rating, limit, offset }), { keepPrevious: true });
  const [target, setTarget] = useState<Review | null>(null);
  const hide = !target?.hidden;
  const moderate = useAdminAction((t, reason: string) => adminData.moderateReview(t, target!, hide ? 'HIDE' : 'RESTORE', reason), () => setTarget(null));
  const canManage = list.data?.canManage ?? false;
  const columns: Column<Review>[] = [
    { label: 'Rating', render: (r) => `${'★'.repeat(r.rating)}${'☆'.repeat(5 - r.rating)}`, nowrap: true },
    { label: 'Review', render: (r) => r.body ?? <Typography color="text.secondary">No text</Typography> },
    { label: 'Customer', render: (r) => r.customer?.displayName ?? '—' },
    { label: 'Ground', render: (r) => r.booking?.ground.name ?? '—' },
    { label: 'Status', render: (r) => <StateChip state={r.hidden ? 'HIDDEN' : 'PUBLISHED'} label={r.hidden ? 'Hidden' : humanize(r.status)} /> },
    {
      label: 'Last moderation',
      render: (r) => (r.lastModeration ? `${humanize(r.lastModeration.action)}: ${r.lastModeration.reason} (${r.lastModeration.by ?? 'admin'}, ${formatDateTime(r.lastModeration.at)})` : '—'),
    },
    ...(canManage
      ? [{ label: '', align: 'right' as const, render: (r: Review) => <Button size="small" color={r.hidden ? 'primary' : 'warning'} onClick={() => setTarget(r)}>{r.hidden ? 'Restore' : 'Hide'}</Button> }]
      : []),
  ];
  return (
    <>
      <PageHeader title="Reviews and ratings moderation" screenId="ADM-089" description="Customer reviews of grounds. Hiding or restoring one needs a reason and is recorded in the audit log." />
      <DataTable
        label="Reviews"
        query={list}
        columns={columns}
        rowKey={(r) => r.id}
        empty="No reviews match. Customers cannot write reviews in the app yet."
        pagination={{ page, limit, update }}
        filters={
          <>
            <CodeSelect label="Show" value={view} options={['VISIBLE', 'HIDDEN'] as const} allLabel="All" onChange={(v) => update({ view: v, page: null })} />
            <CodeSelect label="Rating" value={ratingParam} options={['1', '2', '3', '4', '5'] as const} labels={{ '1': '1 star', '2': '2 stars', '3': '3 stars', '4': '4 stars', '5': '5 stars' }} allLabel="Any" onChange={(v) => update({ rating: v, page: null })} minWidth={140} />
          </>
        }
      />
      {list.data && !canManage && (
        <Typography variant="body2" color="text.secondary" sx={{ mt: 2 }}>
          You can view reviews. Hiding or restoring them needs support:manage.
        </Typography>
      )}
      <ConfirmDialog
        open={!!target}
        title={hide ? 'Hide this review?' : 'Restore this review?'}
        text={hide ? 'It stays stored and can be restored later.' : 'It goes back to the status it had before it was hidden.'}
        confirmLabel={hide ? 'Hide review' : 'Restore review'}
        color={hide ? 'warning' : 'primary'}
        reason="required"
        pending={moderate.isPending}
        error={moderate.error}
        onConfirm={(r) => moderate.mutate(r ?? '')}
        onClose={() => {
          moderate.reset();
          setTarget(null);
        }}
      />
    </>
  );
}
