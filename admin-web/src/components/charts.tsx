import { Box, Stack, Tooltip, Typography } from '@mui/material';
import { formatCount } from '../utils/format';

export interface Column {
  key: string;
  /** Short label for the axis ends, the tooltip and the table. */
  label: string;
  value: number;
}

const visuallyHidden = { position: 'absolute', width: '1px', height: '1px', overflow: 'hidden', clipPath: 'inset(50%)', left: 0, top: 0, whiteSpace: 'nowrap' } as const;

/**
 * Single-series column chart: one hue, no legend (the card title names the series), a hover
 * tooltip per column, the first and last labels under the axis, and a visually hidden table
 * for screen readers.
 */
export function ColumnChart({
  columns,
  caption,
  labelHeader,
  valueHeader,
  format = formatCount,
  height = 180,
}: {
  columns: Column[];
  caption: string;
  labelHeader: string;
  valueHeader: string;
  format?: (n: number) => string;
  height?: number;
}) {
  if (columns.length === 0) return null;
  const max = Math.max(0, ...columns.map((c) => c.value));
  const total = columns.reduce((s, c) => s + c.value, 0);
  return (
    <>
      <Box aria-hidden sx={{ display: 'flex', alignItems: 'stretch', gap: '2px', height, borderBottom: 1, borderColor: 'divider' }}>
        {columns.map((c) => (
          <Tooltip key={c.key} title={`${c.label}: ${format(c.value)}`} placement="top" arrow>
            <Box sx={{ flex: 1, minWidth: 0, display: 'flex', alignItems: 'flex-end', cursor: 'default', '&:hover > div': { opacity: 0.8 } }}>
              <Box
                className="admin-chart-bar"
                sx={{
                  width: '100%',
                  height: max ? `${(c.value / max) * 100}%` : 0,
                  minHeight: c.value ? 2 : 0,
                  bgcolor: 'primary.main',
                  borderRadius: '4px 4px 0 0',
                }}
              />
            </Box>
          </Tooltip>
        ))}
      </Box>
      <Stack aria-hidden direction="row" sx={{ justifyContent: 'space-between', mt: 0.5, gap: 1 }}>
        <Typography variant="caption" color="text.secondary">{columns[0]!.label}</Typography>
        <Typography variant="caption" color="text.secondary">
          Peak {format(max)} · total {format(total)}
        </Typography>
        <Typography variant="caption" color="text.secondary">{columns[columns.length - 1]!.label}</Typography>
      </Stack>
      <Box sx={visuallyHidden}>
        <table>
          <caption>{caption}</caption>
          <thead>
            <tr>
              <th scope="col">{labelHeader}</th>
              <th scope="col">{valueHeader}</th>
            </tr>
          </thead>
          <tbody>
            {columns.map((c) => (
              <tr key={c.key}>
                <td>{c.label}</td>
                <td>{format(c.value)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Box>
    </>
  );
}

/**
 * Horizontal bars for a small categorical breakdown. Every bar carries its label and value as
 * text, so the bars are decoration and the list reads correctly without them.
 */
export function BarList({ rows, label, format = formatCount, empty = 'No data in this period.' }: {
  rows: { key: string; label: string; value: number }[];
  label: string;
  format?: (n: number) => string;
  empty?: string;
}) {
  const max = Math.max(0, ...rows.map((r) => r.value));
  if (rows.length === 0) return <Typography color="text.secondary">{empty}</Typography>;
  return (
    <Stack component="ul" aria-label={label} spacing={1.25} sx={{ listStyle: 'none', p: 0, m: 0 }}>
      {rows.map((r) => (
        <Box component="li" key={r.key}>
          <Stack direction="row" sx={{ justifyContent: 'space-between', gap: 2 }}>
            <Typography variant="body2">{r.label}</Typography>
            <Typography variant="body2" sx={{ fontVariantNumeric: 'tabular-nums' }}>{format(r.value)}</Typography>
          </Stack>
          <Box aria-hidden sx={{ mt: 0.5, height: 8, borderRadius: 4, bgcolor: 'action.hover' }}>
            <Box sx={{ height: '100%', width: max ? `${(r.value / max) * 100}%` : 0, bgcolor: 'primary.main', borderRadius: 4 }} />
          </Box>
        </Box>
      ))}
    </Stack>
  );
}

/** "2026-12-03" -> "3 Dec". Dates are India calendar dates, so format them as UTC. */
export const dayLabel = (date: string) => new Intl.DateTimeFormat('en-IN', { day: 'numeric', month: 'short', timeZone: 'UTC' }).format(new Date(date));
