/**
 * Security and administration, ADM-099–108. Data: backend/database/admin_security.sql.
 * Writes: suspend / reactivate an admin and revoke sessions (security:manage); roles and invitations
 * (admins:manage). Nobody changes their own account here. Everything else is read-only.
 */
import { useState } from 'react';
import {
  Alert,
  Box,
  Button,
  Card,
  CardContent,
  Checkbox,
  Chip,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  FormControlLabel,
  FormGroup,
  MenuItem,
  Stack,
  TextField,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useSignedInAdmin } from '../../auth/AuthContext';
import { DateRangeFields } from '../../components/DateRangeFields';
import { PageHeader } from '../../components/PageHeader';
import { isoDateOrNull, useListParams } from '../../hooks/useListParams';
import { ROLE_LABELS, ROLES, type AdminRole } from '../../permissions/roles';
import type {
  AccountStatus,
  AdminAccount,
  AdminInvitation,
  ApprovalWorkflows,
  AuditEntry,
  InvitationStatus,
  LiveSession,
  LoginAttempt,
  LoginOutcome,
  PrivacyOverview,
  SecurityIncidents,
} from '../../types/security';
import { INVITATION_STATUSES, LOGIN_OUTCOMES } from '../../types/security';
import { formatCount, formatDateTime, humanize } from '../../utils/format';
import { ConfirmDialog, DataTable, KeyValue, Loaded, Section, grid, useAdminAction, useAdminQuery, type Column } from '../partners/ui';

const STATUSES: AccountStatus[] = ['ACTIVE', 'SUSPENDED', 'INACTIVE', 'DELETED'];
const roleNames = (roles: readonly AdminRole[]) => roles.map((r) => ROLE_LABELS[r] ?? humanize(r)).join(', ');
const statusColor = (s: string) => (s === 'ACTIVE' || s === 'ACCEPTED' || s === 'SUCCESS' ? 'success' : s === 'PENDING' ? 'info' : s === 'SUSPENDED' || s === 'LOCKED' || s === 'REVOKED' ? 'error' : 'default');
const StatusChip = ({ value }: { value: string }) => <Chip size="small" label={humanize(value)} color={statusColor(value)} variant="outlined" />;

function useRange() {
  const { params, update } = useListParams();
  const from = isoDateOrNull(params.get('from'));
  const to = isoDateOrNull(params.get('to'));
  return { from, to, fields: <DateRangeFields from={from} to={to} onChange={(c) => update({ ...c, page: null })} /> };
}

// ---------- ADM-099 admin users ----------

function RoleEditor({ id, current, onSaved }: { id: string; current: AdminRole[]; onSaved: () => void }) {
  const [roles, setRoles] = useState<AdminRole[]>(current);
  const save = useAdminAction((t, r: AdminRole[]) => adminData.setAdminRoles(t, id, r), onSaved);
  const changed = [...roles].sort().join() !== [...current].sort().join();
  return (
    <Box>
      <FormGroup row aria-label="Roles">
        {ROLES.map((r) => (
          <FormControlLabel
            key={r}
            label={ROLE_LABELS[r]}
            control={<Checkbox checked={roles.includes(r)} onChange={(e) => setRoles((x) => (e.target.checked ? [...x, r] : x.filter((y) => y !== r)))} />}
          />
        ))}
      </FormGroup>
      {save.isError && <Alert severity="error" sx={{ my: 1 }}>{errorMessage(save.error)}</Alert>}
      <Button variant="contained" disabled={!changed || roles.length === 0 || save.isPending} onClick={() => save.mutate(roles)}>
        Save roles
      </Button>
    </Box>
  );
}

function AdminDialog({ id, onClose }: { id: string; onClose: () => void }) {
  const detail = useAdminQuery(['security-admin', id], (t) => adminData.securityAdmin(t, id));
  const [confirm, setConfirm] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const next = detail.data?.status === 'SUSPENDED' ? 'ACTIVE' : 'SUSPENDED';
  const change = useAdminAction(
    (t, reason: string) => adminData.setAdminStatus(t, id, next, reason),
    (r) => {
      setConfirm(false);
      setNotice(r.status === 'SUSPENDED' ? `Suspended. ${formatCount(r.sessionsRevoked)} session(s) signed out.` : 'Reactivated.');
    },
  );
  return (
    <Dialog open onClose={onClose} fullWidth maxWidth="md" aria-labelledby="admin-dialog-title">
      <DialogTitle id="admin-dialog-title">{detail.data?.displayName ?? 'Admin'}</DialogTitle>
      <DialogContent>
        <Loaded query={detail}>
          {(a) => (
            <Stack spacing={3}>
              {notice && <Alert severity="success">{notice}</Alert>}
              {a.you && <Alert severity="info">This is your account. Change your own password and sessions under Account.</Alert>}
              <Box sx={grid}>
                <KeyValue label="Email">{a.email}</KeyValue>
                <KeyValue label="Status"><StatusChip value={a.status} /></KeyValue>
                <KeyValue label="Two-factor">{a.mfaEnrolled ? 'Enrolled' : 'Not enrolled'}</KeyValue>
                <KeyValue label="Created">{formatDateTime(a.createdAt)}</KeyValue>
                <KeyValue label="Roles">{roleNames(a.roles)}</KeyValue>
              </Box>
              {a.canChangeRoles && (
                <Section title="Change roles">
                  <RoleEditor key={a.roles.join()} id={a.id} current={a.roles} onSaved={() => setNotice('Roles saved. They apply to the next request.')} />
                </Section>
              )}
              {a.canManage && (a.status === 'ACTIVE' || a.status === 'SUSPENDED') && (
                <Box>
                  <Button variant="outlined" color={next === 'SUSPENDED' ? 'error' : 'success'} onClick={() => { change.reset(); setConfirm(true); }}>
                    {next === 'SUSPENDED' ? 'Suspend admin' : 'Reactivate admin'}
                  </Button>
                </Box>
              )}
              <Section title="Signed-in sessions">
                {a.sessions.length === 0 ? (
                  <Typography color="text.secondary">No live admin web session.</Typography>
                ) : (
                  a.sessions.map((s) => (
                    <Typography key={s.id} variant="body2">
                      {formatDateTime(s.lastActiveAt)} · {s.userAgent ?? 'Unknown browser'} · {s.ipAddress ?? '—'}
                    </Typography>
                  ))
                )}
              </Section>
              <Section title="Recent sign-ins">
                {a.signIns.length === 0 ? (
                  <Typography color="text.secondary">No sign-in recorded.</Typography>
                ) : (
                  a.signIns.map((s, i) => (
                    <Typography key={i} variant="body2">
                      {formatDateTime(s.at)} · {humanize(s.outcome)}
                      {s.reason ? ` · ${s.reason}` : ''}
                    </Typography>
                  ))
                )}
              </Section>
              {a.statusHistory.length > 0 && (
                <Section title="Status history">
                  {a.statusHistory.map((h, i) => (
                    <Typography key={i} variant="body2">
                      {formatDateTime(h.at)} · {humanize(h.from)} → {humanize(h.to)}
                    </Typography>
                  ))}
                </Section>
              )}
              <ConfirmDialog
                open={confirm}
                title={next === 'SUSPENDED' ? `Suspend ${a.displayName}?` : `Reactivate ${a.displayName}?`}
                text={next === 'SUSPENDED' ? 'They are signed out at once and cannot sign in until reactivated.' : 'They can sign in again with their password and authenticator.'}
                confirmLabel={next === 'SUSPENDED' ? 'Suspend' : 'Reactivate'}
                color={next === 'SUSPENDED' ? 'error' : 'success'}
                reason="required"
                pending={change.isPending}
                error={change.error}
                onConfirm={(r) => change.mutate(r ?? '')}
                onClose={() => setConfirm(false)}
              />
            </Stack>
          )}
        </Loaded>
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose}>Close</Button>
      </DialogActions>
    </Dialog>
  );
}

export function AdminUsersPage() {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const status = pick('status', STATUSES);
  const [open, setOpen] = useState<string | null>(null);
  const list = useAdminQuery(['security-admins', { q, status, limit, page }], (t) => adminData.securityAdmins(t, { q, status, limit, offset }), { keepPrevious: true });
  const columns: Column<AdminAccount>[] = [
    {
      label: 'Admin',
      render: (a) => (
        <Button size="small" onClick={() => setOpen(a.id)} sx={{ textTransform: 'none', p: 0, minWidth: 0 }}>
          {a.displayName}
          {a.you ? ' (you)' : ''}
        </Button>
      ),
    },
    { label: 'Email', render: (a) => a.email ?? '—' },
    { label: 'Roles', render: (a) => roleNames(a.roles) },
    { label: 'Status', render: (a) => <StatusChip value={a.status} /> },
    { label: 'Two-factor', render: (a) => (a.mfaEnrolled ? 'Enrolled' : 'Missing') },
    { label: 'Last sign-in', render: (a) => (a.lastSignInAt ? formatDateTime(a.lastSignInAt) : '—'), nowrap: true },
    { label: 'Sessions', render: (a) => formatCount(a.activeSessions), align: 'right' },
  ];
  return (
    <>
      <PageHeader
        title="Admin users"
        screenId="ADM-099"
        description="Every admin account. Open one to see sessions and sign-ins; security admins can suspend or reactivate, super admins can change roles. You cannot change your own account here."
      />
      <DataTable
        label="Admin users"
        query={list}
        columns={columns}
        rowKey={(a) => a.id}
        empty="No admin matches these filters."
        pagination={{ page, limit, update }}
        filters={
          <>
            <TextField label="Search name or email" defaultValue={q} onBlur={(e) => update({ q: e.target.value.trim() || null, page: null })} onKeyDown={(e) => e.key === 'Enter' && update({ q: (e.target as HTMLInputElement).value.trim() || null, page: null })} />
            <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: e.target.value || null, page: null })} sx={{ minWidth: 160 }}>
              <MenuItem value="">All</MenuItem>
              {STATUSES.map((s) => (
                <MenuItem key={s} value={s}>{humanize(s)}</MenuItem>
              ))}
            </TextField>
          </>
        }
      />
      {open && <AdminDialog id={open} onClose={() => setOpen(null)} />}
    </>
  );
}

// ---------- ADM-100 roles, ADM-101 permissions ----------

export function RolesPage() {
  const roles = useAdminQuery(['security-roles'], (t) => adminData.securityRoles(t));
  return (
    <>
      <PageHeader title="Roles" screenId="ADM-100" description="The eight admin roles and what each can do. Role definitions are fixed in the database and change only by migration; assign roles to people under Admin users." />
      <Loaded query={roles}>
        {(r) => (
          <Box sx={{ ...grid, gridTemplateColumns: { xs: '1fr', md: 'repeat(2, 1fr)' } }}>
            {r.roles.map((role) => (
              <Card key={role.code} component="section" aria-label={role.name}>
                <CardContent>
                  <Typography variant="h6" component="h2">{role.name}</Typography>
                  <Typography variant="body2" color="text.secondary" sx={{ mb: 1 }}>
                    {formatCount(role.members)} active member(s){role.suspendedMembers ? `, ${formatCount(role.suspendedMembers)} suspended` : ''}
                  </Typography>
                  <Stack direction="row" sx={{ flexWrap: 'wrap', gap: 0.5 }}>
                    {role.permissions.map((p) => (
                      <Chip key={p} size="small" label={p} />
                    ))}
                  </Stack>
                </CardContent>
              </Card>
            ))}
          </Box>
        )}
      </Loaded>
    </>
  );
}

export function PermissionsPage() {
  const roles = useAdminQuery(['security-roles'], (t) => adminData.securityRoles(t));
  const query = { ...roles, data: roles.data?.permissions };
  return (
    <>
      <PageHeader title="Permissions" screenId="ADM-101" description="Every permission the admin web and API check, and the roles that hold it. Read-only." />
      <DataTable
        label="Permissions"
        query={query}
        columns={[
          { label: 'Permission', render: (p) => <code>{p.code}</code>, nowrap: true },
          { label: 'Meaning', render: (p) => p.description },
          { label: 'Held by', render: (p) => (p.roles.length ? roleNames(p.roles) : 'No role') },
        ]}
        rowKey={(p) => p.code}
        empty="No permission is defined."
      />
    </>
  );
}

// ---------- ADM-102 invitations ----------

function InviteForm({ onDone }: { onDone: (i: AdminInvitation) => void }) {
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [roles, setRoles] = useState<AdminRole[]>([]);
  const [days, setDays] = useState(7);
  const invite = useAdminAction(
    (t, _: null) => adminData.inviteAdmin(t, { email: email.trim(), displayName: name.trim(), roles, expiresInDays: days }),
    (i) => {
      setEmail('');
      setName('');
      setRoles([]);
      onDone(i);
    },
  );
  return (
    <Card component="section" aria-label="New invitation" sx={{ mb: 3 }}>
      <CardContent>
        <Typography variant="h6" component="h2" sx={{ mb: 2 }}>Invite an admin</Typography>
        <Stack spacing={2}>
          <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2}>
            <TextField label="Work email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} fullWidth slotProps={{ htmlInput: { maxLength: 254 } }} />
            <TextField label="Name" value={name} onChange={(e) => setName(e.target.value)} fullWidth slotProps={{ htmlInput: { maxLength: 80 } }} />
            <TextField select label="Expires in" value={days} onChange={(e) => setDays(Number(e.target.value))} sx={{ minWidth: 140 }}>
              {[1, 3, 7, 14].map((d) => (
                <MenuItem key={d} value={d}>{d} day{d > 1 ? 's' : ''}</MenuItem>
              ))}
            </TextField>
          </Stack>
          <FormGroup row aria-label="Invitation roles">
            {ROLES.map((r) => (
              <FormControlLabel key={r} label={ROLE_LABELS[r]} control={<Checkbox checked={roles.includes(r)} onChange={(e) => setRoles((x) => (e.target.checked ? [...x, r] : x.filter((y) => y !== r)))} />} />
            ))}
          </FormGroup>
          {invite.isError && <Alert severity="error">{errorMessage(invite.error)}</Alert>}
          <Box>
            <Button variant="contained" disabled={invite.isPending || !email.trim() || name.trim().length < 2 || roles.length === 0} onClick={() => invite.mutate(null)}>
              Record invitation
            </Button>
          </Box>
        </Stack>
      </CardContent>
    </Card>
  );
}

export function InvitationsPage() {
  const { limit, page, offset, update, pick } = useListParams();
  const status = pick('status', INVITATION_STATUSES);
  const [notice, setNotice] = useState<string | null>(null);
  const list = useAdminQuery(['security-invitations', { status, limit, page }], (t) => adminData.adminInvitations(t, { status, limit, offset }), { keepPrevious: true });
  const revoke = useAdminAction((t, id: string) => adminData.revokeInvitation(t, id), (i) => setNotice(`Invitation for ${i.email} revoked.`));
  const columns: Column<AdminInvitation>[] = [
    { label: 'Email', render: (i) => i.email },
    { label: 'Name', render: (i) => i.displayName },
    { label: 'Roles', render: (i) => roleNames(i.roles) },
    { label: 'Status', render: (i) => <StatusChip value={i.status} /> },
    { label: 'Invited', render: (i) => `${formatDateTime(i.createdAt)} by ${i.invitedBy?.displayName ?? '—'}`, nowrap: true },
    { label: 'Expires', render: (i) => formatDateTime(i.expiresAt), nowrap: true },
    {
      label: 'Action',
      render: (i) =>
        i.status === 'PENDING' ? (
          <Button size="small" color="error" disabled={revoke.isPending} onClick={() => revoke.mutate(i.id)} aria-label={`Revoke invitation for ${i.email}`}>
            Revoke
          </Button>
        ) : null,
    },
  ];
  return (
    <>
      <PageHeader
        title="Admin invitations"
        screenId="ADM-102"
        description="Record who should become an admin and with which roles. Super admins only."
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        No email is sent yet. The account is created by the platform team with the provisioning command, which enrols the authenticator; the invitation then shows as accepted.
      </Alert>
      {notice && <Alert severity="success" sx={{ mb: 2 }} onClose={() => setNotice(null)}>{notice}</Alert>}
      {revoke.isError && <Alert severity="error" sx={{ mb: 2 }}>{errorMessage(revoke.error)}</Alert>}
      <InviteForm onDone={(i) => setNotice(`Invitation recorded for ${i.email}.`)} />
      <DataTable
        label="Invitations"
        query={list}
        columns={columns}
        rowKey={(i) => i.id}
        empty="No invitation matches."
        pagination={{ page, limit, update }}
        filters={
          <TextField select label="Status" value={status ?? ''} onChange={(e) => update({ status: (e.target.value as InvitationStatus) || null, page: null })} sx={{ minWidth: 160 }}>
            <MenuItem value="">All</MenuItem>
            {INVITATION_STATUSES.map((s) => (
              <MenuItem key={s} value={s}>{humanize(s)}</MenuItem>
            ))}
          </TextField>
        }
      />
    </>
  );
}

// ---------- ADM-103 audit logs ----------

const detailsText = (d: Record<string, unknown>) => {
  const s = JSON.stringify(d);
  return s === '{}' ? '—' : s.length > 160 ? `${s.slice(0, 157)}…` : s;
};

export function AuditLogsPage() {
  const { params, limit, page, offset, update } = useListParams();
  const q = params.get('q') ?? '';
  const actor = params.get('actor');
  const { from, to, fields } = useRange();
  const list = useAdminQuery(['security-audit', { q, actor, from, to, limit, page }], (t) => adminData.auditLog(t, { q, actor, from, to, limit, offset }), { keepPrevious: true });
  const columns: Column<AuditEntry>[] = [
    { label: 'When', render: (e) => formatDateTime(e.at), nowrap: true },
    {
      label: 'Who',
      render: (e) =>
        e.actor ? (
          <Button size="small" sx={{ textTransform: 'none', p: 0, minWidth: 0 }} onClick={() => update({ actor: e.actor!.id, page: null })}>
            {e.actor.displayName}
          </Button>
        ) : (
          'System'
        ),
    },
    { label: 'Action', render: (e) => <code>{e.action}</code> },
    { label: 'Target', render: (e) => (e.targetType ? `${e.targetType}${e.targetId ? ` ${e.targetId.slice(0, 8)}` : ''}` : '—') },
    { label: 'Details', render: (e) => <Typography variant="body2" sx={{ fontFamily: 'monospace', wordBreak: 'break-all' }}>{detailsText(e.details)}</Typography> },
    { label: 'IP', render: (e) => e.ipAddress ?? '—' },
  ];
  return (
    <>
      <PageHeader title="Audit logs" screenId="ADM-103" description="Append-only record of admin actions and sensitive views. Entries cannot be edited or deleted. Defaults to the last 30 days." />
      {actor && (
        <Alert severity="info" sx={{ mb: 2 }} action={<Button onClick={() => update({ actor: null, page: null })}>Show everyone</Button>}>
          Showing one admin's actions.
        </Alert>
      )}
      <DataTable
        label="Audit log"
        query={list}
        columns={columns}
        rowKey={(e) => e.id}
        empty="No audit entry matches."
        pagination={{ page, limit, update }}
        filters={
          <>
            <TextField label="Action or target" defaultValue={q} onBlur={(e) => update({ q: e.target.value.trim() || null, page: null })} onKeyDown={(e) => e.key === 'Enter' && update({ q: (e.target as HTMLInputElement).value.trim() || null, page: null })} slotProps={{ htmlInput: { maxLength: 100 } }} />
            {fields}
          </>
        }
      />
    </>
  );
}

// ---------- ADM-104 login attempts ----------

export function LoginAttemptsPage() {
  const { limit, page, offset, update, pick } = useListParams();
  const outcome = pick('outcome', LOGIN_OUTCOMES);
  const { from, to, fields } = useRange();
  const list = useAdminQuery(['security-logins', { outcome, from, to, limit, page }], (t) => adminData.loginAttempts(t, { outcome, from, to, limit, offset }), { keepPrevious: true });
  const columns: Column<LoginAttempt>[] = [
    { label: 'When', render: (l) => formatDateTime(l.at), nowrap: true },
    { label: 'Outcome', render: (l) => <StatusChip value={l.outcome} /> },
    { label: 'Account', render: (l) => l.account?.displayName ?? 'No matching account' },
    { label: 'Reason', render: (l) => l.reason ?? '—' },
    { label: 'Source', render: (l) => (l.source ? <code>{l.source}</code> : '—') },
  ];
  return (
    <>
      <PageHeader
        title="Login attempts"
        screenId="ADM-104"
        description="Admin web sign-in attempts. Unknown emails and IP addresses are stored only as keyed digests, so the source column is a digest prefix, not an address. Defaults to the last 7 days."
      />
      <DataTable
        label="Login attempts"
        query={list}
        columns={columns}
        rowKey={(l) => l.id}
        empty="No sign-in attempt in this period."
        pagination={{ page, limit, update }}
        filters={
          <>
            <TextField select label="Outcome" value={outcome ?? ''} onChange={(e) => update({ outcome: (e.target.value as LoginOutcome) || null, page: null })} sx={{ minWidth: 200 }}>
              <MenuItem value="">All</MenuItem>
              {LOGIN_OUTCOMES.map((o) => (
                <MenuItem key={o} value={o}>
                  {humanize(o)} ({list.data?.byOutcome[o] ?? 0})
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

// ---------- ADM-105 incidents ----------

export function IncidentsPage() {
  const data = useAdminQuery(['security-incidents'], (t) => adminData.securityIncidents(t));
  const incidents = { ...data, data: data.data?.incidents };
  const events = { ...data, data: data.data?.events };
  return (
    <>
      <PageHeader title="Security incidents" screenId="ADM-105" description="Recorded incidents and admin security events from the last 30 days. Read-only: incidents are recorded by the security team's runbook, not from here." />
      <Stack spacing={3}>
        <DataTable<SecurityIncidents['incidents'][number]>
          label="Incidents"
          query={incidents}
          columns={[
            { label: 'Opened', render: (i) => formatDateTime(i.openedAt), nowrap: true },
            { label: 'Severity', render: (i) => humanize(i.severity) },
            { label: 'Summary', render: (i) => i.summary },
            { label: 'Status', render: (i) => humanize(i.status) },
          ]}
          rowKey={(i) => i.id}
          empty="No security incident is recorded."
        />
        <DataTable<SecurityIncidents['events'][number]>
          label="Security events"
          query={events}
          columns={[
            { label: 'When', render: (e) => formatDateTime(e.at), nowrap: true },
            { label: 'Event', render: (e) => humanize(e.type) },
            { label: 'Severity', render: (e) => humanize(e.severity) },
            { label: 'Account', render: (e) => e.account?.displayName ?? '—' },
          ]}
          rowKey={(e) => e.id}
          empty="No security event in the last 30 days."
        />
      </Stack>
    </>
  );
}

// ---------- ADM-106 sessions ----------

export function AdminSessionsPage() {
  const { limit, page, offset, update } = useListParams();
  const [revoking, setRevoking] = useState<LiveSession | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const list = useAdminQuery(['security-sessions', { limit, page }], (t) => adminData.liveSessions(t, { limit, offset }), { keepPrevious: true });
  const revoke = useAdminAction(
    (t, id: string) => adminData.revokeAdminSession(t, id),
    () => {
      setNotice(`${revoking?.admin.displayName ?? 'The admin'} was signed out of that session.`);
      setRevoking(null);
    },
  );
  const canRevoke = list.data?.canRevoke ?? false;
  const { admin } = useSignedInAdmin();
  const columns: Column<LiveSession>[] = [
    { label: 'Admin', render: (s) => `${s.admin.displayName}${s.current ? ' (this session)' : ''}` },
    { label: 'Last active', render: (s) => formatDateTime(s.lastActiveAt), nowrap: true },
    { label: 'Started', render: (s) => formatDateTime(s.createdAt), nowrap: true },
    { label: 'Expires', render: (s) => formatDateTime(s.expiresAt), nowrap: true },
    { label: 'Browser', render: (s) => s.userAgent ?? '—' },
    { label: 'IP', render: (s) => s.ipAddress ?? '—' },
    ...(canRevoke
      ? [
          {
            label: 'Action',
            render: (s: LiveSession) =>
              s.admin.id === admin.id ? null : (
                <Button size="small" color="error" onClick={() => { revoke.reset(); setRevoking(s); }} aria-label={`Sign out ${s.admin.displayName}`}>
                  Sign out
                </Button>
              ),
          },
        ]
      : []),
  ];
  return (
    <>
      <PageHeader title="Admin sessions" screenId="ADM-106" description="Every live admin web session. Security admins can sign another admin out of a session; manage your own sessions under Account." />
      {notice && <Alert severity="success" sx={{ mb: 2 }} onClose={() => setNotice(null)}>{notice}</Alert>}
      <DataTable label="Admin sessions" query={list} columns={columns} rowKey={(s) => s.id} empty="No live admin session." pagination={{ page, limit, update }} />
      <ConfirmDialog
        open={!!revoking}
        title={`Sign out ${revoking?.admin.displayName ?? ''}?`}
        text="That browser must sign in again with password and authenticator. Recorded in the audit log."
        confirmLabel="Sign out"
        color="error"
        pending={revoke.isPending}
        error={revoke.error}
        onConfirm={() => revoking && revoke.mutate(revoking.id)}
        onClose={() => setRevoking(null)}
      />
    </>
  );
}

// ---------- ADM-107 approval workflows ----------

export function ApprovalWorkflowsPage() {
  const data = useAdminQuery(['security-workflows'], (t) => adminData.approvalWorkflows(t));
  return (
    <>
      <PageHeader title="Approval workflows" screenId="ADM-107" description="Maker-checker rules for money movements. The database refuses a decision where the checker is the maker." />
      <Alert severity="info" sx={{ mb: 2 }}>
        Approve and reject are not available: live refunds, payouts and settlements are not authorised. Workflow rules change only by migration.
      </Alert>
      <Loaded query={data}>
        {(w: ApprovalWorkflows) => (
          <Stack spacing={3}>
            <DataTable
              label="Workflows"
              query={{ ...data, data: w.workflows }}
              columns={[
                { label: 'Workflow', render: (x) => x.name },
                { label: 'Maker needs', render: (x) => <code>{x.makerPermission}</code> },
                { label: 'Checker needs', render: (x) => <code>{x.checkerPermission}</code> },
                { label: 'Rule', render: (x) => x.rule },
                { label: 'Decisions', render: (x) => formatCount(x.decisions), align: 'right' },
                { label: 'Last decision', render: (x) => (x.lastDecisionAt ? formatDateTime(x.lastDecisionAt) : '—'), nowrap: true },
              ]}
              rowKey={(x) => x.kind}
              empty="No workflow."
            />
            <DataTable
              label="Recent decisions"
              query={{ ...data, data: w.recent }}
              columns={[
                { label: 'Decided', render: (x) => formatDateTime(x.decidedAt), nowrap: true },
                { label: 'Workflow', render: (x) => humanize(x.kind) },
                { label: 'Decision', render: (x) => humanize(x.decision) },
                { label: 'Maker', render: (x) => x.maker?.displayName ?? '—' },
                { label: 'Checker', render: (x) => x.checker?.displayName ?? '—' },
              ]}
              rowKey={(x) => x.id}
              empty="No decision has been recorded."
            />
          </Stack>
        )}
      </Loaded>
    </>
  );
}

// ---------- ADM-108 privacy and retention ----------

export function PrivacyRetentionPage() {
  const data = useAdminQuery(['security-privacy'], (t) => adminData.privacyOverview(t));
  return (
    <>
      <PageHeader title="Data privacy and retention" screenId="ADM-108" description="Retention periods per record category, active legal holds and privacy request counts. Read-only; customer deletion requests are handled under Users." />
      <Loaded query={data}>
        {(p: PrivacyOverview) => (
          <Stack spacing={3}>
            <DataTable
              label="Retention policies"
              query={{ ...data, data: p.retention }}
              columns={[
                { label: 'Record category', render: (r) => humanize(r.category) },
                { label: 'Kept for', render: (r) => `${formatCount(r.retentionDays)} days`, align: 'right' },
                { label: 'Version', render: (r) => `${r.version} of ${r.versions}`, align: 'right' },
                { label: 'Effective', render: (r) => formatDateTime(r.effectiveAt), nowrap: true },
              ]}
              rowKey={(r) => r.category}
              empty="No retention policy is recorded yet. Retention periods must be approved and recorded before production."
            />
            <DataTable
              label="Legal holds"
              query={{ ...data, data: p.legalHolds }}
              columns={[
                { label: 'Customer', render: (h) => h.user?.displayName ?? '—' },
                { label: 'Reason', render: (h) => h.reason },
                { label: 'Placed', render: (h) => formatDateTime(h.placedAt), nowrap: true },
              ]}
              rowKey={(h) => h.id}
              empty={`No active legal hold.${p.releasedHolds ? ` ${formatCount(p.releasedHolds)} released.` : ''}`}
            />
            <DataTable
              label="Privacy requests"
              query={{ ...data, data: p.requests }}
              columns={[
                { label: 'Request', render: (r) => humanize(r.kind) },
                { label: 'Status', render: (r) => humanize(r.status) },
                { label: 'Count', render: (r) => formatCount(r.count), align: 'right' },
              ]}
              rowKey={(r) => `${r.kind}-${r.status}`}
              empty="No privacy request has been made."
            />
          </Stack>
        )}
      </Loaded>
    </>
  );
}
