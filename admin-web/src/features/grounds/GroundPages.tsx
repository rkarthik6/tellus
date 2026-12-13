/** Grounds, ADM-029–040. Data: backend/database/admin_partners.sql (organization.admin_*). */
import { useEffect, useState, type ReactNode } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import {
  Alert,
  Box,
  Button,
  Card,
  Chip,
  Link,
  MenuItem,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableRow,
  TextField,
  Tooltip,
  Typography,
} from '@mui/material';
import CloseIcon from '@mui/icons-material/Close';
import { adminData } from '../../api';
import { useAuth } from '../../auth/AuthContext';
import type { Permission } from '../../permissions/roles';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import {
  CLOSURE_VIEWS,
  GROUND_VERIFICATIONS,
  type CalendarEntry,
  type Closure,
  type ClosureView,
  type GroundDetail,
  type GroundSummary,
  type GroundVerification,
  type GroundView,
  type HoursChange,
} from '../../types/partners';
import { formatDateTime, formatMatchTime, formatMoney, humanize } from '../../utils/format';
import { ConfirmDialog, Crumbs, DataTable, grid, GroundPicker, KeyValue, Loaded, Section, useAdminAction, useAdminQuery, type Column } from '../partners/ui';

const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

const verificationColor: Record<GroundVerification, string> = { PENDING: 'PENDING', APPROVED: 'ACTIVE', REJECTED: 'CANCELLED', UNREVIEWED: 'INACTIVE' };

export function VerificationChip({ v }: { v: GroundVerification }) {
  return <StatusChip status={verificationColor[v]} label={humanize(v)} />;
}

const groundColumns: Column<GroundSummary>[] = [
  {
    label: 'Ground',
    render: (g) => (
      <Link component={RouterLink} to={`/grounds/${g.id}`} underline="hover">
        {g.name}
      </Link>
    ),
  },
  {
    label: 'Owner',
    render: (g) => (
      <Link component={RouterLink} to={`/owners/${g.owner.id}`} underline="hover" color="inherit">
        {g.owner.name}
      </Link>
    ),
  },
  { label: 'Location', render: (g) => g.city ?? g.location ?? '—' },
  { label: 'Verification', render: (g) => <VerificationChip v={g.verification} /> },
  { label: 'Status', render: (g) => <StatusChip status={g.active ? 'ACTIVE' : 'INACTIVE'} /> },
  { label: 'Areas', render: (g) => g.areas, align: 'right' },
  { label: 'Full ground', render: (g) => formatMoney(g.fullMinor), align: 'right', nowrap: true },
  { label: 'Source', render: (g) => humanize(g.source) },
];

/** A static table of grounds (owner profile). */
export function GroundsTable({ rows, empty }: { rows: GroundSummary[]; empty: string }) {
  return (
    <DataTable label="Grounds" query={{ data: rows, isFetching: false, isError: false, isSuccess: true, error: null }} columns={groundColumns} rowKey={(g) => g.id} empty={empty} />
  );
}

function GroundList({ id, title, description, view, extra, columns = groundColumns }: {
  id: string;
  title: string;
  description: ReactNode;
  view: GroundView;
  extra?: ReactNode;
  columns?: Column<GroundSummary>[];
}) {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const verification = view === 'PENDING' ? null : pick<GroundVerification>('verification', GROUND_VERIFICATIONS);
  const list = useAdminQuery(['grounds', { view, q, verification, limit, page }], (t) => adminData.grounds(t, { view, q, verification, limit, offset }), {
    keepPrevious: true,
  });
  return (
    <>
      <PageHeader title={title} screenId={id} description={description} />
      {extra}
      <DataTable
        label={title}
        query={list}
        columns={columns}
        rowKey={(g) => g.id}
        empty={q || verification ? 'No grounds match these filters.' : view === 'PENDING' ? 'No grounds are waiting for verification.' : 'No grounds here.'}
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Ground, owner, location or ground ID" />
            {view !== 'PENDING' && (
              <TextField select label="Verification" value={verification ?? ''} onChange={(e) => update({ verification: e.target.value || null, page: null })} sx={{ minWidth: 180 }}>
                <MenuItem value="">All</MenuItem>
                {GROUND_VERIFICATIONS.map((v) => (
                  <MenuItem key={v} value={v}>
                    {humanize(v)}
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

/** ADM-029. */
export function AllGroundsPage() {
  return (
    <GroundList
      id="ADM-029"
      view="ALL"
      title="All grounds"
      description="Every ground on pitchGo. Grounds added by owners need verification; seeded catalogue grounds are listed as unreviewed."
    />
  );
}

/** ADM-030. */
export function PendingGroundsPage() {
  return (
    <GroundList
      id="ADM-030"
      view="PENDING"
      title="Pending ground approvals"
      description="Grounds added by owners that no admin has verified yet. They are bookable while pending; rejecting one takes it off the app."
    />
  );
}

/** ADM-040. */
export function InactiveGroundsPage() {
  return (
    <GroundList
      id="ADM-040"
      view="INACTIVE"
      title="Suspended and inactive grounds"
      description="Grounds hidden from customers, because an owner or admin deactivated them or verification was rejected. Existing bookings are kept."
    />
  );
}

/** ADM-033. Image labels per ground; real photos are not stored yet. */
export function ImageModerationPage() {
  const { can } = useAuth();
  const [target, setTarget] = useState<{ ground: GroundSummary; label: string } | null>(null);
  const action = useAdminAction(
    (t, a: { id: string; label: string; reason: string }) => adminData.removeGroundImage(t, a.id, a.label, a.reason),
    () => setTarget(null),
  );
  const columns: Column<GroundSummary>[] = [
    groundColumns[0]!,
    groundColumns[1]!,
    {
      label: 'Images',
      render: (g) => (
        <Stack direction="row" spacing={1} sx={{ flexWrap: 'wrap', gap: 1 }}>
          {g.imageLabels.map((label) => (
            <Chip
              key={label}
              label={label}
              size="small"
              onDelete={can('grounds:verify') ? () => setTarget({ ground: g, label }) : undefined}
              deleteIcon={
                <Tooltip title="Remove image">
                  <CloseIcon />
                </Tooltip>
              }
            />
          ))}
        </Stack>
      ),
    },
    groundColumns[3]!,
  ];
  return (
    <>
      <GroundList
        id="ADM-033"
        view="IMAGES"
        title="Ground image moderation"
        columns={columns}
        description="Images that owners attached to their grounds. Remove anything that is misleading, unsafe or shows people without consent."
        extra={
          <Alert severity="info" sx={{ mb: 2 }}>
            The app stores image captions only; photo upload is not built yet. Removing an image removes its caption from the ground listing.
          </Alert>
        }
      />
      <ConfirmDialog
        open={!!target}
        title="Remove image"
        text={target && <>Remove “{target.label}” from {target.ground.name}?</>}
        confirmLabel="Remove image"
        color="error"
        reason="required"
        pending={action.isPending}
        error={action.error}
        onClose={() => {
          setTarget(null);
          action.reset();
        }}
        onConfirm={(reason) => target && action.mutate({ id: target.ground.id, label: target.label, reason: reason! })}
      />
    </>
  );
}

function useGround() {
  const { groundId = '' } = useParams();
  return { groundId, query: useAdminQuery(['ground', groundId], (t) => adminData.ground(t, groundId)) };
}

type Tab = 'details' | 'verification' | 'areas' | 'facilities' | 'hours';
const TABS: [Tab, string, string, Permission][] = [
  ['details', 'Details', '', 'grounds:view'],
  ['verification', 'Verification', '/verification', 'grounds:verify'],
  ['areas', 'Playing areas', '/areas', 'grounds:manage'],
  ['facilities', 'Facilities', '/facilities', 'grounds:manage'],
  ['hours', 'Operating hours', '/hours', 'grounds:manage'],
];

function GroundFrame({ id, screen, title, current, children }: { id: string; screen: string; title: string; current: Tab; children: (g: GroundDetail) => ReactNode }) {
  const { query } = useGround();
  const { can } = useAuth();
  return (
    <>
      <Crumbs items={[['All grounds', '/grounds'], [query.data?.name ?? 'Ground', current === 'details' ? undefined : `/grounds/${id}`], ...(current === 'details' ? [] : [[title] as [string]])]} />
      <PageHeader title={current === 'details' ? (query.data?.name ?? title) : title} screenId={screen} />
      <Stack direction="row" spacing={1} sx={{ mb: 2, flexWrap: 'wrap', gap: 1 }}>
        {TABS.filter((t) => can(t[3])).map(([key, label, suffix]) => (
          <Button key={key} component={RouterLink} to={`/grounds/${id}${suffix}`} size="small" variant={key === current ? 'contained' : 'outlined'}>
            {label}
          </Button>
        ))}
        <Button component={RouterLink} to={`/grounds/availability?ground=${id}`} size="small" variant="text">
          Availability
        </Button>
      </Stack>
      <Loaded query={query}>{children}</Loaded>
    </>
  );
}

function ClosureList({ rows }: { rows: Closure[] }) {
  if (!rows.length) return <Typography color="text.secondary">No upcoming closures.</Typography>;
  return (
    <Stack spacing={1}>
      {rows.map((c) => (
        <Typography key={c.id} variant="body2">
          {formatMatchTime(c.startsAt, c.endsAt)} · {c.area.name} · {humanize(c.kind)} {c.reason ? `· ${c.reason}` : ''}
        </Typography>
      ))}
    </Stack>
  );
}

/** ADM-031. */
export function GroundDetailPage() {
  const { groundId } = useGround();
  return (
    <GroundFrame id={groundId} screen="ADM-031" title="Ground details" current="details">
      {(g) => (
        <Stack spacing={2}>
          <Section title="Overview" action={<Stack direction="row" spacing={1}><VerificationChip v={g.verification} /><StatusChip status={g.active ? 'ACTIVE' : 'INACTIVE'} /></Stack>}>
            <Box sx={grid}>
              <KeyValue label="Owner">
                <Link component={RouterLink} to={`/owners/${g.owner.id}`} underline="hover">
                  {g.owner.name}
                </Link>
              </KeyValue>
              <KeyValue label="City">{g.city}</KeyValue>
              <KeyValue label="Location">{g.location}</KeyValue>
              <KeyValue label="Full-ground price">{formatMoney(g.fullMinor)}</KeyValue>
              <KeyValue label="Source">{g.source === 'OWNER' ? 'Added by the owner' : 'Seeded catalogue'}</KeyValue>
              <KeyValue label="Last updated">{formatDateTime(g.updatedAt)}</KeyValue>
              <KeyValue label="Facilities">{g.facilities.length ? g.facilities.join(', ') : 'None listed'}</KeyValue>
              <KeyValue label="Images">{g.imageLabels.length ? g.imageLabels.join(', ') : 'None'}</KeyValue>
              <KeyValue label="Ground ID">
                <Box component="span" sx={{ fontFamily: 'monospace', fontSize: 13 }}>
                  {g.id}
                </Box>
              </KeyValue>
            </Box>
          </Section>
          <Section title={`Playing areas (${g.areas})`}>
            <AreaTable g={g} />
          </Section>
          <Section title="Upcoming closures" action={<Button component={RouterLink} to={`/grounds/closures?ground=${g.id}`} size="small">Manage closures</Button>}>
            <ClosureList rows={g.closures} />
          </Section>
        </Stack>
      )}
    </GroundFrame>
  );
}

/** ADM-032. Approve or reject (grounds:verify). Rejecting deactivates the ground. */
export function GroundVerificationPage() {
  const { groundId } = useGround();
  const [choice, setChoice] = useState<'APPROVED' | 'REJECTED' | null>(null);
  const action = useAdminAction((t, a: { decision: 'APPROVED' | 'REJECTED'; reason: string | null }) => adminData.verifyGround(t, groundId, a.decision, a.reason), () => setChoice(null));
  const toggle = useAdminAction((t, a: { active: boolean; reason: string | null }) => adminData.setGroundActive(t, groundId, a.active, a.reason), () => setActiveChoice(null));
  const [activeChoice, setActiveChoice] = useState<boolean | null>(null);
  return (
    <GroundFrame id={groundId} screen="ADM-032" title="Ground verification" current="verification">
      {(g) => (
        <Stack spacing={2}>
          <Section title="Verification" action={<VerificationChip v={g.verification} />}>
            {g.canVerify ? (
              <Stack direction="row" spacing={2}>
                <Button variant="contained" color="success" disabled={g.verification === 'APPROVED'} onClick={() => setChoice('APPROVED')}>
                  Approve ground
                </Button>
                <Button variant="outlined" color="error" disabled={g.verification === 'REJECTED'} onClick={() => setChoice('REJECTED')}>
                  Reject ground
                </Button>
              </Stack>
            ) : (
              <Alert severity="info">Verifying grounds needs the grounds:verify permission.</Alert>
            )}
          </Section>
          <Section title="Availability to customers" action={<StatusChip status={g.active ? 'ACTIVE' : 'INACTIVE'} />}>
            {g.canManage ? (
              <Button variant="outlined" color={g.active ? 'warning' : 'success'} onClick={() => setActiveChoice(!g.active)}>
                {g.active ? 'Deactivate ground' : 'Activate ground'}
              </Button>
            ) : (
              <Typography color="text.secondary">Activating or deactivating needs the grounds:manage permission.</Typography>
            )}
          </Section>
          <Section title="Verification history">
            {g.verifications.length ? (
              <Stack spacing={1}>
                {g.verifications.map((v, i) => (
                  <Stack key={i} direction="row" spacing={2} sx={{ alignItems: 'center' }}>
                    <VerificationChip v={v.status} />
                    <Typography variant="body2">{formatDateTime(v.at)}</Typography>
                    <Typography variant="body2" color="text.secondary">
                      {v.by} {v.reason ? `· ${v.reason}` : ''}
                    </Typography>
                  </Stack>
                ))}
              </Stack>
            ) : (
              <Typography color="text.secondary">Not reviewed yet.</Typography>
            )}
          </Section>
          <ConfirmDialog
            open={!!choice}
            title={choice === 'APPROVED' ? 'Approve ground' : 'Reject ground'}
            text={choice === 'REJECTED' ? 'The ground is deactivated and disappears from the app. The owner sees the reason.' : 'The ground is marked as verified.'}
            confirmLabel={choice === 'APPROVED' ? 'Approve' : 'Reject'}
            color={choice === 'APPROVED' ? 'success' : 'error'}
            reason={choice === 'REJECTED' ? 'required' : 'optional'}
            pending={action.isPending}
            error={action.error}
            onClose={() => {
              setChoice(null);
              action.reset();
            }}
            onConfirm={(reason) => choice && action.mutate({ decision: choice, reason })}
          />
          <ConfirmDialog
            open={activeChoice !== null}
            title={activeChoice ? 'Activate ground' : 'Deactivate ground'}
            text={activeChoice ? 'Customers can find and book this ground again.' : 'Customers can no longer find or book this ground. Existing bookings stay.'}
            confirmLabel={activeChoice ? 'Activate' : 'Deactivate'}
            color={activeChoice ? 'success' : 'warning'}
            reason={activeChoice ? 'optional' : 'required'}
            pending={toggle.isPending}
            error={toggle.error}
            onClose={() => {
              setActiveChoice(null);
              toggle.reset();
            }}
            onConfirm={(reason) => activeChoice !== null && toggle.mutate({ active: activeChoice, reason })}
          />
        </Stack>
      )}
    </GroundFrame>
  );
}

function AreaTable({ g, onRename }: { g: GroundDetail; onRename?: (area: { id: string; name: string }) => void }) {
  return (
    <Table size="small" aria-label="Playing areas">
      <TableHead>
        <TableRow>
          <TableCell>Name</TableCell>
          <TableCell>Formats</TableCell>
          <TableCell align="right">Price</TableCell>
          <TableCell align="right">Upcoming bookings</TableCell>
          <TableCell>Status</TableCell>
          {onRename && <TableCell />}
        </TableRow>
      </TableHead>
      <TableBody>
        {g.areaList.map((a) => (
          <TableRow key={a.id}>
            <TableCell>{a.name}</TableCell>
            <TableCell>{a.formats.join(', ') || '—'}</TableCell>
            <TableCell align="right">{formatMoney(a.priceMinor)}</TableCell>
            <TableCell align="right">{a.upcomingBookings}</TableCell>
            <TableCell>
              <StatusChip status={a.retired ? 'INACTIVE' : 'ACTIVE'} label={a.retired ? 'Retired' : 'In use'} />
            </TableCell>
            {onRename && (
              <TableCell align="right">
                <Button size="small" onClick={() => onRename(a)}>
                  Rename
                </Button>
              </TableCell>
            )}
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}

/** ADM-034. Rename playing areas (grounds:manage). Use closures to take an area out of service. */
export function AreasPage() {
  const { groundId } = useGround();
  const [editing, setEditing] = useState<{ id: string; name: string } | null>(null);
  const [name, setName] = useState('');
  const action = useAdminAction((t, a: { id: string; name: string }) => adminData.renameArea(t, groundId, a.id, a.name), () => setEditing(null));
  useEffect(() => setName(editing?.name ?? ''), [editing]);
  return (
    <GroundFrame id={groundId} screen="ADM-034" title="Playing area management" current="areas">
      {(g) => (
        <Stack spacing={2}>
          <Section title="Playing areas">
            <AreaTable g={g} onRename={g.canManage ? setEditing : undefined} />
            <Typography variant="body2" color="text.secondary" sx={{ mt: 2 }}>
              Owners add playing areas from the app. To take an area out of service, create a closure.
            </Typography>
          </Section>
          {editing && (
            <Section title={`Rename ${editing.name}`}>
              <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2} sx={{ alignItems: { sm: 'flex-start' } }}>
                <TextField label="Name" value={name} onChange={(e) => setName(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} />
                <Button variant="contained" disabled={!name.trim() || action.isPending} onClick={() => action.mutate({ id: editing.id, name: name.trim() })}>
                  Save
                </Button>
                <Button onClick={() => { setEditing(null); action.reset(); }}>Cancel</Button>
              </Stack>
              {action.isError && <Alert severity="error" sx={{ mt: 2 }}>{(action.error as Error).message}</Alert>}
            </Section>
          )}
        </Stack>
      )}
    </GroundFrame>
  );
}

/** ADM-035. Facility labels shown on the ground (grounds:manage). */
export function FacilitiesPage() {
  const { groundId } = useGround();
  // Held here: a successful save refetches the ground, which remounts the editor (its key changes).
  const [saved, setSaved] = useState(false);
  return (
    <GroundFrame id={groundId} screen="ADM-035" title="Facilities management" current="facilities">
      {(g) => <FacilitiesEditor key={g.facilities.join('|')} g={g} saved={saved} setSaved={setSaved} />}
    </GroundFrame>
  );
}

function FacilitiesEditor({ g, saved, setSaved }: { g: GroundDetail; saved: boolean; setSaved: (v: boolean) => void }) {
  const [labels, setLabels] = useState(g.facilities);
  const [input, setInput] = useState('');
  const action = useAdminAction((t, l: string[]) => adminData.setGroundFacilities(t, g.id, l), () => setSaved(true));
  const add = () => {
    const v = input.trim();
    if (v && !labels.includes(v)) setLabels([...labels, v]);
    setInput('');
  };
  const changed = labels.join('|') !== g.facilities.join('|');
  return (
    <Section title="Facilities">
      <Stack spacing={2}>
        <Stack direction="row" sx={{ flexWrap: 'wrap', gap: 1 }}>
          {labels.length === 0 && <Typography color="text.secondary">No facilities listed.</Typography>}
          {labels.map((l) => (
            <Chip key={l} label={l} onDelete={g.canManage ? () => setLabels(labels.filter((x) => x !== l)) : undefined} />
          ))}
        </Stack>
        {g.canManage ? (
          <>
            <Stack direction="row" spacing={2}>
              <TextField
                label="Add facility"
                size="small"
                value={input}
                onChange={(e) => setInput(e.target.value)}
                onKeyDown={(e) => e.key === 'Enter' && add()}
                slotProps={{ htmlInput: { maxLength: 40 } }}
                helperText="Up to 20 facilities, 40 characters each"
              />
              <Button onClick={add} disabled={!input.trim() || labels.length >= 20}>
                Add
              </Button>
            </Stack>
            <Box>
              <Button variant="contained" disabled={!changed || action.isPending} onClick={() => { setSaved(false); action.mutate(labels); }}>
                Save facilities
              </Button>
            </Box>
            {saved && !changed && <Alert severity="success">Facilities saved.</Alert>}
            {action.isError && <Alert severity="error">{(action.error as Error).message}</Alert>}
          </>
        ) : (
          <Typography variant="body2" color="text.secondary">Editing facilities needs the grounds:manage permission.</Typography>
        )}
      </Stack>
    </Section>
  );
}

/** ADM-037. Weekly hours for every playing area (grounds:manage). Existing bookings are not moved. */
export function HoursPage() {
  const { groundId } = useGround();
  const [saved, setSaved] = useState(false); // survives the remount after a save, as in FacilitiesPage
  return (
    <GroundFrame id={groundId} screen="ADM-037" title="Ground operating hours" current="hours">
      {(g) => <HoursEditor key={JSON.stringify(g.hours)} g={g} saved={saved} setSaved={setSaved} />}
    </GroundFrame>
  );
}

function HoursEditor({ g, saved, setSaved }: { g: GroundDetail; saved: boolean; setSaved: (v: boolean) => void }) {
  const [rows, setRows] = useState(g.hours.map((h) => ({ ...h, closed: h.opens === null })));
  const action = useAdminAction((t, h: HoursChange[]) => adminData.setGroundHours(t, g.id, h), () => setSaved(true));
  const invalid = rows.some((r) => !r.closed && (r.opens === null || r.closes === null || r.opens >= r.closes));
  const hourOptions = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, i) => from + i);
  const set = (wd: number, patch: Partial<(typeof rows)[number]>) => setRows(rows.map((r) => (r.weekday === wd ? { ...r, ...patch } : r)));
  const changes: HoursChange[] = rows.map((r) => (r.closed ? { weekday: r.weekday, closed: true } : { weekday: r.weekday, opens: r.opens!, closes: r.closes! }));
  return (
    <Section title="Weekly hours (India time)">
      <Table size="small" aria-label="Operating hours">
        <TableHead>
          <TableRow>
            <TableCell>Day</TableCell>
            <TableCell>Open</TableCell>
            <TableCell>Opens</TableCell>
            <TableCell>Closes</TableCell>
          </TableRow>
        </TableHead>
        <TableBody>
          {rows.map((r) => (
            <TableRow key={r.weekday}>
              <TableCell>{WEEKDAYS[r.weekday]}</TableCell>
              <TableCell>
                <TextField select size="small" value={r.closed ? 'closed' : 'open'} disabled={!g.canManage}
                  onChange={(e) => set(r.weekday, e.target.value === 'closed' ? { closed: true } : { closed: false, opens: r.opens ?? 6, closes: r.closes ?? 22 })}>
                  <MenuItem value="open">Open</MenuItem>
                  <MenuItem value="closed">Closed</MenuItem>
                </TextField>
              </TableCell>
              <TableCell>
                {!r.closed && (
                  <TextField select size="small" value={r.opens ?? ''} disabled={!g.canManage} onChange={(e) => set(r.weekday, { opens: Number(e.target.value) })}>
                    {hourOptions(0, 23).map((h) => <MenuItem key={h} value={h}>{`${h}:00`}</MenuItem>)}
                  </TextField>
                )}
              </TableCell>
              <TableCell>
                {!r.closed && (
                  <TextField select size="small" value={r.closes ?? ''} disabled={!g.canManage} onChange={(e) => set(r.weekday, { closes: Number(e.target.value) })}>
                    {hourOptions(1, 24).map((h) => <MenuItem key={h} value={h}>{h === 24 ? 'Midnight' : `${h}:00`}</MenuItem>)}
                  </TextField>
                )}
              </TableCell>
            </TableRow>
          ))}
        </TableBody>
      </Table>
      {g.canManage && (
        <Stack spacing={2} sx={{ mt: 2 }}>
          {invalid && <Alert severity="warning">Each open day needs an opening hour before its closing hour.</Alert>}
          <Typography variant="body2" color="text.secondary">
            Hours apply to every playing area of this ground. Bookings already made outside the new hours are not cancelled.
          </Typography>
          <Box>
            <Button variant="contained" disabled={invalid || action.isPending} onClick={() => { setSaved(false); action.mutate(changes); }}>
              Save hours
            </Button>
          </Box>
          {saved && <Alert severity="success">Hours saved.</Alert>}
          {action.isError && <Alert severity="error">{(action.error as Error).message}</Alert>}
        </Stack>
      )}
    </Section>
  );
}

/** ADM-036. Full-ground prices against the platform median (grounds:verify). */
export function PricingReviewPage() {
  const { params, limit, page, offset, update } = useListParams();
  const q = params.get('q') ?? '';
  const flag = params.get('flag') === 'OUTLIERS' ? 'OUTLIERS' : 'ALL';
  const list = useAdminQuery(['pricing', { q, flag, limit, page }], (t) => adminData.pricing(t, { q, flag, limit, offset }), { keepPrevious: true });
  return (
    <>
      <PageHeader
        title="Pricing and rate review"
        screenId="ADM-036"
        description="The full-ground price customers pay at each active ground, compared with the median across all active grounds. More than 50% above or below the median, or no price at all, is flagged."
      />
      <DataTable
        label="Ground prices"
        query={list}
        rowKey={(r) => r.id}
        empty="No grounds match these filters."
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Ground or owner" />
            <TextField select label="Show" value={flag} onChange={(e) => update({ flag: e.target.value === 'ALL' ? null : e.target.value, page: null })} sx={{ minWidth: 180 }}>
              <MenuItem value="ALL">All active grounds</MenuItem>
              <MenuItem value="OUTLIERS">Flagged only</MenuItem>
            </TextField>
            <Typography sx={{ ml: { sm: 'auto' } }} color="text.secondary">
              Median: <strong>{formatMoney(list.data?.medianMinor)}</strong>
            </Typography>
          </>
        }
        columns={[
          {
            label: 'Ground',
            render: (r) => (
              <Link component={RouterLink} to={`/grounds/${r.id}`} underline="hover">
                {r.name}
              </Link>
            ),
          },
          { label: 'Owner', render: (r) => r.owner },
          { label: 'Full ground', render: (r) => formatMoney(r.fullMinor), align: 'right', nowrap: true },
          { label: 'Against median', render: (r) => (r.deviationPercent === null ? '—' : `${r.deviationPercent > 0 ? '+' : ''}${r.deviationPercent}%`), align: 'right' },
          { label: 'Review', render: (r) => (r.outlier ? <StatusChip status="PENDING" label={r.fullMinor === null ? 'No price' : 'Check price'} /> : <StatusChip status="ACTIVE" label="In range" />) },
        ]}
      />
    </>
  );
}

function localInput(d: Date) {
  const ist = new Date(d.getTime() + 5.5 * 3_600_000);
  return ist.toISOString().slice(0, 16);
}

/** ADM-038. Closures across all grounds; create a whole-ground closure or release one (grounds:manage). */
export function ClosuresPage() {
  const { params, limit, page, offset, update, pick } = useListParams();
  const view: ClosureView = pick<ClosureView>('view', CLOSURE_VIEWS) ?? 'UPCOMING';
  const groundParam = params.get('ground');
  const [ground, setGround] = useState<{ id: string; name: string } | null>(null);
  const groundName = useAdminQuery(['ground', groundParam], (t) => adminData.ground(t, groundParam!), { enabled: !!groundParam && !ground });
  useEffect(() => {
    if (groundName.data && !ground) setGround({ id: groundName.data.id, name: groundName.data.name });
  }, [groundName.data, ground]);
  const list = useAdminQuery(['closures', { view, groundParam, limit, page }], (t) => adminData.closures(t, { view, ground: groundParam, limit, offset }), { keepPrevious: true });
  const [creating, setCreating] = useState(false);
  const [releasing, setReleasing] = useState<Closure | null>(null);
  const release = useAdminAction((t, id: string) => adminData.releaseClosure(t, id), () => setReleasing(null));
  return (
    <>
      <PageHeader
        title="Maintenance and closures"
        screenId="ADM-038"
        description="Times when a playing area cannot be booked: admin closures, owner maintenance and owner manual reservations. A closure cannot overlap an existing booking."
        actions={<Button variant="contained" onClick={() => setCreating(true)}>New closure</Button>}
      />
      {creating && <NewClosure initial={ground} onClose={() => setCreating(false)} />}
      <DataTable
        label="Closures"
        query={list}
        rowKey={(c) => c.id}
        empty="No closures here."
        pagination={{ page, limit, update }}
        filters={
          <>
            <GroundPicker value={ground} onChange={(g) => { setGround(g); update({ ground: g?.id ?? null, page: null }); }} />
            <TextField select label="Show" value={view} onChange={(e) => update({ view: e.target.value === 'UPCOMING' ? null : e.target.value, page: null })} sx={{ minWidth: 160 }}>
              {CLOSURE_VIEWS.map((v) => <MenuItem key={v} value={v}>{humanize(v)}</MenuItem>)}
            </TextField>
          </>
        }
        columns={[
          { label: 'When', render: (c) => formatMatchTime(c.startsAt, c.endsAt), nowrap: true },
          { label: 'Ground', render: (c) => <Link component={RouterLink} to={`/grounds/${c.ground.id}`} underline="hover">{c.ground.name}</Link> },
          { label: 'Area', render: (c) => c.area.name },
          { label: 'Type', render: (c) => humanize(c.kind) },
          { label: 'Reason', render: (c) => c.reason ?? '—' },
          { label: 'By', render: (c) => c.createdBy?.displayName ?? '—' },
          {
            label: 'Status',
            render: (c) => (c.releasedAt ? <StatusChip status="INACTIVE" label={`Released ${formatDateTime(c.releasedAt)}`} /> : <Button size="small" color="warning" onClick={() => setReleasing(c)}>Release</Button>),
          },
        ]}
      />
      <ConfirmDialog
        open={!!releasing}
        title="Release closure"
        text={releasing && <>Make {releasing.area.name} at {releasing.ground.name} bookable again for {formatMatchTime(releasing.startsAt, releasing.endsAt)}?</>}
        confirmLabel="Release"
        color="warning"
        pending={release.isPending}
        error={release.error}
        onClose={() => { setReleasing(null); release.reset(); }}
        onConfirm={() => releasing && release.mutate(releasing.id)}
      />
    </>
  );
}

function NewClosure({ initial, onClose }: { initial: { id: string; name: string } | null; onClose: () => void }) {
  const tomorrow = new Date(Date.now() + 24 * 3_600_000);
  tomorrow.setUTCMinutes(0, 0, 0);
  const [ground, setGround] = useState(initial);
  const [from, setFrom] = useState(localInput(tomorrow));
  const [to, setTo] = useState(localInput(new Date(tomorrow.getTime() + 4 * 3_600_000)));
  const [reason, setReason] = useState('');
  const create = useAdminAction(
    (t, a: { id: string; from: string; to: string; reason: string }) => adminData.createClosure(t, a.id, `${a.from}:00+05:30`, `${a.to}:00+05:30`, a.reason),
    onClose,
  );
  const valid = !!ground && from < to && reason.trim().length >= 3;
  return (
    <Card component="section" aria-label="New closure" sx={{ p: 2, mb: 2 }}>
      <Typography variant="h3" sx={{ mb: 2 }}>New closure</Typography>
      <Stack direction={{ xs: 'column', md: 'row' }} spacing={2} sx={{ alignItems: { md: 'flex-start' } }}>
        <GroundPicker value={ground} onChange={setGround} />
        <TextField type="datetime-local" label="From (India time)" value={from} onChange={(e) => setFrom(e.target.value)} slotProps={{ inputLabel: { shrink: true } }} />
        <TextField type="datetime-local" label="To (India time)" value={to} onChange={(e) => setTo(e.target.value)} slotProps={{ inputLabel: { shrink: true } }} />
        <TextField label="Reason" value={reason} onChange={(e) => setReason(e.target.value)} slotProps={{ htmlInput: { maxLength: 300 } }} sx={{ flex: 1 }} />
      </Stack>
      <Typography variant="body2" color="text.secondary" sx={{ mt: 1 }}>
        Closes every playing area of the ground. Up to 90 days, starting in the future.
      </Typography>
      {create.isError && <Alert severity="error" sx={{ mt: 2 }}>{(create.error as Error).message}</Alert>}
      <Stack direction="row" spacing={2} sx={{ mt: 2 }}>
        <Button variant="contained" disabled={!valid || create.isPending} onClick={() => ground && create.mutate({ id: ground.id, from, to, reason: reason.trim() })}>
          Close ground
        </Button>
        <Button onClick={onClose}>Cancel</Button>
      </Stack>
    </Card>
  );
}

const time = new Intl.DateTimeFormat('en-IN', { timeStyle: 'short', timeZone: 'Asia/Kolkata' });

function EntryChip({ e }: { e: CalendarEntry }) {
  const label = `${time.format(new Date(e.startsAt))}–${time.format(new Date(e.endsAt))} · ${humanize(e.status)}${e.label ? ` · ${e.label}` : ''}`;
  return e.kind === 'BOOKING' ? (
    <Chip size="small" color={e.status === 'CONFIRMED' ? 'success' : e.status === 'PENDING_PAYMENT' ? 'warning' : 'primary'} label={label}
      component={RouterLink} to={`/bookings/${e.id}`} clickable />
  ) : (
    <Chip size="small" variant="outlined" color="error" label={label} />
  );
}

/** ADM-039. One ground, one day: hours, bookings and closures per playing area. */
export function AvailabilityPage() {
  const { params, update } = useListParams();
  const groundId = params.get('ground');
  const todayIst = new Date(Date.now() + 5.5 * 3_600_000).toISOString().slice(0, 10);
  const day = /^\d{4}-\d{2}-\d{2}$/.test(params.get('day') ?? '') ? params.get('day')! : todayIst;
  const [ground, setGround] = useState<{ id: string; name: string } | null>(null);
  const cal = useAdminQuery(['calendar', groundId, day], (t) => adminData.groundCalendar(t, groundId!, day), { enabled: !!groundId });
  useEffect(() => {
    if (cal.data && !ground) setGround(cal.data.ground);
  }, [cal.data, ground]);
  const shift = (n: number) => {
    const d = new Date(`${day}T12:00:00Z`);
    d.setUTCDate(d.getUTCDate() + n);
    update({ day: d.toISOString().slice(0, 10) });
  };
  return (
    <>
      <PageHeader title="Ground availability calendar" screenId="ADM-039" description="Bookings and closures for one ground and day, per playing area (India time)." />
      <Card sx={{ p: 2, mb: 2 }}>
        <Stack direction={{ xs: 'column', md: 'row' }} spacing={2} sx={{ alignItems: { md: 'center' } }}>
          <GroundPicker value={ground} onChange={(g) => { setGround(g); update({ ground: g?.id ?? null }); }} />
          <TextField type="date" label="Day" value={day} onChange={(e) => update({ day: e.target.value || null })} slotProps={{ inputLabel: { shrink: true } }} />
          <Stack direction="row" spacing={1}>
            <Button onClick={() => shift(-1)}>Previous day</Button>
            <Button onClick={() => update({ day: null })}>Today</Button>
            <Button onClick={() => shift(1)}>Next day</Button>
          </Stack>
        </Stack>
      </Card>
      {!groundId ? (
        <Alert severity="info">Choose a ground to see its day.</Alert>
      ) : (
        <Loaded query={cal}>
          {(c) => (
            <Card>
              <Table aria-label="Availability">
                <TableHead>
                  <TableRow>
                    <TableCell>Playing area</TableCell>
                    <TableCell>Hours</TableCell>
                    <TableCell>Bookings and closures</TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {c.areas.map((a) => (
                    <TableRow key={a.id}>
                      <TableCell>{a.name}</TableCell>
                      <TableCell sx={{ whiteSpace: 'nowrap' }}>{a.opens === null ? 'Closed' : `${a.opens}:00 – ${a.closes === 24 ? 'midnight' : `${a.closes}:00`}`}</TableCell>
                      <TableCell>
                        {a.entries.length === 0 ? (
                          <Typography variant="body2" color="text.secondary">{a.opens === null ? '—' : 'Free all day'}</Typography>
                        ) : (
                          <Stack direction="row" sx={{ flexWrap: 'wrap', gap: 1 }}>
                            {a.entries.map((e) => <EntryChip key={`${e.kind}-${e.id}`} e={e} />)}
                          </Stack>
                        )}
                      </TableCell>
                    </TableRow>
                  ))}
                  {c.areas.length === 0 && (
                    <TableRow>
                      <TableCell colSpan={3}><Typography color="text.secondary">This ground has no playing areas.</Typography></TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </Card>
          )}
        </Loaded>
      )}
      {groundId && (
        <Typography variant="body2" sx={{ mt: 2 }}>
          <Link component={RouterLink} to={`/grounds/${groundId}`} underline="hover">Open ground details</Link>
          {' · '}
          <Link component={RouterLink} to={`/grounds/closures?ground=${groundId}`} underline="hover">Manage closures</Link>
        </Typography>
      )}
    </>
  );
}
