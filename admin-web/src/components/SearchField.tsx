import { useEffect, useState } from 'react';
import { InputAdornment, TextField } from '@mui/material';
import Search from '@mui/icons-material/Search';

/**
 * Search box that commits after typing stops (400 ms) or on Enter.
 * Non-empty searches are audited server-side, so it must not fire on every keystroke.
 */
export function SearchField({ value, onCommit, placeholder, label = 'Search' }: { value: string; onCommit: (q: string | null) => void; placeholder: string; label?: string }) {
  const [draft, setDraft] = useState(value);
  useEffect(() => setDraft(value), [value]);
  useEffect(() => {
    if (draft.trim() === value) return;
    const t = setTimeout(() => onCommit(draft.trim() || null), 400);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps -- only a change in the typed text restarts the timer
  }, [draft, value]);
  return (
    <TextField
      label={label}
      placeholder={placeholder}
      value={draft}
      onChange={(e) => setDraft(e.target.value)}
      onKeyDown={(e) => e.key === 'Enter' && onCommit(draft.trim() || null)}
      slotProps={{ htmlInput: { maxLength: 100 }, input: { startAdornment: <InputAdornment position="start"><Search /></InputAdornment> } }}
      sx={{ flex: 1, minWidth: 220 }}
    />
  );
}
