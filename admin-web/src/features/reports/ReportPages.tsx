/** Reports, ADM-090–098. Data: backend/database/admin_reports.sql. Export downloads a CSV and is recorded. */
import { useState } from 'react';
import { Alert, Button, Stack, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useSignedInAdmin } from '../../auth/AuthContext';
import { BarList, ColumnChart, dayLabel } from '../../components/charts';
import { DateRangeFields } from '../../components/DateRangeFields';
import { PageHeader } from '../../components/PageHeader';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import type { Report, ReportColumnType, ReportExport, ReportKind } from '../../types/reports';
import { formatCount, formatDateTime, formatMoney, humanize } from '../../utils/format';
import { DataTable, Loaded, Section, useAdminAction, useAdminQuery, type Column } from '../partners/ui';

function format(type: ReportColumnType, v: string | number | null | undefined): string {
  if (v === null || v === undefined) return '—';
  if (type === 'money') return formatMoney(Number(v));
  if (type === 'percent') return `${Number(v).toFixed(1)}%`;
  if (type === 'hours') return `${Number(v).toFixed(1)} h`;
  if (type === 'count') return formatCount(Number(v));
  return String(v);
}

/** CSV with raw values (money in rupees, two decimals). Quotes every field. */
export function reportCsv(r: Report): string {
  const cell = (s: string) => `"${s.replace(/"/g, '""')}"`;
  const raw = (type: ReportColumnType, v: string | number | null | undefined) =>
    v === null || v === undefined ? '' : type === 'money' ? (Number(v) / 100).toFixed(2) : String(v);
  const head = r.columns.map((c) => cell(c.type === 'money' ? `${c.label} (INR)` : c.label)).join(',');
  const body = r.rows.map((row) => r.columns.map((c) => cell(raw(c.type, row[c.key]))).join(','));
  return [head, ...body].join('\r\n');
}

function download(name: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: 'text/csv;charset=utf-8' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.click();
  URL.revokeObjectURL(url);
}

function ReportPage({ kind, id, title, description }: { kind: ReportKind; id: string; title: string; description: string }) {
  const { admin } = useSignedInAdmin();
  const { params, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));
  const [exported, setExported] = useState<string | null>(null);
  const report = useAdminQuery(['report', kind, { from, to }], (t) => adminData.report(t, kind, { from, to }), { keepPrevious: true });
  const exporter = useAdminAction(
    (t, _: null) => adminData.exportReport(t, kind, { from, to }),
    (r) => {
      download(`pitchgo-${kind.toLowerCase()}-${r.from}-to-${r.to}.csv`, reportCsv(r));
      setExported(`Exported ${formatCount(r.rows.length)} rows. Recorded in the export history.`);
    },
  );
  const canExport = admin.permissions.includes('reports:export');
  return (
    <>
      <PageHeader
        title={title}
        screenId={id}
        description={description}
        actions={
          canExport ? (
            <Button variant="outlined" disabled={!report.data || exporter.isPending} onClick={() => { setExported(null); exporter.mutate(null); }}>
              Export CSV
            </Button>
          ) : undefined
        }
      />
      <Stack direction="row" spacing={2} sx={{ mb: 2, flexWrap: 'wrap' }}>
        <DateRangeFields from={from} to={to} onChange={(c) => update(c)} />
      </Stack>
      {exported && <Alert severity="success" sx={{ mb: 2 }}>{exported}</Alert>}
      {exporter.isError && <Alert severity="error" sx={{ mb: 2 }}>{errorMessage(exporter.error)}</Alert>}
      <Loaded query={report}>
        {(r) => (
          <Stack spacing={2}>
            <Typography variant="body2" color="text.secondary">
              {r.basis} {formatDateTime(`${r.from}T00:00:00+05:30`).split(',')[0]} to {formatDateTime(`${r.to}T00:00:00+05:30`).split(',')[0]}.
              {!r.moneyShown && ' Amounts are hidden: they need the finance:view permission.'}
            </Typography>
            {r.chart && r.rows.length > 0 && (
              <Section title={r.chart.label}>
                {r.chart.bar ? (
                  <BarList
                    label={r.chart.label}
                    rows={r.rows.slice(0, 10).map((row) => ({ key: String(row[r.chart!.labelKey]), label: String(row[r.chart!.labelKey]), value: Number(row[r.chart!.valueKey] ?? 0) }))}
                    format={(n) => format(r.chart!.type, n)}
                  />
                ) : (
                  <ColumnChart
                    columns={r.rows.map((row) => ({ key: String(row[r.chart!.labelKey]), label: dayLabel(String(row[r.chart!.labelKey])), value: Number(row[r.chart!.valueKey] ?? 0) }))}
                    caption={r.chart.label}
                    labelHeader="Day"
                    valueHeader={r.chart.label}
                    format={(n) => format(r.chart!.type, n)}
                  />
                )}
              </Section>
            )}
            <DataTable
              label={title}
              query={{ data: r.rows, isFetching: report.isFetching, isError: false, isSuccess: true, error: null }}
              columns={r.columns.map((c): Column<Record<string, string | number | null>> => ({
                label: c.label,
                render: (row) => format(c.type, row[c.key]),
                align: c.type === 'text' ? undefined : 'right',
                nowrap: c.key === 'date',
              }))}
              rowKey={(row) => String(row[r.columns[0]!.key])}
              empty="No data in this period."
            />
          </Stack>
        )}
      </Loaded>
    </>
  );
}

export const BookingReportPage = () => <ReportPage kind="BOOKINGS" id="ADM-090" title="Booking reports" description="Bookings created per day, by outcome." />;
export const RevenueReportPage = () => <ReportPage kind="REVENUE" id="ADM-091" title="Revenue reports" description="Captured, refunded and net amounts per day. Needs finance:view." />;
export const GroundPerformancePage = () => <ReportPage kind="GROUND_PERFORMANCE" id="ADM-092" title="Ground performance" description="Bookings, cancellations and customers per ground." />;
export const OwnerPerformancePage = () => <ReportPage kind="OWNER_PERFORMANCE" id="ADM-093" title="Owner performance" description="Bookings, cancellations and customers per ground owner." />;
export const AcquisitionReportPage = () => <ReportPage kind="CUSTOMER_ACQUISITION" id="ADM-094" title="Customer acquisition" description="New customers per day, and first versus repeat bookings." />;
export const OccupancyReportPage = () => <ReportPage kind="OCCUPANCY" id="ADM-095" title="Ground occupancy" description="Booked hours against operating hours per ground." />;
export const CancellationReportPage = () => <ReportPage kind="CANCELLATIONS" id="ADM-096" title="Cancellations and refunds" description="Cancellations by reason, with refunds when you have finance:view." />;
export const CityReportPage = () => <ReportPage kind="CITY" id="ADM-097" title="City-wise performance" description="Grounds, bookings and customers per city." />;

const exportColumns: Column<ReportExport>[] = [
  { label: 'Exported', render: (e) => formatDateTime(e.exportedAt), nowrap: true },
  { label: 'Report', render: (e) => humanize(e.report) },
  { label: 'Period', render: (e) => (e.from ? `${e.from} to ${e.to}` : '—'), nowrap: true },
  { label: 'Rows', render: (e) => (e.rows === null ? '—' : formatCount(e.rows)), align: 'right' },
  { label: 'By', render: (e) => e.requestedBy.displayName ?? '—' },
  { label: 'Status', render: (e) => humanize(e.status) },
];

/** ADM-098. */
export function ReportExportsPage() {
  const { limit, page, offset, update } = useListParams();
  const list = useAdminQuery(['report-exports', { limit, page }], (t) => adminData.reportExports(t, { limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader title="Report export history" screenId="ADM-098" description="Every CSV export, who made it and for which period. Files are downloaded to the admin's computer; none are stored." />
      <DataTable label="Report exports" query={list} columns={exportColumns} rowKey={(e) => e.id} empty="No report has been exported yet." pagination={{ page, limit, update }} />
    </>
  );
}
