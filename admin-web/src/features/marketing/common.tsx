/** Small helpers shared by the marketing (phase 9) and support (phase 10) screens. */
import { useEffect, useState, type ReactNode } from 'react';
import { Autocomplete, Chip, MenuItem, TextField, type ChipProps } from '@mui/material';
import { adminData } from '../../api';
import { humanize } from '../../utils/format';
import { useAdminQuery } from '../partners/ui';

const pad = (n: number) => String(n).padStart(2, '0');

/** ISO instant -> value for <input type="datetime-local"> in the browser's time zone. */
export function toLocalInput(iso: string | null | undefined): string {
  if (!iso) return '';
  const d = new Date(iso);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** <input type="datetime-local"> value -> ISO instant, or null when empty or invalid. */
export function fromLocalInput(v: string): string | null {
  if (!v) return null;
  const ms = new Date(v).getTime();
  return Number.isFinite(ms) ? new Date(ms).toISOString() : null;
}

export function DateTimeField({ label, value, onChange, helperText }: { label: string; value: string; onChange: (v: string) => void; helperText?: ReactNode }) {
  return (
    <TextField
      label={label}
      type="datetime-local"
      value={value}
      onChange={(e) => onChange(e.target.value)}
      helperText={helperText}
      slotProps={{ inputLabel: { shrink: true } }}
      sx={{ minWidth: 220 }}
    />
  );
}

const STATE_COLORS: Record<string, ChipProps['color']> = {
  LIVE: 'success',
  SCHEDULED: 'info',
  ENDED: 'default',
  CANCELLED: 'default',
  WITHDRAWN: 'default',
  DRAFT: 'warning',
  PUBLISHED: 'success',
  ARCHIVED: 'default',
  CURRENT: 'success',
  UPCOMING: 'info',
  SUPERSEDED: 'default',
  OPEN: 'warning',
  IN_PROGRESS: 'info',
  WAITING_ON_CUSTOMER: 'default',
  RESOLVED: 'success',
  CLOSED: 'default',
  URGENT: 'error',
  HIGH: 'warning',
  NORMAL: 'default',
  LOW: 'default',
  HIDDEN: 'error',
};

export function StateChip({ state, label }: { state: string; label?: string }) {
  return <Chip size="small" label={label ?? humanize(state)} color={STATE_COLORS[state] ?? 'default'} variant={state === 'CANCELLED' || state === 'WITHDRAWN' ? 'outlined' : 'filled'} />;
}

/** A select over fixed codes, with an "All" entry when `allLabel` is given. */
export function CodeSelect<T extends string>({
  label,
  value,
  options,
  onChange,
  allLabel,
  labels,
  minWidth = 180,
}: {
  label: string;
  value: T | null;
  options: readonly T[];
  onChange: (v: T | null) => void;
  allLabel?: string;
  labels?: Partial<Record<T, string>>;
  minWidth?: number;
}) {
  return (
    <TextField select label={label} value={value ?? ''} onChange={(e) => onChange((e.target.value || null) as T | null)} sx={{ minWidth }}>
      {allLabel && <MenuItem value="">{allLabel}</MenuItem>}
      {options.map((o) => (
        <MenuItem key={o} value={o}>
          {labels?.[o] ?? humanize(o)}
        </MenuItem>
      ))}
    </TextField>
  );
}

/** Search-as-you-type ground-owner picker for new promotions (marketing:manage). */
export function OwnerPicker({ value, onChange }: { value: { id: string; name: string } | null; onChange: (o: { id: string; name: string } | null) => void }) {
  const [input, setInput] = useState('');
  const [q, setQ] = useState('');
  useEffect(() => {
    const t = setTimeout(() => setQ(input), 300);
    return () => clearTimeout(t);
  }, [input]);
  const list = useAdminQuery(['marketing-owners', q], (token) => adminData.marketingOwners(token, q), { keepPrevious: true });
  return (
    <Autocomplete
      sx={{ minWidth: 300 }}
      options={list.data ?? []}
      value={value ? { ...value, grounds: 0 } : null}
      onChange={(_, v) => onChange(v ? { id: v.id, name: v.name } : null)}
      inputValue={input}
      onInputChange={(_, v) => setInput(v)}
      filterOptions={(x) => x}
      isOptionEqualToValue={(a, b) => a.id === b.id}
      getOptionLabel={(o) => o.name}
      getOptionKey={(o) => o.id}
      loading={list.isFetching}
      renderInput={(params) => <TextField {...params} label="Ground owner" placeholder="Search owners or grounds" />}
    />
  );
}

/** "₹0.115 (estimated)" from micros. */
export function formatMicros(micros: number | null | undefined): string {
  if (micros === null || micros === undefined) return '—';
  return `₹${(micros / 1_000_000).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 3 })}`;
}
