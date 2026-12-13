/** Ground owners, ADM-020–028. Data: backend/database/admin_partners.sql (organization.admin_*). */
import { useState } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { Alert, Box, Button, Checkbox, Chip, FormControlLabel, Link, MenuItem, Stack, TextField, Typography } from '@mui/material';
import { adminData } from '../../api';
import { useAuth } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import {
  APPLICATION_STATUSES,
  OWNER_STATUSES,
  type ApplicationDecision,
  type ApplicationDetail,
  type ApplicationStatus,
  type ApplicationSummary,
  type OwnerStatus,
  type OwnerSummary,
  type StatusEvent,
} from '../../types/partners';
import { formatDateTime, humanize } from '../../utils/format';
import { ConfirmDialog, Crumbs, DataTable, grid, KeyValue, Loaded, Section, useAdminAction, useAdminQuery, type Column } from '../partners/ui';
import { GroundsTable } from '../grounds/GroundPages';

const ownerColumns: Column<OwnerSummary>[] = [
  {
    label: 'Owner',
    render: (o) => (
      <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
        <Link component={RouterLink} to={`/owners/${o.id}`} underline="hover">
          {o.name}
        </Link>
        {o.platformOwned && <Chip size="small" color="primary" variant="outlined" label="PitchGo-owned" />}
      </Stack>
    ),
  },
  { label: 'Contact', render: (o) => o.contactName ?? '—' },
  { label: 'Phone', render: (o) => <Box sx={{ fontFamily: 'monospace' }}>{o.phone ?? '—'}</Box>, nowrap: true },
  { label: 'City', render: (o) => o.city ?? '—' },
  { label: 'Status', render: (o) => <StatusChip status={o.status} /> },
  { label: 'Grounds', render: (o) => `${o.activeGrounds} / ${o.grounds}`, align: 'right' },
  { label: 'Reviewed', render: (o) => formatDateTime(o.reviewedAt), nowrap: true },
];

function OwnerList({ id, title, description, fixed }: { id: string; title: string; description: string; fixed?: OwnerStatus }) {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const status = fixed ?? pick<OwnerStatus>('status', OWNER_STATUSES);
  const list = useAdminQuery(['owners', { q, status, limit, page }], (t) => adminData.owners(t, { q, status, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader title={title} screenId={id} description={description} />
      <DataTable
        label={title}
        query={list}
        columns={ownerColumns}
        rowKey={(o) => o.id}
        empty={q || status ? 'No owners match these filters.' : 'No ground owners yet.'}
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Business, contact, phone or owner ID" />
            {!fixed && (
              <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 180 }}>
                <MenuItem value="">Approved, suspended and catalogue</MenuItem>
                {OWNER_STATUSES.map((s) => (
                  <MenuItem key={s} value={s}>
                    {s === 'UNVERIFIED' ? 'Catalogue (no application)' : humanize(s)}
                  </MenuItem>
                ))}
              </TextField>
            )}
          </>
        }
      />
    </>
  );
}

/** ADM-020. */
export function OwnersPage() {
  return (
    <OwnerList
      id="ADM-020"
      title="Ground owners"
      description="Organizations that own grounds on pitchGo. Approved and suspended owners applied through the app. Catalogue organizations were seeded with the demo grounds and have no application. Phone numbers are partly hidden here."
    />
  );
}

/** ADM-028. */
export function SuspendedOwnersPage() {
  return (
    <OwnerList
      id="ADM-028"
      title="Suspended ground owners"
      fixed="SUSPENDED"
      description="Owners whose access to the owner workspace is suspended. Open the owner's application to reinstate them."
    />
  );
}

const applicationColumns: Column<ApplicationSummary>[] = [
  {
    label: 'Business',
    render: (a) => (
      <Link component={RouterLink} to={`/owners/applications/${a.id}`} underline="hover">
        {a.businessName}
      </Link>
    ),
  },
  { label: 'Contact', render: (a) => a.contactName ?? '—' },
  { label: 'Phone', render: (a) => <Box sx={{ fontFamily: 'monospace' }}>{a.phone ?? '—'}</Box>, nowrap: true },
  { label: 'City', render: (a) => a.city ?? '—' },
  { label: 'Status', render: (a) => <StatusChip status={a.status} /> },
  { label: 'Submitted', render: (a) => formatDateTime(a.submittedAt), nowrap: true },
  { label: 'Reviewed by', render: (a) => a.reviewedBy?.displayName ?? '—' },
];

/** ADM-021. Pending applications first (oldest first), other statuses by filter. */
export function ApplicationsPage() {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const raw = params.get('status');
  const status = raw === 'ALL' ? null : (pick<ApplicationStatus>('status', APPLICATION_STATUSES) ?? 'PENDING');
  const list = useAdminQuery(['owner-applications', { q, status, limit, page }], (t) => adminData.applications(t, { q, status, limit, offset }), {
    keepPrevious: true,
  });
  return (
    <>
      <PageHeader
        title="New owner applications"
        screenId="ADM-021"
        description="Partner applications submitted from the mobile app, oldest first. Open one to review it and approve or reject."
      />
      <DataTable
        label="Owner applications"
        query={list}
        columns={applicationColumns}
        rowKey={(a) => a.id}
        empty={status === 'PENDING' && !q ? 'No applications are waiting for review.' : 'No applications match these filters.'}
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Business, contact, phone, city or ID" />
            <TextField select label="Status" value={raw === 'ALL' ? 'ALL' : (status ?? 'PENDING')} onChange={(e) => update({ status: e.target.value === 'PENDING' ? null : e.target.value, page: null })} sx={{ minWidth: 180 }}>
              {APPLICATION_STATUSES.map((s) => (
                <MenuItem key={s} value={s}>
                  {humanize(s)}
                </MenuItem>
              ))}
              <MenuItem value="ALL">All statuses</MenuItem>
            </TextField>
          </>
        }
      />
    </>
  );
}

function History({ events }: { events: StatusEvent[] }) {
  if (!events.length) return <Typography color="text.secondary">No status changes recorded.</Typography>;
  return (
    <Stack spacing={1}>
      {events.map((e, i) => (
        <Stack key={`${e.at}-${i}`} direction="row" spacing={2} sx={{ alignItems: 'center' }}>
          <StatusChip status={e.status} />
          <Typography variant="body2">{formatDateTime(e.at)}</Typography>
          <Typography variant="body2" color="text.secondary">
            {e.by ?? ''}
          </Typography>
        </Stack>
      ))}
    </Stack>
  );
}

function useApplication() {
  const { applicationId = '' } = useParams();
  return { applicationId, query: useAdminQuery(['owner-application', applicationId], (t) => adminData.application(t, applicationId)) };
}

function ApplicationTabs({ id, current }: { id: string; current: 'details' | 'kyc' | 'decision' }) {
  const { can } = useAuth();
  const tabs: [string, string, typeof current][] = [
    ['Details', `/owners/applications/${id}`, 'details'],
    ['KYC documents', `/owners/applications/${id}/kyc`, 'kyc'],
    ['Decision', `/owners/applications/${id}/decision`, 'decision'],
  ];
  return (
    <Stack direction="row" spacing={1} sx={{ mb: 2 }}>
      {tabs.filter(([, , key]) => key === 'details' || can('owners:verify')).map(([label, to, key]) => (
        <Button key={key} component={RouterLink} to={to} variant={key === current ? 'contained' : 'outlined'} size="small">
          {label}
        </Button>
      ))}
    </Stack>
  );
}

function ApplicationSummaryCard({ a }: { a: ApplicationDetail }) {
  return (
    <Section title="Application" action={<StatusChip status={a.status} />}>
      <Box sx={grid}>
        <KeyValue label="Business name">{a.businessName}</KeyValue>
        <KeyValue label="Contact">{a.contactName}</KeyValue>
        <KeyValue label="Phone">{a.phone}</KeyValue>
        <KeyValue label="City">{a.city}</KeyValue>
        <KeyValue label="Submitted">{formatDateTime(a.submittedAt)}</KeyValue>
        <KeyValue label="Submitted by">{a.submittedBy.displayName}</KeyValue>
        <KeyValue label="Reviewed">{a.reviewedAt ? `${formatDateTime(a.reviewedAt)} by ${a.reviewedBy?.displayName ?? '—'}` : 'Not yet'}</KeyValue>
        <KeyValue label="Decision reason">{a.reason}</KeyValue>
        <KeyValue label="Owner record">
          <Link component={RouterLink} to={`/owners/${a.ownerId}`} underline="hover">
            Open owner profile
          </Link>
        </KeyValue>
      </Box>
    </Section>
  );
}

/** ADM-022. Opening an application shows the full phone number and is recorded in the audit log. */
export function ApplicationDetailPage() {
  const { applicationId, query } = useApplication();
  return (
    <>
      <Crumbs items={[['Owner applications', '/owners/applications'], ['Application']]} />
      <PageHeader title="Owner application" screenId="ADM-022" description="Opening an application is recorded in the audit log." />
      <ApplicationTabs id={applicationId} current="details" />
      <Loaded query={query}>
        {(a) => (
          <Stack spacing={2}>
            <ApplicationSummaryCard a={a} />
            <Section title="Status history">
              <History events={a.history} />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

/** ADM-023. The mobile app does not upload KYC documents yet; this lists what is stored. */
export function KycPage() {
  const { applicationId, query } = useApplication();
  return (
    <>
      <Crumbs items={[['Owner applications', '/owners/applications'], ['Application', `/owners/applications/${applicationId}`], ['KYC documents']]} />
      <PageHeader title="KYC document verification" screenId="ADM-023" />
      <ApplicationTabs id={applicationId} current="kyc" />
      <Loaded query={query}>
        {(a) => (
          <Section title={`Documents for ${a.businessName}`}>
            {a.documentList.length === 0 ? (
              <Alert severity="info">
                No KYC documents have been uploaded for this application. The partner application in the mobile app does not collect
                documents yet. Verify the business by phone before approving.
              </Alert>
            ) : (
              <Stack spacing={1}>
                {a.documentList.map((d) => (
                  <Stack key={d.id} direction="row" spacing={2}>
                    <Chip label={d.typeName} size="small" />
                    <Typography variant="body2" sx={{ fontFamily: 'monospace' }}>
                      {d.fileId}
                    </Typography>
                  </Stack>
                ))}
              </Stack>
            )}
          </Section>
        )}
      </Loaded>
    </>
  );
}

const DECISIONS: Record<ApplicationStatus, { decision: ApplicationDecision; label: string; color: 'success' | 'error' | 'warning'; help: string }[]> = {
  PENDING: [
    { decision: 'APPROVED', label: 'Approve', color: 'success', help: 'The applicant becomes a ground owner and can add grounds in the app.' },
    { decision: 'REJECTED', label: 'Reject', color: 'error', help: 'The applicant is told the application was rejected. This cannot be undone.' },
  ],
  APPROVED: [{ decision: 'SUSPENDED', label: 'Suspend owner', color: 'warning', help: 'The owner loses access to the owner workspace. Their grounds stay listed.' }],
  SUSPENDED: [{ decision: 'APPROVED', label: 'Reinstate owner', color: 'success', help: 'The owner regains access to the owner workspace.' }],
  REJECTED: [],
};

/** ADM-024. Approve, reject, suspend or reinstate (owners:verify). Reject and suspend need a reason. */
export function DecisionPage() {
  const { applicationId, query } = useApplication();
  const { can } = useAuth();
  const [choice, setChoice] = useState<(typeof DECISIONS)['PENDING'][number] | null>(null);
  const [done, setDone] = useState<string | null>(null);
  const [platform, setPlatform] = useState(false);
  const action = useAdminAction(
    (t, args: { decision: ApplicationDecision; reason: string | null; platform: boolean }) =>
      adminData.decideApplication(t, applicationId, args.decision, args.reason, args.platform),
    (r) => {
      setChoice(null);
      setDone(`Application is now ${humanize(r.status).toLowerCase()}${r.platformOwned ? ' (PitchGo-owned)' : ''}.`);
    },
  );
  return (
    <>
      <Crumbs items={[['Owner applications', '/owners/applications'], ['Application', `/owners/applications/${applicationId}`], ['Decision']]} />
      <PageHeader title="Approve or reject application" screenId="ADM-024" />
      <ApplicationTabs id={applicationId} current="decision" />
      <Loaded query={query}>
        {(a) => {
          const options = DECISIONS[a.status];
          return (
            <Stack spacing={2}>
              {done && <Alert severity="success" onClose={() => setDone(null)}>{done}</Alert>}
              <ApplicationSummaryCard a={a} />
              <Section title="Decision">
                {a.selfSubmitted ? (
                  <Alert severity="warning">You submitted this application, so another admin must decide it.</Alert>
                ) : !can('owners:verify') ? (
                  <Alert severity="info">You can view this application but deciding it needs the owners:verify permission.</Alert>
                ) : options.length === 0 ? (
                  <Alert severity="info">This application was rejected. Rejected applications are final.</Alert>
                ) : (
                  <Stack spacing={2}>
                    {a.status === 'PENDING' && (
                      <FormControlLabel
                        control={<Checkbox checked={platform} onChange={(e) => setPlatform(e.target.checked)} />}
                        label="PitchGo-owned: this is PitchGo's own ground, so no commission, GST registration or payout account is needed. Applies when you approve."
                      />
                    )}
                    {options.map((o) => (
                      <Stack key={o.decision} direction={{ xs: 'column', sm: 'row' }} spacing={2} sx={{ alignItems: { sm: 'center' } }}>
                        <Button variant="contained" color={o.color} onClick={() => setChoice(o)} sx={{ minWidth: 180 }}>
                          {o.label}
                        </Button>
                        <Typography variant="body2" color="text.secondary">
                          {o.help}
                        </Typography>
                      </Stack>
                    ))}
                  </Stack>
                )}
              </Section>
              <ConfirmDialog
                open={!!choice}
                title={`${choice?.label ?? ''}: ${a.businessName}`}
                text={choice?.decision === 'APPROVED' && platform && a.status === 'PENDING' ? `${choice.help} It will be marked PitchGo-owned.` : choice?.help}
                confirmLabel={choice?.label ?? ''}
                color={choice?.color}
                reason={choice && choice.decision !== 'APPROVED' ? 'required' : 'optional'}
                pending={action.isPending}
                error={action.error}
                onClose={() => {
                  setChoice(null);
                  action.reset();
                }}
                onConfirm={(reason) =>
                  choice && action.mutate({ decision: choice.decision, reason, platform: choice.decision === 'APPROVED' && a.status === 'PENDING' && platform })
                }
              />
            </Stack>
          );
        }}
      </Loaded>
    </>
  );
}

function useOwner() {
  const { ownerId = '' } = useParams();
  return { ownerId, query: useAdminQuery(['owner', ownerId], (t) => adminData.owner(t, ownerId)) };
}

function OwnerTabs({ id, current }: { id: string; current: 'profile' | 'organization' }) {
  return (
    <Stack direction="row" spacing={1} sx={{ mb: 2 }}>
      <Button component={RouterLink} to={`/owners/${id}`} size="small" variant={current === 'profile' ? 'contained' : 'outlined'}>
        Profile
      </Button>
      <Button component={RouterLink} to={`/owners/${id}/organization`} size="small" variant={current === 'organization' ? 'contained' : 'outlined'}>
        Organization
      </Button>
    </Stack>
  );
}

/** ADM-025. Full contact details; opening the profile is recorded in the audit log. */
export function OwnerProfilePage() {
  const { ownerId, query } = useOwner();
  const { can } = useAuth();
  const [confirm, setConfirm] = useState<boolean | null>(null);
  const flag = useAdminAction(
    (t, args: { platform: boolean; reason: string | null }) => adminData.setOwnerPlatform(t, ownerId, args.platform, args.reason),
    () => setConfirm(null),
  );
  return (
    <>
      <Crumbs items={[['Ground owners', '/owners'], ['Owner']]} />
      <PageHeader title="Owner profile" screenId="ADM-025" description="Opening an owner profile is recorded in the audit log." />
      <OwnerTabs id={ownerId} current="profile" />
      <Loaded query={query}>
        {(o) => (
          <Stack spacing={2}>
            <Section title={o.name} action={<StatusChip status={o.status} />}>
              <Box sx={grid}>
                <KeyValue label="Contact">{o.contactName}</KeyValue>
                <KeyValue label="Phone">{o.phone}</KeyValue>
                <KeyValue label="City">{o.city}</KeyValue>
                <KeyValue label="Applied">{formatDateTime(o.submittedAt)}</KeyValue>
                <KeyValue label="Last review">{formatDateTime(o.reviewedAt)}</KeyValue>
                <KeyValue label="Application">
                  {o.applicationId ? (
                    <Link component={RouterLink} to={`/owners/applications/${o.applicationId}`} underline="hover">
                      Open application
                    </Link>
                  ) : (
                    'None (catalogue organization)'
                  )}
                </KeyValue>
                <KeyValue label="Ownership">
                  {o.platformOwned
                    ? 'PitchGo-owned: no commission, GST registration or payout account needed'
                    : 'Partner owner: commission and GST rules apply'}
                </KeyValue>
              </Box>
              {can('owners:verify') && o.applicationId && (
                <Button size="small" variant="outlined" sx={{ mt: 2 }} onClick={() => setConfirm(!o.platformOwned)}>
                  {o.platformOwned ? 'Mark as partner owner' : 'Mark as PitchGo-owned'}
                </Button>
              )}
            </Section>
            <ConfirmDialog
              open={confirm !== null}
              title={confirm ? `Mark ${o.name} as PitchGo-owned` : `Mark ${o.name} as a partner owner`}
              text={
                confirm
                  ? "Use this only for PitchGo's own grounds. No commission, GST registration or payout account will be asked for."
                  : 'Commission and GST rules will apply to this owner again.'
              }
              confirmLabel={confirm ? 'Mark PitchGo-owned' : 'Mark partner owner'}
              reason="optional"
              pending={flag.isPending}
              error={flag.error}
              onClose={() => {
                setConfirm(null);
                flag.reset();
              }}
              onConfirm={(reason) => confirm !== null && flag.mutate({ platform: confirm, reason })}
            />
            <Section title={`Grounds (${o.grounds})`}>
              <GroundsTable rows={o.groundList} empty="This owner has no grounds yet." />
            </Section>
            <Section title="Status history">
              <History events={o.history} />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

/** ADM-026. */
export function OwnerOrganizationPage() {
  const { ownerId, query } = useOwner();
  return (
    <>
      <Crumbs items={[['Ground owners', '/owners'], ['Owner', `/owners/${ownerId}`], ['Organization']]} />
      <PageHeader title="Owner organization details" screenId="ADM-026" />
      <OwnerTabs id={ownerId} current="organization" />
      <Loaded query={query}>
        {(o) => (
          <Stack spacing={2}>
            <Section title="Organization">
              <Box sx={grid}>
                <KeyValue label="Name">{o.name}</KeyValue>
                <KeyValue label="Organization ID">
                  <Box component="span" sx={{ fontFamily: 'monospace' }}>
                    {o.id}
                  </Box>
                </KeyValue>
                <KeyValue label="Time zone">{o.settings?.timezone}</KeyValue>
                <KeyValue label="Currency">{o.settings?.currency}</KeyValue>
              </Box>
            </Section>
            <Section title="Contacts">
              {o.contacts.length ? (
                o.contacts.map((c, i) => (
                  <Typography key={i}>
                    {c.name} · <Box component="span" sx={{ fontFamily: 'monospace' }}>{c.phone}</Box>
                  </Typography>
                ))
              ) : (
                <Typography color="text.secondary">No contacts recorded.</Typography>
              )}
            </Section>
            <Section title="Members">
              {o.members.length ? (
                <Stack spacing={1}>
                  {o.members.map((m) => (
                    <Stack key={m.id} direction="row" spacing={2} sx={{ alignItems: 'center' }}>
                      <Typography>{m.displayName}</Typography>
                      <StatusChip status={m.status} />
                      {m.roles.map((r) => (
                        <Chip key={r} size="small" variant="outlined" label={humanize(r)} />
                      ))}
                    </Stack>
                  ))}
                </Stack>
              ) : (
                <Typography color="text.secondary">No members. A member is added when the application is approved.</Typography>
              )}
            </Section>
            <Section title="Addresses">
              {o.addresses.length ? (
                o.addresses.map((a, i) => <Typography key={i}>{Object.values(a).filter(Boolean).join(', ')}</Typography>)
              ) : (
                <Typography color="text.secondary">No registered address on file. The app does not collect one yet.</Typography>
              )}
            </Section>
            <Section title="Payout accounts">
              {o.payoutAccounts.length ? (
                o.payoutAccounts.map((p) => (
                  <Stack key={p.id} direction="row" spacing={2}>
                    <Typography sx={{ fontFamily: 'monospace' }}>{p.maskedAccount}</Typography>
                    <StatusChip status={p.status} />
                  </Stack>
                ))
              ) : (
                <Typography color="text.secondary">No payout account linked.</Typography>
              )}
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

/** ADM-027. Read-only: settlements and payouts stay disabled until their release gate. */
export function BankVerificationPage() {
  const { limit, page, offset, update } = useListParams();
  const list = useAdminQuery(['payout-accounts', { limit, page }], (t) => adminData.payoutAccounts(t, { limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader
        title="Owner bank account verification"
        screenId="ADM-027"
        description="Payout bank accounts linked by owners. Account numbers are masked."
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Owner payouts and settlements are disabled until the finance release gate passes, so accounts can be reviewed here but not verified
        or paid.
      </Alert>
      <DataTable
        label="Payout accounts"
        query={list}
        rowKey={(p) => p.id}
        empty="No owner has linked a payout account yet."
        pagination={{ page, limit, update }}
        columns={[
          {
            label: 'Owner',
            render: (p) => (
              <Link component={RouterLink} to={`/owners/${p.owner.id}/organization`} underline="hover">
                {p.owner.name}
              </Link>
            ),
          },
          { label: 'Account', render: (p) => <Box sx={{ fontFamily: 'monospace' }}>{p.maskedAccount}</Box> },
          { label: 'Status', render: (p) => <StatusChip status={p.status} /> },
        ]}
      />
    </>
  );
}
