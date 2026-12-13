/** Master data, ADM-066–074. Data: backend/database/admin_platform.sql (operations.platform_*). */
import { useState } from 'react';
import { Alert, Box, Button, Card, MenuItem, Stack, Table, TableBody, TableCell, TableHead, TableRow, TextField, Typography } from '@mui/material';
import { adminData } from '../../api';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { useListParams } from '../../hooks/useListParams';
import type { MasterEntry, MasterInput, MasterKind } from '../../types/platform';
import { formatCount } from '../../utils/format';
import { DataTable, Loaded, useAdminAction, useAdminQuery, type Column } from '../partners/ui';

interface KindConfig {
  id: string;
  title: string;
  singular: string;
  description: string;
  coded?: boolean;
  parent?: { kind: MasterKind; label: string };
  childLabel?: string;
  overs?: boolean;
  rate?: boolean;
}

const KINDS: Record<MasterKind, KindConfig> = {
  countries: { id: 'ADM-066', title: 'Countries', singular: 'country', coded: true, childLabel: 'States', description: 'Countries pitchGo operates in. Codes follow ISO 3166 (IN for India).' },
  states: { id: 'ADM-067', title: 'States', singular: 'state', coded: true, parent: { kind: 'countries', label: 'Country' }, childLabel: 'Cities', description: 'States and union territories, under their country.' },
  cities: { id: 'ADM-068', title: 'Cities', singular: 'city', parent: { kind: 'states', label: 'State' }, childLabel: 'Localities', description: 'Cities customers can search in. A ground address points at one of these.' },
  localities: { id: 'ADM-069', title: 'Areas and localities', singular: 'locality', parent: { kind: 'cities', label: 'City' }, description: 'Neighbourhoods within a city, used to group grounds.' },
  ball_types: { id: 'ADM-070', title: 'Cricket ball types', singular: 'ball type', coded: true, description: 'Ball types a playing area can host. The app and booking engine match on the code, so codes never change.' },
  match_formats: { id: 'ADM-071', title: 'Match formats', singular: 'format', coded: true, overs: true, description: 'Formats customers pick when booking. Leave overs empty for unlimited overs.' },
  facility_types: { id: 'ADM-072', title: 'Facility types', singular: 'facility type', coded: true, description: 'Standard facilities a ground can list.' },
  tax_categories: { id: 'ADM-074', title: 'Tax configuration', singular: 'tax category', coded: true, rate: true, description: 'Tax categories and rates. Needs finance:configure.' },
};

function MasterPage({ kind }: { kind: MasterKind }) {
  const cfg = KINDS[kind];
  const { params, update } = useListParams();
  const q = params.get('q') ?? '';
  const list = useAdminQuery(['masters', kind, q], (t) => adminData.masters(t, kind, q));
  const [editing, setEditing] = useState<MasterEntry | 'new' | null>(null);

  const columns: Column<MasterEntry>[] = [
    ...(cfg.coded ? [{ label: 'Code', render: (e: MasterEntry) => <Box sx={{ fontFamily: 'monospace' }}>{e.code}</Box> }] : []),
    { label: 'Name', render: (e) => e.name },
    ...(cfg.parent ? [{ label: cfg.parent.label, render: (e: MasterEntry) => e.parent?.name ?? '—' }] : []),
    ...(cfg.childLabel ? [{ label: cfg.childLabel, render: (e: MasterEntry) => formatCount(e.children ?? 0), align: 'right' as const }] : []),
    ...(cfg.overs ? [{ label: 'Overs', render: (e: MasterEntry) => e.overs ?? 'Unlimited', align: 'right' as const }] : []),
    ...(cfg.rate ? [{ label: 'Rate', render: (e: MasterEntry) => `${((e.rateBps ?? 0) / 100).toFixed(2)}%`, align: 'right' as const }] : []),
    ...(list.data?.canManage ? [{ label: '', render: (e: MasterEntry) => <Button size="small" onClick={() => setEditing(e)}>Edit</Button>, align: 'right' as const }] : []),
  ];

  return (
    <>
      <PageHeader
        title={cfg.title}
        screenId={cfg.id}
        description={cfg.description}
        actions={list.data?.canManage ? <Button variant="contained" onClick={() => setEditing('new')}>Add {cfg.singular}</Button> : undefined}
      />
      {editing && <MasterForm kind={kind} entry={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      <DataTable
        label={cfg.title}
        query={{ ...list, data: list.data?.items }}
        columns={columns}
        rowKey={(e) => e.id}
        empty={q ? 'Nothing matches this search.' : `No ${cfg.title.toLowerCase()} yet.`}
        filters={<SearchField value={q} onCommit={(v) => update({ q: v })} placeholder={`Search ${cfg.title.toLowerCase()}`} />}
      />
      {list.data && !list.data.canManage && (
        <Typography variant="body2" color="text.secondary" sx={{ mt: 2 }}>
          You can view this list. Changing it needs {kind === 'tax_categories' ? 'finance:configure' : 'masters:manage'}.
        </Typography>
      )}
    </>
  );
}

function MasterForm({ kind, entry, onClose }: { kind: MasterKind; entry: MasterEntry | null; onClose: () => void }) {
  const cfg = KINDS[kind];
  const [name, setName] = useState(entry?.name ?? '');
  const [code, setCode] = useState(entry?.code ?? '');
  const [parentId, setParentId] = useState(entry?.parent?.id ?? '');
  const [overs, setOvers] = useState(entry?.overs?.toString() ?? '');
  const [rate, setRate] = useState(entry?.rateBps !== undefined ? (entry.rateBps / 100).toString() : '');
  const parents = useAdminQuery(['masters', cfg.parent?.kind ?? kind, ''], (t) => adminData.masters(t, cfg.parent!.kind, null), { enabled: !!cfg.parent && !entry });
  const save = useAdminAction((t, input: MasterInput) => adminData.saveMaster(t, kind, entry?.id ?? null, input), onClose);
  const input: MasterInput = {
    name: name.trim(),
    ...(!entry && cfg.coded ? { code: code.trim().toUpperCase() } : {}),
    ...(!entry && cfg.parent ? { parentId } : {}),
    ...(cfg.overs ? { overs: overs.trim() ? Number(overs) : null } : {}),
    ...(cfg.rate ? { rateBps: Math.round(Number(rate) * 100) } : {}),
  };
  const valid = input.name.length >= 2 && (!cfg.parent || entry || parentId) && (!cfg.coded || entry || code.trim().length >= 2) && (!cfg.rate || (rate.trim() !== '' && Number(rate) >= 0 && Number(rate) <= 100));
  return (
    <Card sx={{ p: 2, mb: 2 }}>
      <Typography variant="h3" sx={{ mb: 2 }}>
        {entry ? `Edit ${entry.name}` : `Add ${cfg.singular}`}
      </Typography>
      <Stack direction={{ xs: 'column', md: 'row' }} spacing={2} sx={{ alignItems: { md: 'flex-start' } }}>
        {cfg.parent && !entry && (
          <TextField select label={cfg.parent.label} value={parentId} onChange={(e) => setParentId(e.target.value)} sx={{ minWidth: 200 }}>
            {(parents.data?.items ?? []).map((p) => (
              <MenuItem key={p.id} value={p.id}>
                {p.name}
              </MenuItem>
            ))}
          </TextField>
        )}
        {cfg.coded && (
          <TextField
            label="Code"
            value={code}
            disabled={!!entry}
            onChange={(e) => setCode(e.target.value.toUpperCase())}
            helperText={entry ? 'Codes cannot be changed' : 'Capital letters, digits, underscores'}
            slotProps={{ htmlInput: { maxLength: 30 } }}
          />
        )}
        <TextField label="Name" value={name} onChange={(e) => setName(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} sx={{ flex: 1 }} />
        {cfg.overs && <TextField label="Overs" type="number" value={overs} onChange={(e) => setOvers(e.target.value)} helperText="Empty for unlimited" slotProps={{ htmlInput: { min: 1, max: 100 } }} />}
        {cfg.rate && <TextField label="Rate (%)" type="number" value={rate} onChange={(e) => setRate(e.target.value)} slotProps={{ htmlInput: { min: 0, max: 100, step: 0.01 } }} />}
      </Stack>
      {save.isError && <Alert severity="error" sx={{ mt: 2 }}>{(save.error as Error).message}</Alert>}
      <Stack direction="row" spacing={2} sx={{ mt: 2 }}>
        <Button variant="contained" disabled={!valid || save.isPending} onClick={() => save.mutate(input)}>
          Save
        </Button>
        <Button onClick={onClose}>Cancel</Button>
      </Stack>
    </Card>
  );
}

export const CountriesPage = () => <MasterPage kind="countries" />;
export const StatesPage = () => <MasterPage kind="states" />;
export const CitiesPage = () => <MasterPage kind="cities" />;
export const LocalitiesPage = () => <MasterPage kind="localities" />;
export const BallTypesPage = () => <MasterPage kind="ball_types" />;
export const MatchFormatsPage = () => <MasterPage kind="match_formats" />;
export const FacilityTypesPage = () => <MasterPage kind="facility_types" />;
export const TaxPage = () => <MasterPage kind="tax_categories" />;

function notice(minutes: number) {
  if (minutes === 0) return 'Any time before the start';
  if (minutes % 1440 === 0) return `${minutes / 1440} day${minutes === 1440 ? '' : 's'} or more before`;
  if (minutes % 60 === 0) return `${minutes / 60} hour${minutes === 60 ? '' : 's'} or more before`;
  return `${minutes} minutes or more before`;
}

/** ADM-073. Read-only: refund tiers move money and change through each ground's policy version. */
export function CancellationPoliciesPage() {
  const list = useAdminQuery(['cancellation-policies'], (t) => adminData.cancellationPolicies(t));
  return (
    <>
      <PageHeader
        title="Cancellation policies"
        screenId="ADM-073"
        description="The refund tiers grounds currently use, grouped by identical rules. Each ground has its own versioned policy; changing refund rules affects what customers get back, so they aren't edited here."
      />
      <Loaded query={list}>
        {(policies) =>
          policies.length === 0 ? (
            <Alert severity="info">No ground has a cancellation policy yet.</Alert>
          ) : (
            <Stack spacing={2}>
              {policies.map((p, i) => (
                <Card key={i} sx={{ p: 2 }}>
                  <Stack direction="row" sx={{ justifyContent: 'space-between', mb: 1 }}>
                    <Typography variant="h3">Policy {String.fromCharCode(65 + i)}</Typography>
                    <Typography color="text.secondary">
                      Used by {formatCount(p.grounds)} ground{p.grounds === 1 ? '' : 's'} · hold {Math.round(p.holdSeconds / 60)} min
                    </Typography>
                  </Stack>
                  <Table size="small" aria-label={`Policy ${String.fromCharCode(65 + i)}`}>
                    <TableHead>
                      <TableRow>
                        <TableCell>Cancelled</TableCell>
                        <TableCell align="right">Refund</TableCell>
                      </TableRow>
                    </TableHead>
                    <TableBody>
                      {p.rules.map((r) => (
                        <TableRow key={r.noticeMinutes}>
                          <TableCell>{notice(r.noticeMinutes)}</TableCell>
                          <TableCell align="right">{r.refundBps / 100}%</TableCell>
                        </TableRow>
                      ))}
                    </TableBody>
                  </Table>
                </Card>
              ))}
            </Stack>
          )
        }
      </Loaded>
    </>
  );
}
