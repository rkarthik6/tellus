/** System settings, ADM-109–116. Data: backend/app/admin_platform_api.py and operations.platform_*. */
import { useEffect, useState, type ReactNode } from 'react';
import { Alert, Box, Button, Card, Chip, MenuItem, Stack, Switch, Table, TableBody, TableCell, TableHead, TableRow, TextField, Typography } from '@mui/material';
import { useQueryClient } from '@tanstack/react-query';
import { adminData } from '../../api';
import { PageHeader } from '../../components/PageHeader';
import { StatusChip } from '../../components/StatusChip';
import type { FeatureFlag, NotificationTemplate, Setting, TemplateChannel } from '../../types/platform';
import { formatCount, formatDateTime, humanize } from '../../utils/format';
import { ConfirmDialog, DataTable, grid, KeyValue, Loaded, Section, useAdminAction, useAdminQuery } from '../partners/ui';

function YesNo({ ok, yes = 'Yes', no = 'No', warn }: { ok: boolean | null; yes?: string; no?: string; warn?: boolean }) {
  if (ok === null) return <Chip size="small" label="Not configured" />;
  return <Chip size="small" color={ok ? 'success' : warn ? 'warning' : 'default'} label={ok ? yes : no} />;
}

function Row({ label, children }: { label: string; children: ReactNode }) {
  return (
    <TableRow>
      <TableCell sx={{ width: '40%', color: 'text.secondary' }}>{label}</TableCell>
      <TableCell>{children}</TableCell>
    </TableRow>
  );
}

/** ADM-109. Key/value platform settings with optimistic versions (settings:manage to change). */
export function PlatformSettingsPage() {
  const list = useAdminQuery(['settings'], (t) => adminData.settings(t));
  const [editing, setEditing] = useState<Setting | 'new' | null>(null);
  return (
    <>
      <PageHeader
        title="Platform settings"
        screenId="ADM-109"
        description="Named configuration values stored as JSON. Each save bumps the version; if someone else saved in between, your save is refused so nothing is overwritten."
        actions={list.data?.canManage ? <Button variant="contained" onClick={() => setEditing('new')}>Add setting</Button> : undefined}
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Values are stored and audited here. Services read only the settings they document. Maintenance mode has its own screen.
      </Alert>
      <AppNameCard />
      {editing && <SettingForm setting={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      <DataTable
        label="Settings"
        query={{ ...list, data: list.data?.items }}
        rowKey={(s) => s.key}
        empty="No platform settings yet."
        columns={[
          { label: 'Key', render: (s) => <Box sx={{ fontFamily: 'monospace' }}>{s.key}</Box> },
          { label: 'Value', render: (s) => <Box sx={{ fontFamily: 'monospace', wordBreak: 'break-all' }}>{JSON.stringify(s.value)}</Box> },
          { label: 'Version', render: (s) => s.version, align: 'right' },
          { label: 'Updated', render: (s) => `${formatDateTime(s.updatedAt)}${s.updatedBy ? ` · ${s.updatedBy}` : ''}`, nowrap: true },
          { label: '', render: (s) => (list.data?.canManage ? <Button size="small" onClick={() => setEditing(s)}>Edit</Button> : null), align: 'right' },
        ]}
      />
    </>
  );
}

/** The app name shown in the admin web and the mobile app (0048). */
function AppNameCard() {
  const q = useAdminQuery(['branding'], (t) => adminData.branding(t));
  const client = useQueryClient();
  const [draft, setDraft] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);
  const save = useAdminAction((t, name: string) => adminData.saveBranding(t, name, q.data?.version ?? 0), async () => {
    setDraft(null);
    setSaved(true);
    await client.invalidateQueries({ queryKey: ['branding'] });
  });
  const b = q.data;
  const value = draft ?? b?.appName ?? '';
  const trimmed = value.replace(/\s+/g, ' ').trim();
  const invalid = trimmed.length < 2 || trimmed.length > 40 || /[<>]/.test(trimmed);
  return (
    <Card sx={{ p: 2, mb: 2 }}>
      <Typography variant="h3" sx={{ mb: 1 }}>
        App name
      </Typography>
      <Typography variant="body2" color="text.secondary" sx={{ mb: 2 }}>
        The name shown at the top of this admin portal, on its sign-in screens and in the mobile app. The app's icon label
        on phones comes from the installed build and does not change here.
      </Typography>
      {b && (
        <Stack spacing={2} sx={{ maxWidth: 480 }}>
          <TextField
            label="App name"
            value={value}
            disabled={!b.canManage}
            onChange={(e) => {
              setDraft(e.target.value);
              setSaved(false);
            }}
            error={draft !== null && invalid}
            helperText={draft !== null && invalid ? '2 to 40 characters, without < or >' : b.version ? `Version ${b.version} · ${formatDateTime(b.updatedAt)}${b.updatedBy ? ` · ${b.updatedBy}` : ''}` : 'Default name, never changed'}
            slotProps={{ htmlInput: { maxLength: 40 } }}
          />
          {save.isError && <Alert severity="error">{(save.error as Error).message}</Alert>}
          {saved && <Alert severity="success">Saved. Open screens and the mobile app pick up the new name within a minute.</Alert>}
          {b.canManage && (
            <Stack direction="row" spacing={2}>
              <Button variant="contained" disabled={draft === null || invalid || trimmed === b.appName || save.isPending} onClick={() => save.mutate(trimmed)}>
                Save app name
              </Button>
              {draft !== null && <Button onClick={() => setDraft(null)}>Cancel</Button>}
            </Stack>
          )}
        </Stack>
      )}
    </Card>
  );
}

function SettingForm({ setting, onClose }: { setting: Setting | null; onClose: () => void }) {
  const [key, setKey] = useState(setting?.key ?? '');
  const [raw, setRaw] = useState(setting ? JSON.stringify(setting.value, null, 2) : '');
  let parsed: { ok: true; value: unknown } | { ok: false } = { ok: false };
  try {
    parsed = { ok: true, value: JSON.parse(raw) };
  } catch {
    parsed = { ok: false };
  }
  const save = useAdminAction((t, value: unknown) => adminData.saveSetting(t, key.trim(), value, setting?.version ?? null), onClose);
  return (
    <Card sx={{ p: 2, mb: 2 }}>
      <Typography variant="h3" sx={{ mb: 2 }}>
        {setting ? `Edit ${setting.key} (version ${setting.version})` : 'Add setting'}
      </Typography>
      <Stack spacing={2}>
        <TextField label="Key" value={key} disabled={!!setting} onChange={(e) => setKey(e.target.value.toLowerCase())} helperText="Lowercase letters, digits, dots and underscores, e.g. support.reply_hours" />
        <TextField
          label="Value (JSON)"
          value={raw}
          onChange={(e) => setRaw(e.target.value)}
          multiline
          minRows={3}
          error={raw.trim() !== '' && !parsed.ok}
          helperText={raw.trim() !== '' && !parsed.ok ? 'Not valid JSON. Text needs quotes, e.g. "hello".' : 'Numbers, true/false, "text", lists or objects'}
          slotProps={{ htmlInput: { style: { fontFamily: 'monospace' } } }}
        />
        {save.isError && <Alert severity="error">{(save.error as Error).message}</Alert>}
        <Stack direction="row" spacing={2}>
          <Button variant="contained" disabled={!parsed.ok || key.trim().length < 3 || save.isPending} onClick={() => parsed.ok && save.mutate(parsed.value)}>
            Save
          </Button>
          <Button onClick={onClose}>Cancel</Button>
        </Stack>
      </Stack>
    </Card>
  );
}

/** ADM-110. Configuration presence only; secrets are never sent to the browser. */
export function PaymentGatewayPage() {
  const q = useAdminQuery(['settings', 'payment-gateway'], (t) => adminData.paymentGateway(t));
  return (
    <>
      <PageHeader title="Payment gateway status" screenId="ADM-110" description="How the API is configured to take payments. Secrets are never shown; only whether they are set." />
      <Loaded query={q}>
        {(g) => (
          <Stack spacing={2}>
            {g.liveEnabled ? (
              <Alert severity="error">LIVE_PAYMENTS_ENABLED is set. Live payments need separate approval and are refused by this build.</Alert>
            ) : (
              <Alert severity="info">Live payments are disabled. Only Razorpay test-mode keys are accepted.</Alert>
            )}
            <Card>
              <Table aria-label="Gateway configuration">
                <TableBody>
                  <Row label="Provider">{humanize(g.provider)}</Row>
                  <Row label="Mode">{g.mode ? <StatusChip status={g.mode === 'test' ? 'ACTIVE' : 'FAILED'} label={g.mode === 'test' ? 'Test mode' : 'Live key (refused)'} /> : '—'}</Row>
                  <Row label="Key ID">{g.keyIdPrefix ? <Box component="span" sx={{ fontFamily: 'monospace' }}>{g.keyIdPrefix}</Box> : 'Not configured'}</Row>
                  <Row label="Key secret"><YesNo ok={g.keySecretConfigured} yes="Set" no="Not set" warn /></Row>
                  <Row label="Webhook secret"><YesNo ok={g.webhookSecretConfigured} yes="Set" no="Not set" warn /></Row>
                  <Row label="Ready to take test payments"><YesNo ok={g.usable} warn /></Row>
                </TableBody>
              </Table>
            </Card>
            <Section title="Webhook inbox">
              <WebhookSummary counts={g.webhooks} />
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

function WebhookSummary({ counts }: { counts: { byStatus: Record<string, number>; lastReceivedAt: string | null } }) {
  const entries = Object.entries(counts.byStatus);
  return (
    <Stack spacing={1}>
      <Typography>Last received: {formatDateTime(counts.lastReceivedAt)}</Typography>
      {entries.length ? (
        <Stack direction="row" sx={{ gap: 1, flexWrap: 'wrap' }}>
          {entries.map(([s, n]) => <Chip key={s} label={`${humanize(s)}: ${formatCount(n)}`} />)}
        </Stack>
      ) : (
        <Typography color="text.secondary">No provider webhooks received yet.</Typography>
      )}
    </Stack>
  );
}

/** ADM-111. */
export function FirebasePage() {
  const q = useAdminQuery(['settings', 'firebase'], (t) => adminData.firebase(t));
  return (
    <>
      <PageHeader title="Firebase integration status" screenId="ADM-111" description="How the API verifies customer sign-in. Credential file paths and keys are not shown." />
      <Loaded query={q}>
        {(f) => (
          <Stack spacing={2}>
            {(f.localDevSignIn || f.mockIdentity) && (
              <Alert severity="warning">Developer sign-in is on: test accounts can sign in without Firebase. Turn it off before any real launch.</Alert>
            )}
            <Card>
              <Table aria-label="Firebase configuration">
                <TableBody>
                  <Row label="Project">{f.projectId ?? 'Not configured'}</Row>
                  <Row label="Service account configured"><YesNo ok={f.credentialsConfigured} warn /></Row>
                  <Row label="Service account file present"><YesNo ok={f.credentialsFilePresent} warn /></Row>
                  <Row label="Developer sign-in (local)"><YesNo ok={f.localDevSignIn} yes="On" no="Off" /></Row>
                  <Row label="Mock identity server"><YesNo ok={f.mockIdentity} yes="On" no="Off" /></Row>
                  <Row label="Account store">{humanize(f.identityStore)}</Row>
                </TableBody>
              </Table>
            </Card>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

/** ADM-112. Templates with immutable versions (settings:manage). */
export function NotificationTemplatesPage() {
  const list = useAdminQuery(['settings', 'templates'], (t) => adminData.templates(t));
  const [editing, setEditing] = useState<NotificationTemplate | 'new' | null>(null);
  return (
    <>
      <PageHeader
        title="Notification templates"
        screenId="ADM-112"
        description="Messages sent to customers and owners. Every change creates a new version; earlier versions are kept for the record."
        actions={<Button variant="contained" onClick={() => setEditing('new')}>New template</Button>}
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Notification sending is not connected yet, so templates are prepared here ahead of time. Use {'{{name}}'}-style placeholders.
      </Alert>
      {editing && <TemplateForm template={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      <Loaded query={list}>
        {(items) =>
          items.length === 0 ? (
            <Alert severity="info">No templates yet.</Alert>
          ) : (
            <Stack spacing={2}>
              {items.map((t) => {
                const latest = t.versions[0];
                return (
                  <Card key={t.id} sx={{ p: 2 }}>
                    <Stack direction="row" spacing={1} sx={{ alignItems: 'center', mb: 1 }}>
                      <Typography variant="h3" sx={{ fontFamily: 'monospace' }}>{t.code}</Typography>
                      <Chip size="small" label={t.channel} />
                      <Chip size="small" variant="outlined" label={`v${latest?.version ?? 0}`} />
                      <Box sx={{ flex: 1 }} />
                      <Button size="small" onClick={() => setEditing(t)}>New version</Button>
                    </Stack>
                    {latest?.subject && <Typography sx={{ fontWeight: 600 }}>{latest.subject}</Typography>}
                    <Typography sx={{ whiteSpace: 'pre-wrap' }}>{latest?.body}</Typography>
                    {t.versions.length > 1 && (
                      <Typography variant="body2" color="text.secondary" sx={{ mt: 1 }}>
                        {t.versions.length - 1} earlier version{t.versions.length === 2 ? '' : 's'} kept.
                      </Typography>
                    )}
                  </Card>
                );
              })}
            </Stack>
          )
        }
      </Loaded>
    </>
  );
}

function TemplateForm({ template, onClose }: { template: NotificationTemplate | null; onClose: () => void }) {
  const latest = template?.versions[0];
  const [code, setCode] = useState('');
  const [channel, setChannel] = useState<TemplateChannel>(template?.channel ?? 'SMS');
  const [subject, setSubject] = useState(latest?.subject ?? '');
  const [body, setBody] = useState(latest?.body ?? '');
  const save = useAdminAction(
    (t, _: null) =>
      template
        ? adminData.addTemplateVersion(t, template.id, channel === 'EMAIL' ? subject : null, body)
        : adminData.createTemplate(t, code, channel, channel === 'EMAIL' ? subject : null, body),
    onClose,
  );
  const limit = channel === 'SMS' ? 480 : 2000;
  return (
    <Card sx={{ p: 2, mb: 2 }}>
      <Typography variant="h3" sx={{ mb: 2 }}>{template ? `New version of ${template.code}` : 'New template'}</Typography>
      <Stack spacing={2}>
        {!template && (
          <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2}>
            <TextField label="Code" value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} helperText="e.g. BOOKING_CONFIRMED" slotProps={{ htmlInput: { maxLength: 30 } }} />
            <TextField select label="Channel" value={channel} onChange={(e) => setChannel(e.target.value as TemplateChannel)} sx={{ minWidth: 160 }}>
              <MenuItem value="SMS">SMS</MenuItem>
              <MenuItem value="EMAIL">Email</MenuItem>
              <MenuItem value="PUSH">Push</MenuItem>
            </TextField>
          </Stack>
        )}
        {channel === 'EMAIL' && <TextField label="Subject" value={subject} onChange={(e) => setSubject(e.target.value)} slotProps={{ htmlInput: { maxLength: 150 } }} />}
        <TextField label="Message" value={body} onChange={(e) => setBody(e.target.value)} multiline minRows={3} helperText={`${body.length}/${limit}`} error={body.length > limit} />
        {save.isError && <Alert severity="error">{(save.error as Error).message}</Alert>}
        <Stack direction="row" spacing={2}>
          <Button
            variant="contained"
            disabled={save.isPending || !body.trim() || body.length > limit || (!template && code.trim().length < 2) || (channel === 'EMAIL' && !subject.trim())}
            onClick={() => save.mutate(null)}
          >
            Save version
          </Button>
          <Button onClick={onClose}>Cancel</Button>
        </Stack>
      </Stack>
    </Card>
  );
}

/** ADM-113. */
export function FeatureFlagsPage() {
  const list = useAdminQuery(['settings', 'flags'], (t) => adminData.featureFlags(t));
  const [code, setCode] = useState('');
  const [description, setDescription] = useState('');
  const [toggling, setToggling] = useState<FeatureFlag | null>(null);
  const create = useAdminAction((t, _: null) => adminData.saveFeatureFlag(t, code, false, description || null), () => {
    setCode('');
    setDescription('');
  });
  const toggle = useAdminAction((t, f: FeatureFlag) => adminData.saveFeatureFlag(t, f.code, !f.enabled, null), () => setToggling(null));
  const canManage = !!list.data?.canManage;
  return (
    <>
      <PageHeader title="Feature flags" screenId="ADM-113" description="Switches that let features be turned on gradually. New flags start off. Every change is audited." />
      {canManage && (
        <Card sx={{ p: 2, mb: 2 }}>
          <Stack direction={{ xs: 'column', md: 'row' }} spacing={2} sx={{ alignItems: { md: 'flex-start' } }}>
            <TextField label="New flag code" value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} slotProps={{ htmlInput: { maxLength: 30 } }} />
            <TextField label="What it controls" value={description} onChange={(e) => setDescription(e.target.value)} sx={{ flex: 1 }} slotProps={{ htmlInput: { maxLength: 200 } }} />
            <Button variant="contained" disabled={code.trim().length < 2 || create.isPending} onClick={() => create.mutate(null)}>Add flag</Button>
          </Stack>
          {create.isError && <Alert severity="error" sx={{ mt: 2 }}>{(create.error as Error).message}</Alert>}
        </Card>
      )}
      <DataTable
        label="Feature flags"
        query={{ ...list, data: list.data?.items }}
        rowKey={(f) => f.id}
        empty="No feature flags yet."
        columns={[
          { label: 'Flag', render: (f) => <Box sx={{ fontFamily: 'monospace' }}>{f.code}</Box> },
          { label: 'Description', render: (f) => f.description ?? '—' },
          { label: 'Updated', render: (f) => `${formatDateTime(f.updatedAt)}${f.updatedBy ? ` · ${f.updatedBy}` : ''}`, nowrap: true },
          { label: 'On', render: (f) => <Switch checked={f.enabled} disabled={!canManage} onChange={() => setToggling(f)} slotProps={{ input: { 'aria-label': `Toggle ${f.code}` } }} />, align: 'right' },
        ]}
      />
      <ConfirmDialog
        open={!!toggling}
        title={toggling?.enabled ? `Turn off ${toggling?.code}` : `Turn on ${toggling?.code}`}
        text="The change takes effect for everyone using the feature."
        confirmLabel={toggling?.enabled ? 'Turn off' : 'Turn on'}
        color={toggling?.enabled ? 'warning' : 'success'}
        pending={toggle.isPending}
        error={toggle.error}
        onClose={() => { setToggling(null); toggle.reset(); }}
        onConfirm={() => toggling && toggle.mutate(toggling)}
      />
    </>
  );
}

function duration(seconds: number) {
  const d = Math.floor(seconds / 86400);
  const h = Math.floor((seconds % 86400) / 3600);
  const m = Math.floor((seconds % 3600) / 60);
  return d ? `${d} d ${h} h` : h ? `${h} h ${m} min` : `${m} min`;
}

/** ADM-114. */
export function HealthPage() {
  const q = useAdminQuery(['settings', 'health'], (t) => adminData.health(t));
  return (
    <>
      <PageHeader title="API and system health" screenId="ADM-114" description="Live checks from the API server. Refresh to check again." actions={<Button onClick={() => q.refetch()}>Refresh</Button>} />
      <Loaded query={q}>
        {(h) => (
          <Box sx={grid}>
            <Section title="API" action={<StatusChip status="ACTIVE" label="Up" />}>
              <Stack spacing={1}>
                <KeyValue label="Version">{h.api.version}</KeyValue>
                <KeyValue label="Environment">{h.api.environment}</KeyValue>
                <KeyValue label="Uptime">{duration(h.api.uptimeSeconds)}</KeyValue>
              </Stack>
            </Section>
            <Section title="Database" action={<StatusChip status={h.database.reachable ? 'ACTIVE' : 'FAILED'} label={h.database.reachable ? 'Reachable' : 'Unreachable'} />}>
              <Stack spacing={1}>
                <KeyValue label="Round trip">{h.database.roundTripMs} ms</KeyValue>
                <KeyValue label="Migration">{h.database.migration}</KeyValue>
                <KeyValue label="PostgreSQL">{h.database.postgres}</KeyValue>
              </Stack>
            </Section>
            <Section title="Redis" action={<StatusChip status={h.redis.reachable ? 'ACTIVE' : h.redis.configured ? 'FAILED' : 'INACTIVE'} label={h.redis.reachable ? 'Reachable' : h.redis.configured ? 'Unreachable' : 'Not configured'} />}>
              <Typography variant="body2" color="text.secondary">Used for rate limits. Without it, limits fall back to each API process.</Typography>
            </Section>
            <Section title="Data stores">
              <Stack spacing={1}>
                {Object.entries(h.stores).map(([k, v]) => <KeyValue key={k} label={humanize(k)}>{v ? humanize(v) : 'Default'}</KeyValue>)}
              </Stack>
            </Section>
          </Box>
        )}
      </Loaded>
    </>
  );
}

/** ADM-115. */
export function JobsPage() {
  const q = useAdminQuery(['settings', 'jobs'], (t) => adminData.jobs(t));
  return (
    <>
      <PageHeader title="Background jobs" screenId="ADM-115" description="Queued work, events waiting to be published, and payment webhooks." actions={<Button onClick={() => q.refetch()}>Refresh</Button>} />
      <Loaded query={q}>
        {(j) => (
          <Stack spacing={2}>
            <Section title="Event outbox" action={<StatusChip status={j.outbox.pending ? 'PENDING' : 'ACTIVE'} label={`${formatCount(j.outbox.pending)} pending`} />}>
              <Typography sx={{ mb: 1 }}>
                {formatCount(j.outbox.published)} published. Oldest pending: {formatDateTime(j.outbox.oldestPendingAt)}
              </Typography>
              {j.outbox.byType.length > 0 && (
                <Table size="small" aria-label="Outbox by type">
                  <TableHead><TableRow><TableCell>Event</TableCell><TableCell align="right">Pending</TableCell><TableCell align="right">Published</TableCell></TableRow></TableHead>
                  <TableBody>
                    {j.outbox.byType.map((o) => (
                      <TableRow key={o.type}><TableCell sx={{ fontFamily: 'monospace' }}>{o.type}</TableCell><TableCell align="right">{formatCount(o.pending)}</TableCell><TableCell align="right">{formatCount(o.published)}</TableCell></TableRow>
                    ))}
                  </TableBody>
                </Table>
              )}
            </Section>
            <Section title="Payment webhooks"><WebhookSummary counts={j.webhooks} /></Section>
            <Section title="Jobs">
              {j.recentJobs.length === 0 ? (
                <Typography color="text.secondary">No scheduled jobs. The refund worker runs inside the API and records its work on each refund.</Typography>
              ) : (
                <Table size="small" aria-label="Recent jobs">
                  <TableHead><TableRow><TableCell>Type</TableCell><TableCell>Status</TableCell><TableCell>Scheduled</TableCell><TableCell align="right">Attempts</TableCell></TableRow></TableHead>
                  <TableBody>
                    {j.recentJobs.map((r) => (
                      <TableRow key={r.id}><TableCell>{r.type}</TableCell><TableCell><StatusChip status={r.status} /></TableCell><TableCell>{formatDateTime(r.scheduledAt)}</TableCell><TableCell align="right">{r.attempts}</TableCell></TableRow>
                    ))}
                  </TableBody>
                </Table>
              )}
            </Section>
          </Stack>
        )}
      </Loaded>
    </>
  );
}

/** ADM-116. While on, customer routes return 503 with the message; admin and sign-in stay open. */
export function MaintenancePage() {
  const q = useAdminQuery(['settings', 'maintenance'], (t) => adminData.maintenance(t));
  const [message, setMessage] = useState('');
  const [confirm, setConfirm] = useState<boolean | null>(null);
  useEffect(() => {
    if (q.data?.message) setMessage(q.data.message);
  }, [q.data?.message]);
  const save = useAdminAction((t, enabled: boolean) => adminData.setMaintenance(t, enabled, enabled ? message : null), () => setConfirm(null));
  return (
    <>
      <PageHeader
        title="Maintenance mode"
        screenId="ADM-116"
        description="Pauses the customer app: searching, booking and payments answer with your message. The admin console and sign-in keep working. Takes effect within 15 seconds."
      />
      <Loaded query={q}>
        {(m) => (
          <Stack spacing={2}>
            <Alert severity={m.enabled ? 'warning' : 'success'}>
              {m.enabled ? `Maintenance is ON. Customers see: “${m.message}”` : 'The customer app is running normally.'}
              {m.updatedAt && ` Last changed ${formatDateTime(m.updatedAt)}${m.updatedBy ? ` by ${m.updatedBy}` : ''}.`}
            </Alert>
            {m.canManage ? (
              <Card sx={{ p: 2 }}>
                <Stack spacing={2}>
                  <TextField
                    label="Message for customers"
                    value={message}
                    onChange={(e) => setMessage(e.target.value)}
                    helperText={`${message.trim().length}/200, at least 5 characters`}
                    slotProps={{ htmlInput: { maxLength: 200 } }}
                    disabled={m.enabled}
                  />
                  <Box>
                    {m.enabled ? (
                      <Button variant="contained" color="success" onClick={() => setConfirm(false)}>Turn maintenance off</Button>
                    ) : (
                      <Button variant="contained" color="warning" disabled={message.trim().length < 5} onClick={() => setConfirm(true)}>Turn maintenance on</Button>
                    )}
                  </Box>
                </Stack>
              </Card>
            ) : (
              <Typography color="text.secondary">Changing maintenance mode needs settings:manage.</Typography>
            )}
            <ConfirmDialog
              open={confirm !== null}
              title={confirm ? 'Turn maintenance on' : 'Turn maintenance off'}
              text={confirm ? 'Customers will not be able to search, book or pay until you turn it off.' : 'The customer app starts working again.'}
              confirmLabel={confirm ? 'Turn on' : 'Turn off'}
              color={confirm ? 'warning' : 'success'}
              pending={save.isPending}
              error={save.error}
              onClose={() => { setConfirm(null); save.reset(); }}
              onConfirm={() => confirm !== null && save.mutate(confirm)}
            />
          </Stack>
        )}
      </Loaded>
    </>
  );
}
