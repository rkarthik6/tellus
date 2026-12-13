import { TextField } from '@mui/material';

/** Two native date inputs. `to` can't be before `from`; the server rejects that too. */
export function DateRangeFields({ from, to, onChange, fromLabel = 'From', toLabel = 'To' }: {
  from: string | null;
  to: string | null;
  onChange: (changes: { from?: string | null; to?: string | null }) => void;
  fromLabel?: string;
  toLabel?: string;
}) {
  return (
    <>
      <TextField
        type="date"
        label={fromLabel}
        value={from ?? ''}
        onChange={(e) => onChange({ from: e.target.value || null })}
        slotProps={{ inputLabel: { shrink: true }, htmlInput: { max: to ?? undefined } }}
        sx={{ minWidth: 160 }}
      />
      <TextField
        type="date"
        label={toLabel}
        value={to ?? ''}
        onChange={(e) => onChange({ to: e.target.value || null })}
        slotProps={{ inputLabel: { shrink: true }, htmlInput: { min: from ?? undefined } }}
        sx={{ minWidth: 160 }}
      />
    </>
  );
}
