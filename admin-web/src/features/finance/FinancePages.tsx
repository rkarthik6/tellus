/**
 * Finance, ADM-051–065. Read-only: live refunds, payouts and settlements are not authorised, and finance
 * configuration is changed by two PostgreSQL logins (maker and checker), never from the admin web.
 * Data: backend/database/admin_finance.sql (0036) and the document gateways of finance_r16.sql (0032).
 */
import { useState, type ReactNode } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import {
  Alert,
  Box,
  Button,
  Chip,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  Link,
  MenuItem,
  Stack,
  Tab,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableRow,
  Tabs,
  TextField,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { BarList, ColumnChart, dayLabel } from '../../components/charts';
import { DateRangeFields } from '../../components/DateRangeFields';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import type { ApprovalKind, PaymentOrder, PaymentView, RefundRow, Settlement } from '../../types/finance';
import { formatCount, formatDateTime, formatMoney, humanize } from '../../utils/format';
import { Crumbs, DataTable, grid, KeyValue, Loaded, Section, useAdminQuery, type Column } from '../partners/ui';

const READ_ONLY = 'Read-only. Live refunds, payouts and settlements are not authorised until their release gates are met.';
const pct = (bps: number | null | undefined) => (bps === null || bps === undefined ? '—' : `${(bps / 100).toFixed(2)}%`);

function useRange() {
  const { params, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));
  return { from, to, fields: <DateRangeFields from={from} to={to} onChange={(c) => update({ ...c, page: null })} /> };
}

/** Owner organization picker for the per-owner screens (059, 064, 065). Stored in the URL as ?org=. */
function useOwner(required: boolean) {
  const { params, update } = useListParams();
  const owners = useAdminQuery(['finance-owners'], (t) => adminData.financeOwners(t));
  const org = params.get('org') ?? (required ? (owners.data?.[0]?.id ?? null) : null);
  const picker = (
    <TextField select label="Ground owner" value={org ?? ''} onChange={(e) => update({ org: e.target.value || null, page: null })} sx={{ minWidth: 240 }}>
      {!required && <MenuItem value="">All owners</MenuItem>}
      {(owners.data ?? []).map((o) => (
        <MenuItem key={o.id} value={o.id}>
          {o.name}
        </MenuItem>
      ))}
    </TextField>
  );
  return { org, picker, none: owners.isSuccess && owners.data.length === 0 };
}

// ---------- 051 dashboard ----------

export function FinanceDashboardPage() {
  const { from, to, fields } = useRange();
  const o = useAdminQuery(['finance-overview', { from, to }], (t) => adminData.financeOverview(t, { from, to }), { keepPrevious: true });
  const d = o.data;
  return (
    <>
      <PageHeader title="Financial dashboard" screenId="ADM-051" description="Payments and refunds for bookings made in the period (India dates; payments are dated by their booking). Amounts in rupees." />
      <Alert severity="info" sx={{ mb: 2 }}>{READ_ONLY}</Alert>
      <Stack direction="row" spacing={2} sx={{ mb: 2, flexWrap: 'wrap' }}>{fields}</Stack>
      <Box sx={{ ...grid, mb: 2 }}>
        <StatTile label="Captured" value={formatMoney(d?.totals.capturedMinor)} loading={o.isLoading} hint={d && `${formatCount(d.totals.paid)} paid orders`} />
        <StatTile label="Refunded" value={formatMoney(d?.totals.refundedMinor)} loading={o.isLoading} />
        <StatTile label="Net" value={formatMoney(d?.totals.netMinor)} loading={o.isLoading} />
        <StatTile label="Failed payments" value={d ? formatCount(d.totals.failed) : ''} loading={o.isLoading} hint={<Link component={RouterLink} to="/finance/payments/failed">View</Link>} />
        <StatTile label="Awaiting payment" value={d ? formatCount(d.totals.pending) : ''} loading={o.isLoading} />
        <StatTile label="Settlements" value={d ? formatCount(d.settlements.count) : ''} loading={o.isLoading} hint={d && formatMoney(d.settlements.amountMinor)} />
      </Box>
      <Loaded query={o}>
        {(x) => (
          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', md: '2fr 1fr' } }}>
            <Section title="Captured per day">
              <ColumnChart
                columns={x.byDay.map((b) => ({ key: b.date, label: dayLabel(b.date), value: b.capturedMinor }))}
                caption="Captured amount per day"
                labelHeader="Day"
                valueHeader="Captured"
                format={formatMoney}
              />
            </Section>
            <Stack spacing={2}>
              <Section title="Top grounds">
                <BarList rows={x.topGrounds.map((g) => ({ key: g.name, label: g.name, value: g.capturedMinor }))} label="Top grounds by captured amount" format={formatMoney} />
              </Section>
              <Section title="Refunds by status">
                {Object.keys(x.refundsByStatus).length === 0 ? (
                  <Typography color="text.secondary">No refunds yet.</Typography>
                ) : (
                  <Stack direction="row" spacing={1} sx={{ flexWrap: 'wrap', gap: 1 }}>
                    {Object.entries(x.refundsByStatus).map(([s, n]) => (
                      <Chip key={s} label={`${humanize(s)}: ${n}`} component={RouterLink} to={`/finance/refunds?status=${s}`} clickable />
                    ))}
                  </Stack>
                )}
              </Section>
            </Stack>
          </Box>
        )}
      </Loaded>
    </>
  );
}

// ---------- 052 / 054 payments ----------

const paymentColumns: Column<PaymentOrder>[] = [
  { label: 'Created', render: (p) => <Link component={RouterLink} to={`/finance/payments/${p.id}`} underline="hover">{formatDateTime(p.createdAt)}</Link>, nowrap: true },
  { label: 'Customer', render: (p) => p.customer.displayName },
  { label: 'Ground', render: (p) => p.ground.name ?? '—' },
  { label: 'Owner', render: (p) => p.owner.name ?? '—' },
  { label: 'Outcome', render: (p) => <StatusChip status={p.outcome} /> },
  { label: 'Booking', render: (p) => <StatusChip status={p.booking.status} /> },
  { label: 'Amount', render: (p) => formatMoney(p.amountMinor), align: 'right' },
  { label: 'Refunded', render: (p) => (p.refundedMinor ? formatMoney(p.refundedMinor) : '—'), align: 'right' },
];

function PaymentList({ id, title, description, fixed }: { id: string; title: string; description: string; fixed?: PaymentView }) {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const view = fixed ?? pick<PaymentView>('view', ['ALL', 'PAID', 'FAILED', 'PENDING']) ?? 'ALL';
  const { from, to, fields } = useRange();
  const list = useAdminQuery(['payments', { q, view, from, to, limit, page }], (t) => adminData.payments(t, { q, view, from, to, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader title={title} screenId={id} description={description} />
      <DataTable
        label={title}
        query={list}
        columns={paymentColumns}
        rowKey={(p) => p.id}
        empty="No payments match these filters."
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Customer, ground, owner, order or booking ID" />
            {!fixed && (
              <TextField select label="Outcome" value={view} onChange={(e) => update({ view: e.target.value === 'ALL' ? null : e.target.value, page: null })} sx={{ minWidth: 160 }}>
                {(['ALL', 'PAID', 'FAILED', 'PENDING'] as const).map((v) => (
                  <MenuItem key={v} value={v}>
                    {v === 'ALL' ? 'All' : humanize(v)}
                  </MenuItem>
                ))}
              </TextField>
            )}
            {fields}
          </>
        }
      />
      {list.data && list.data.total > 0 && (
        <Typography variant="body2" color="text.secondary" sx={{ mt: 1 }}>
          {formatCount(list.data.total)} orders, {formatMoney(list.data.sumMinor)} ordered in total.
        </Typography>
      )}
    </>
  );
}

export const PaymentsPage = () => (
  <PaymentList id="ADM-052" title="Payment transactions" description="Payment orders for bookings, newest first. Simulated payments in development; live payments are disabled." />
);
export const FailedPaymentsPage = () => (
  <PaymentList
    id="ADM-054"
    title="Failed payments"
    fixed="FAILED"
    description="Orders whose payment failed, or whose booking expired or was cancelled before payment. Customers were not charged."
  />
);

/** ADM-053. */
export function PaymentDetailPage() {
  const { paymentId = '' } = useParams();
  const p = useAdminQuery(['payment', paymentId], (t) => adminData.payment(t, paymentId));
  return (
    <>
      <Crumbs items={[['Payment transactions', '/finance/payments'], ['Payment details']]} />
      <PageHeader title="Payment details" screenId="ADM-053" description="Opening a payment is recorded in the audit log." />
      <Loaded query={p}>
        {(x) => (
          <Stack spacing={2}>
            <Section title="Order" action={<StatusChip status={x.outcome} />}>
              <Box sx={grid}>
                <KeyValue label="Amount">{formatMoney(x.amountMinor)}</KeyValue>
                <KeyValue label="Captured">{formatMoney(x.capturedMinor)}</KeyValue>
                <KeyValue label="Refunded">{formatMoney(x.refundedMinor)}</KeyValue>
                <KeyValue label="Order status">{humanize(x.status)}</KeyValue>
                <KeyValue label="Provider order">{x.providerOrderId}</KeyValue>
                <KeyValue label="Created">{formatDateTime(x.createdAt)}</KeyValue>
                <KeyValue label="Booking">
                  <Link component={RouterLink} to={`/bookings/${x.booking.id}`}>{humanize(x.booking.status)}</Link>
                </KeyValue>
                <KeyValue label="Customer">
                  <Link component={RouterLink} to={`/users/${x.customer.id}`}>{x.customer.displayName}</Link>
                </KeyValue>
                <KeyValue label="Ground and owner">{`${x.ground.name ?? '—'} · ${x.owner.name ?? '—'}`}</KeyValue>
              </Box>
            </Section>
            <Section title="Attempts">
              <SimpleTable
                label="Payment attempts"
                head={['Status', 'Provider payment', 'Amount']}
                rows={x.attemptList.map((a) => [<StatusChip key="s" status={a.status} />, a.providerPaymentId ?? '—', formatMoney(a.amountMinor)])}
                empty="No payment attempt was made."
              />
            </Section>
            <Section title="Payments and provider events">
              <SimpleTable
                label="Payments"
                head={['Payment', 'Captured', 'Refunded', 'Events']}
                rows={x.payments.map((pm) => [pm.id.slice(0, 8), formatMoney(pm.capturedMinor), formatMoney(pm.refundedMinor), pm.events.length ? pm.events.map((e) => `${humanize(e.type)} ${formatDateTime(e.at)}`).join(', ') : 'None recorded'])}
                empty="Nothing captured."
              />
            </Section>
            <Section title="Refunds">
              <SimpleTable
                label="Refunds for this payment"
                head={['Refund', 'Status', 'Amount']}
                rows={x.refunds.map((r) => [<Link key="l" component={RouterLink} to={`/finance/refunds/${r.id}`}>{formatDateTime(r.requestedAt ?? r.updatedAt)}</Link>, <StatusChip key="s" status={r.status} />, formatMoney(r.amountMinor)])}
                empty="No refunds."
              />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

function SimpleTable({ label, head, rows, empty }: { label: string; head: string[]; rows: ReactNode[][]; empty: string }) {
  if (rows.length === 0) return <Typography color="text.secondary">{empty}</Typography>;
  return (
    <Table size="small" aria-label={label}>
      <TableHead>
        <TableRow>
          {head.map((h) => (
            <TableCell key={h}>{h}</TableCell>
          ))}
        </TableRow>
      </TableHead>
      <TableBody>
        {rows.map((r, i) => (
          <TableRow key={i}>
            {r.map((c, j) => (
              <TableCell key={j}>{c}</TableCell>
            ))}
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}

// ---------- 055 / 056 refunds ----------

const refundColumns: Column<RefundRow>[] = [
  { label: 'Requested', render: (r) => <Link component={RouterLink} to={`/finance/refunds/${r.id}`} underline="hover">{formatDateTime(r.requestedAt ?? r.updatedAt)}</Link>, nowrap: true },
  { label: 'Customer', render: (r) => r.customer?.displayName ?? '—' },
  { label: 'Ground', render: (r) => r.ground ?? '—' },
  { label: 'Reason', render: (r) => r.reason ?? '—' },
  { label: 'Status', render: (r) => <StatusChip status={r.status} /> },
  { label: 'Amount', render: (r) => formatMoney(r.amountMinor), align: 'right' },
];

/** ADM-055. */
export function RefundsPage() {
  const { params, limit, page, offset, update } = useListParams();
  const status = params.get('status');
  const { from, to, fields } = useRange();
  const list = useAdminQuery(['refunds', { status, from, to, limit, page }], (t) => adminData.refunds(t, { status, from, to, limit, offset }), { keepPrevious: true });
  const statuses = Object.keys(list.data?.byStatus ?? {});
  return (
    <>
      <PageHeader
        title="Refund requests"
        screenId="ADM-055"
        description="Refunds created when customers cancel, with the latest provider status. SKIPPED means the provider was deliberately not called because live refunds are off; RECORDED means no provider event yet."
      />
      <DataTable
        label="Refunds"
        query={list}
        columns={refundColumns}
        rowKey={(r) => r.id}
        empty="No refunds match these filters."
        pagination={{ page, limit, update }}
        filters={
          <>
            <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 160 }}>
              <MenuItem value="">All</MenuItem>
              {[...new Set([...statuses, ...(status ? [status] : [])])].map((s) => (
                <MenuItem key={s} value={s}>
                  {humanize(s)} ({list.data?.byStatus[s] ?? 0})
                </MenuItem>
              ))}
            </TextField>
            {fields}
          </>
        }
      />
    </>
  );
}

/** ADM-056. */
export function RefundDetailPage() {
  const { refundId = '' } = useParams();
  const r = useAdminQuery(['refund', refundId], (t) => adminData.refund(t, refundId));
  return (
    <>
      <Crumbs items={[['Refund requests', '/finance/refunds'], ['Refund details']]} />
      <PageHeader title="Refund details" screenId="ADM-056" description="Opening a refund is recorded in the audit log." />
      <Alert severity="info" sx={{ mb: 2 }}>{READ_ONLY}</Alert>
      <Loaded query={r}>
        {(x) => (
          <Stack spacing={2}>
            <Section title="Refund" action={<StatusChip status={x.status} />}>
              <Box sx={grid}>
                <KeyValue label="Amount">{formatMoney(x.amountMinor)}</KeyValue>
                <KeyValue label="Requested">{formatDateTime(x.requestedAt)}</KeyValue>
                <KeyValue label="Reason">{x.reason}</KeyValue>
                <KeyValue label="Customer">{x.customer?.displayName}</KeyValue>
                <KeyValue label="Ground">{x.ground}</KeyValue>
                <KeyValue label="Booking">{x.booking && <Link component={RouterLink} to={`/bookings/${x.booking.id}`}>{humanize(x.booking.status)}</Link>}</KeyValue>
                <KeyValue label="Payment">{x.orderId && <Link component={RouterLink} to={`/finance/payments/${x.orderId}`}>Open payment</Link>}</KeyValue>
                <KeyValue label="Captured on the payment">{formatMoney(x.payment?.capturedMinor)}</KeyValue>
              </Box>
            </Section>
            <Section title="Provider events">
              <SimpleTable label="Refund events" head={['Status', 'At', 'Provider event']} rows={x.events.map((e) => [<StatusChip key="s" status={e.status} />, formatDateTime(e.at), e.providerEventId ?? '—'])} empty="No provider event yet." />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

// ---------- 057 / 062 approval queues ----------

function ApprovalQueuePage({ id, title, kinds, description }: { id: string; title: string; kinds: ApprovalKind[]; description: string }) {
  const [kind, setKind] = useState<ApprovalKind>(kinds[0]!);
  const q = useAdminQuery(['approvals', kind], (t) => adminData.approvals(t, kind));
  return (
    <>
      <PageHeader title={title} screenId={id} description={description} />
      {kinds.length > 1 && (
        <Tabs value={kind} onChange={(_, v: ApprovalKind) => setKind(v)} sx={{ mb: 2 }}>
          {kinds.map((k) => (
            <Tab key={k} value={k} label={k === 'PAYOUT_CHANGE' ? 'Bank account changes' : humanize(k) + 's'} />
          ))}
        </Tabs>
      )}
      <Loaded query={q}>
        {(x) => (
          <Stack spacing={2}>
            <Alert severity="warning">{x.disabledReason} Approve and reject are not available.</Alert>
            <Section title={`Waiting (${x.waiting.length})`}>
              <SimpleTable
                label="Waiting for a decision"
                head={['Owner', 'Status', 'Amount', 'Detail']}
                rows={x.waiting.map((w) => [
                  w.owner.name ?? '—',
                  <StatusChip key="s" status={w.status} />,
                  w.amountMinor !== undefined ? formatMoney(w.amountMinor) : '—',
                  w.periodFrom ? `${formatDateTime(w.periodFrom)} – ${formatDateTime(w.periodTo)}` : w.currentAccount ? `${w.currentAccount} → ${w.proposedReference ?? '—'}` : (w.requestedBy ?? '—'),
                ])}
                empty="Nothing is waiting."
              />
            </Section>
            <Section title="Decided">
              <SimpleTable
                label="Past decisions"
                head={['Decision', 'When', 'Maker', 'Checker']}
                rows={x.decided.map((d) => [<StatusChip key="s" status={d.decision} />, formatDateTime(d.decidedAt), d.maker ?? '—', d.checker ?? '—'])}
                empty="No decisions recorded."
              />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

export const RefundApprovalPage = () => (
  <ApprovalQueuePage id="ADM-057" title="Refund approval" kinds={['REFUND']} description="Refund requests that need a maker and a different checker. Shown for oversight." />
);
export const SettlementApprovalPage = () => (
  <ApprovalQueuePage
    id="ADM-062"
    title="Settlement approval"
    kinds={['SETTLEMENT', 'PAYOUT_CHANGE']}
    description="Owner settlements and bank-account changes that need maker-checker approval. Account numbers stay masked."
  />
);

// ---------- 058 commission configuration ----------

export function CommissionConfigPage() {
  const c = useAdminQuery(['finance-config'], (t) => adminData.financeConfig(t));
  return (
    <>
      <PageHeader
        title="Commission configuration"
        screenId="ADM-058"
        description="Commission agreements, GST and withholding rates, place-of-supply rules and policy switches. The real commission rate still needs business approval."
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Read-only here. These are changed by two different finance database logins (a maker and a checker), so no single admin can change money rules.
      </Alert>
      <Loaded query={c}>
        {(x) => (
          <Stack spacing={2}>
            <Section title="Commission agreements">
              {x.agreements.length === 0 ? (
                <Typography color="text.secondary">No commission agreement has been approved yet.</Typography>
              ) : (
                <SimpleTable
                  label="Commission agreements"
                  head={['Owner', 'Agreement', 'Version', 'Basis', 'Rate', 'Effective', 'Approved by']}
                  rows={x.agreements.flatMap((a) =>
                    a.versions.map((v) => [a.owner.name ?? '—', a.name, v.version, humanize(v.basis), v.rateBps !== null ? pct(v.rateBps) : formatMoney(v.fixedMinor), formatDateTime(v.effectiveFrom), v.approvedBy ?? 'Not approved']),
                  )}
                  empty="No versions."
                />
              )}
            </Section>
            <Section title="GST rates">
              <SimpleTable label="GST rates" head={['Category', 'SAC', 'Rate', 'From', 'To', 'Approved by']} rows={x.taxRates.map((t) => [t.categoryName ?? t.category ?? '—', t.sacCode ?? '—', pct(t.rateBps), t.effectiveFrom, t.effectiveTo ?? 'Open', t.approvedBy ?? 'Not approved'])} empty="No GST rate recorded." />
            </Section>
            <Section title="TCS and TDS">
              <SimpleTable label="Withholding rates" head={['Code', 'Rate', 'From', 'To', 'Approved by']} rows={x.withholding.map((w) => [w.code, pct(w.rateBps), w.effectiveFrom, w.effectiveTo ?? 'Open', w.approvedBy ?? 'Not approved'])} empty="No withholding rate recorded." />
            </Section>
            <Section title="Place of supply">
              <SimpleTable label="Place of supply rules" head={['Supply', 'Rule', 'Reference', 'Approved by']} rows={x.placeOfSupply.map((p) => [humanize(p.supplyKind), p.rule, p.legalReference ?? '—', p.approvedBy ?? 'Not approved'])} empty="No rule recorded." />
            </Section>
            <Section title="Policy switches">
              <SimpleTable label="Policy switches" head={['Switch', 'State', 'Approval', 'Changed']} rows={x.switches.map((s) => [s.code, <Chip key="c" size="small" color={s.enabled ? 'warning' : 'default'} label={s.enabled ? 'On' : 'Off'} />, s.approvalReference ?? '—', formatDateTime(s.changedAt)])} empty="No switches." />
            </Section>
            {x.legacyRules.length > 0 && (
              <Section title="Legacy commission rules">
                <SimpleTable label="Legacy commission rules" head={['Owner', 'Rate', 'From', 'Until']} rows={x.legacyRules.map((r) => [r.owner ?? '—', pct(r.rateBps), formatDateTime(r.effectiveAt), formatDateTime(r.expiresAt)])} empty="" />
              </Section>
            )}
          </Stack>
        )}
      </Loaded>
    </>
  );
}

// ---------- 059 commission earnings ----------

export function CommissionEarningsPage() {
  const { org, picker, none } = useOwner(true);
  const { from, to, fields } = useRange();
  const { limit, page, offset, update } = useListParams();
  const e = useAdminQuery(['commission-earnings', { org, from, to, limit, page }], (t) => adminData.commissionEarnings(t, { organizationId: org!, from, to, limit, offset }), { enabled: !!org, keepPrevious: true });
  return (
    <>
      <PageHeader title="Commission earnings" screenId="ADM-059" description="Commission, GST on commission, TCS, TDS and owner net per paid booking, from the booking's financial snapshot. Snapshots exist only once the finance engines are switched on." />
      <Stack direction="row" spacing={2} sx={{ mb: 2, flexWrap: 'wrap' }}>
        {picker}
        {fields}
      </Stack>
      {none && <Alert severity="info">No owner has finance activity yet.</Alert>}
      {e.data && (
        <Box sx={{ ...grid, mb: 2 }}>
          <StatTile label="Gross" value={formatMoney(e.data.totals.grossMinor)} />
          <StatTile label="Commission" value={formatMoney(e.data.totals.commissionMinor)} hint={`GST on commission ${formatMoney(e.data.totals.commissionTaxMinor)}`} />
          <StatTile label="Owner net" value={formatMoney(e.data.totals.ownerNetMinor)} hint={`TCS ${formatMoney(e.data.totals.tcsMinor)} · TDS ${formatMoney(e.data.totals.tdsMinor)}`} />
        </Box>
      )}
      {org && (
        <DataTable
          label="Commission earnings"
          query={e}
          columns={[
            { label: 'Supply date', render: (r) => r.supplyDate, nowrap: true },
            { label: 'Booking', render: (r) => <Link component={RouterLink} to={`/bookings/${r.bookingId}`}>Open</Link> },
            { label: 'Gross', render: (r) => formatMoney(r.grossMinor), align: 'right' },
            { label: 'Commission', render: (r) => formatMoney(r.commissionMinor), align: 'right' },
            { label: 'GST on commission', render: (r) => formatMoney(r.commissionTaxMinor), align: 'right' },
            { label: 'TCS / TDS', render: (r) => `${formatMoney(r.tcsMinor)} / ${formatMoney(r.tdsMinor)}`, align: 'right' },
            { label: 'Owner net', render: (r) => formatMoney(r.ownerNetMinor), align: 'right' },
          ]}
          rowKey={(r) => r.bookingId}
          empty="No financial snapshots in this period."
          pagination={{ page, limit, update }}
        />
      )}
    </>
  );
}

// ---------- 060 / 061 settlements ----------

const settlementColumns: Column<Settlement>[] = [
  { label: 'Owner', render: (s) => <Link component={RouterLink} to={`/finance/settlements/${s.id}`} underline="hover">{s.owner.name ?? '—'}</Link> },
  { label: 'Period', render: (s) => `${formatDateTime(s.periodFrom)} – ${formatDateTime(s.periodTo)}`, nowrap: true },
  { label: 'Status', render: (s) => <StatusChip status={s.status} /> },
  { label: 'Payments', render: (s) => formatCount(s.lines), align: 'right' },
  { label: 'Amount', render: (s) => formatMoney(s.amountMinor), align: 'right' },
];

export function SettlementsPage() {
  const { params, limit, page, offset, update } = useListParams();
  const status = params.get('status');
  const list = useAdminQuery(['settlements', { status, limit, page }], (t) => adminData.settlements(t, { status, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader title="Owner settlements" screenId="ADM-060" description="What pitchGo owes each ground owner for a period. Payouts to owners are disabled, so no settlement is paid out." />
      <Alert severity="info" sx={{ mb: 2 }}>{READ_ONLY}</Alert>
      <DataTable label="Owner settlements" query={list} columns={settlementColumns} rowKey={(s) => s.id} empty="No settlements have been prepared yet." pagination={{ page, limit, update }} />
    </>
  );
}

export function SettlementDetailPage() {
  const { settlementId = '' } = useParams();
  const s = useAdminQuery(['settlement', settlementId], (t) => adminData.settlement(t, settlementId));
  return (
    <>
      <Crumbs items={[['Owner settlements', '/finance/settlements'], ['Settlement details']]} />
      <PageHeader title="Settlement details" screenId="ADM-061" description="Opening a settlement is recorded in the audit log. Bank account numbers stay masked." />
      <Loaded query={s}>
        {(x) => (
          <Stack spacing={2}>
            <Section title="Settlement" action={<StatusChip status={x.status} />}>
              <Box sx={grid}>
                <KeyValue label="Owner">{x.owner.name}</KeyValue>
                <KeyValue label="Amount">{formatMoney(x.amountMinor)}</KeyValue>
                <KeyValue label="Period">{`${formatDateTime(x.periodFrom)} – ${formatDateTime(x.periodTo)}`}</KeyValue>
                <KeyValue label="Payout account">{x.account.masked ? `${x.account.masked} (${humanize(x.account.status ?? '')})` : 'None'}</KeyValue>
              </Box>
            </Section>
            <Section title="Payments included">
              <SimpleTable label="Settlement lines" head={['Payment', 'Amount']} rows={x.lines.map((l) => [l.paymentId.slice(0, 8), formatMoney(l.amountMinor)])} empty="No payments." />
            </Section>
            <Section title="Payouts">
              <SimpleTable label="Payouts" head={['Status', 'Provider payout', 'Amount']} rows={x.payouts.map((p) => [<StatusChip key="s" status={p.status} />, p.providerPayoutId ?? '—', formatMoney(p.amountMinor)])} empty="No payout has been made." />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

// ---------- 063 reconciliation ----------

export function ReconciliationPage() {
  const { params, limit, page, offset, update } = useListParams();
  const run = params.get('run');
  const runs = useAdminQuery(['reconciliation', { limit, page }], (t) => adminData.reconciliationRuns(t, { limit, offset }), { keepPrevious: true });
  const items = useAdminQuery(['reconciliation-items', run], (t) => adminData.reconciliationItems(t, run!, { limit: 100 }), { enabled: !!run });
  return (
    <>
      <PageHeader title="Payment reconciliation" screenId="ADM-063" description="Each run compares what the payment provider reports with what pitchGo recorded. Mismatches are listed first." />
      <DataTable
        label="Reconciliation runs"
        query={runs}
        columns={[
          { label: 'Started', render: (r) => <Link component="button" onClick={() => update({ run: r.id })}>{formatDateTime(r.startedAt)}</Link>, nowrap: true },
          { label: 'Completed', render: (r) => formatDateTime(r.completedAt), nowrap: true },
          { label: 'Status', render: (r) => <StatusChip status={r.status} /> },
          { label: 'Items', render: (r) => formatCount(r.items), align: 'right' },
          { label: 'Mismatches', render: (r) => formatCount(r.mismatches), align: 'right' },
        ]}
        rowKey={(r) => r.id}
        empty="No reconciliation has run yet. Runs start once live payments are enabled."
        pagination={{ page, limit, update }}
      />
      {run && (
        <Box sx={{ mt: 2 }}>
          <DataTable
            label="Reconciliation items"
            query={items}
            columns={[
              { label: 'Provider reference', render: (i) => i.providerReference ?? '—' },
              { label: 'Status', render: (i) => <StatusChip status={i.status} /> },
              { label: 'Expected', render: (i) => formatMoney(i.expectedMinor), align: 'right' },
              { label: 'Actual', render: (i) => formatMoney(i.actualMinor), align: 'right' },
              { label: 'Difference', render: (i) => formatMoney(i.differenceMinor), align: 'right' },
            ]}
            rowKey={(i) => i.id}
            empty="This run has no items."
          />
        </Box>
      )}
    </>
  );
}

// ---------- 064 invoices and GST ----------

export function InvoicesPage() {
  const { org, picker, none } = useOwner(true);
  const { from, to, fields } = useRange();
  const { params, limit, page, offset, update } = useListParams();
  const kind = params.get('kind');
  const [open, setOpen] = useState<string | null>(null);
  const docs = useAdminQuery(['finance-documents', { org, kind, from, to, limit, page }], (t) => adminData.financeDocuments(t, { organizationId: org!, kind, from, to, limit, offset }), { enabled: !!org, keepPrevious: true });
  const tax = useAdminQuery(['tax-summary', { org, from, to }], (t) => adminData.taxSummary(t, { organizationId: org!, from, to }), { enabled: !!org });
  const doc = useAdminQuery(['finance-document', open], (t) => adminData.financeDocument(t, org!, open!), { enabled: !!open && !!org });
  return (
    <>
      <PageHeader title="Invoice and GST records" screenId="ADM-064" description="Specimen invoices and credit or debit notes per ground owner, and the GST they carry. Statutory issuance stays off until the tax release gates are met. Viewing a document is audited." />
      <Stack direction="row" spacing={2} sx={{ mb: 2, flexWrap: 'wrap' }}>
        {picker}
        <TextField select label="Kind" value={kind ?? ''} onChange={(e) => update({ kind: e.target.value || null, page: null })} sx={{ minWidth: 200 }}>
          <MenuItem value="">All documents</MenuItem>
          {['CUSTOMER_BOOKING', 'PLATFORM_COMMISSION', 'CREDIT_NOTE', 'DEBIT_NOTE'].map((k) => (
            <MenuItem key={k} value={k}>
              {humanize(k)}
            </MenuItem>
          ))}
        </TextField>
        {fields}
      </Stack>
      {none && <Alert severity="info">No owner has finance activity yet.</Alert>}
      {org && (
        <Stack spacing={2}>
          <DataTable
            label="Finance documents"
            query={docs}
            columns={[
              { label: 'Number', render: (d) => <Link component="button" onClick={() => setOpen(d.id)}>{d.number}</Link>, nowrap: true },
              { label: 'Kind', render: (d) => humanize(d.kind) },
              { label: 'Issued', render: (d) => formatDateTime(d.issuedAt), nowrap: true },
              { label: 'Taxable', render: (d) => formatMoney(d.taxableMinor), align: 'right' },
              { label: 'GST', render: (d) => formatMoney(d.taxMinor), align: 'right' },
              { label: 'Total', render: (d) => formatMoney(d.totalMinor), align: 'right' },
            ]}
            rowKey={(d) => d.id}
            empty="No documents in this period."
            pagination={{ page, limit, update }}
          />
          <Section title="GST summary">
            <Loaded query={tax}>
              {(t) => (
                <>
                  <Typography variant="body2" color="text.secondary" sx={{ mb: 1 }}>{t.basis}</Typography>
                  <SimpleTable
                    label="GST summary"
                    head={['Kind', 'Rate', 'Regime', 'Taxable', 'CGST', 'SGST', 'IGST', 'Total']}
                    rows={t.rows.map((r) => [humanize(r.kind), pct(r.rateBps), humanize(r.regime), formatMoney(r.taxableMinor), formatMoney(r.cgstMinor), formatMoney(r.sgstMinor), formatMoney(r.igstMinor), formatMoney(r.totalMinor)])}
                    empty="No tax in this period."
                  />
                </>
              )}
            </Loaded>
          </Section>
        </Stack>
      )}
      <Dialog open={!!open} onClose={() => setOpen(null)} fullWidth maxWidth="md">
        <DialogTitle>Document</DialogTitle>
        <DialogContent>
          <Loaded query={doc}>{(d) => <Box component="pre" sx={{ fontSize: 12, whiteSpace: 'pre-wrap', m: 0 }}>{JSON.stringify(d, null, 2)}</Box>}</Loaded>
        </DialogContent>
        <DialogActions>
          <Button onClick={() => setOpen(null)}>Close</Button>
        </DialogActions>
      </Dialog>
    </>
  );
}

// ---------- 065 ledger ----------

export function LedgerPage() {
  const { org, picker } = useOwner(false);
  const { from, to, fields } = useRange();
  const l = useAdminQuery(['ledger', { org, from, to }], (t) => adminData.ledger(t, { organizationId: org, from, to }), { keepPrevious: true });
  return (
    <>
      <PageHeader title="Financial ledger" screenId="ADM-065" description="Trial balance of posted journals in the period, the latest journals and the ledger periods. Debits are positive." />
      <Stack direction="row" spacing={2} sx={{ mb: 2, flexWrap: 'wrap' }}>
        {picker}
        {fields}
      </Stack>
      <Loaded query={l}>
        {(x) => (
          <Stack spacing={2}>
            <Alert severity={x.journals === 0 ? 'info' : x.balanced ? 'success' : 'error'}>
              {x.journals === 0 ? 'No posted journals in this period.' : x.balanced ? `${formatCount(x.journals)} journals; debits equal credits.` : 'Debits and credits do not balance. Escalate to finance.'}
            </Alert>
            <Section title="Trial balance">
              <SimpleTable
                label="Trial balance"
                head={['Account', 'Name', 'Type', 'Debit', 'Credit', 'Net']}
                rows={x.trialBalance.map((a) => [a.code, a.name ?? '—', a.type ? humanize(a.type) : '—', formatMoney(a.debitMinor), formatMoney(a.creditMinor), formatMoney(a.netMinor)])}
                empty="Nothing posted."
              />
            </Section>
            <Section title="Latest journals">
              <SimpleTable
                label="Latest journals"
                head={['Date', 'Event', 'Owner', 'Lines', 'Maker / checker']}
                rows={x.recent.map((j) => [j.entryDate, humanize(j.event), j.owner ?? '—', j.lines.map((ln) => `${ln.account} ${formatMoney(ln.signedMinor)}`).join('; '), `${j.maker ?? '—'} / ${j.checker ?? '—'}`])}
                empty="No journals."
              />
            </Section>
            <Section title="Ledger periods">
              <SimpleTable label="Ledger periods" head={['From', 'To', 'Owner', 'State']} rows={x.periods.map((p) => [p.startsOn, p.endsOn, p.owner ?? '—', p.closed ? `Closed by ${p.closedBy ?? '—'}` : 'Open'])} empty="No periods opened." />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

