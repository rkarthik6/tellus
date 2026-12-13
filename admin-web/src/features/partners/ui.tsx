/** Shared building blocks for the owners, grounds, master data and settings screens. */
import { useEffect, useState, type ReactNode } from 'react';
import { Link as RouterLink } from 'react-router';
import { keepPreviousData, useMutation, useQuery, useQueryClient, type QueryKey } from '@tanstack/react-query';
import {
  Alert,
  Autocomplete,
  Box,
  Breadcrumbs,
  Button,
  Card,
  CardContent,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  LinearProgress,
  Link,
  Skeleton,
  Stack,
  Table,
  TableBody,
  TableCell,
  TableContainer,
  TableHead,
  TableRow,
  TextField,
  Typography,
} from '@mui/material';
import { adminData } from '../../api';
import { ApiError, errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ListPagination } from '../../components/ListPagination';
import type { Page } from '../../types/admin';

/** A query that hands auth errors (expired session) to the auth context and doesn't retry 4xx. */
export function useAdminQuery<T>(key: QueryKey, fn: (token: string) => Promise<T>, opts: { enabled?: boolean; keepPrevious?: boolean } = {}) {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const q = useQuery({
    queryKey: ['admin', ...key],
    queryFn: () => fn(token),
    enabled: opts.enabled ?? true,
    placeholderData: opts.keepPrevious ? keepPreviousData : undefined,
    retry: (n, e) => !(e instanceof ApiError && e.status >= 400 && e.status < 500) && n < 2,
  });
  useEffect(() => {
    if (q.error) handleApiError(q.error);
  }, [q.error, handleApiError]);
  return q;
}

/** A write. On success every admin query is refetched, so lists and details agree. */
export function useAdminAction<A, R>(fn: (token: string, args: A) => Promise<R>, onDone?: (r: R) => void) {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const client = useQueryClient();
  return useMutation({
    mutationFn: (args: A) => fn(token, args),
    onSuccess: async (r) => {
      await client.invalidateQueries({ queryKey: ['admin'] });
      onDone?.(r);
    },
    onError: (e) => handleApiError(e),
  });
}

export function Section({ title, children, action }: { title: string; children: ReactNode; action?: ReactNode }) {
  return (
    <Card>
      <CardContent>
        <Stack direction="row" sx={{ justifyContent: 'space-between', alignItems: 'center', mb: 2, gap: 2, flexWrap: 'wrap' }}>
          <Typography variant="h3">{title}</Typography>
          {action}
        </Stack>
        {children}
      </CardContent>
    </Card>
  );
}

export const grid = { display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', md: 'repeat(3, 1fr)' } } as const;

export function Crumbs({ items }: { items: [label: string, to?: string][] }) {
  return (
    <Breadcrumbs sx={{ mb: 1 }}>
      {items.map(([label, to]) =>
        to ? (
          <Link key={label} component={RouterLink} to={to} underline="hover" color="inherit">
            {label}
          </Link>
        ) : (
          <Typography key={label} color="text.primary">
            {label}
          </Typography>
        ),
      )}
    </Breadcrumbs>
  );
}

export interface Column<T> {
  label: string;
  render: (row: T) => ReactNode;
  align?: 'right';
  nowrap?: boolean;
}

/** A table card: optional filters, loading bar, error, empty text, pagination. */
export function DataTable<T>({
  label,
  filters,
  columns,
  query,
  rowKey,
  empty,
  pagination,
}: {
  label: string;
  filters?: ReactNode;
  columns: Column<T>[];
  query: { data?: Page<T> | T[]; isFetching: boolean; isError: boolean; isSuccess: boolean; error: unknown };
  rowKey: (row: T) => string;
  empty: string;
  pagination?: { page: number; limit: number; update: (c: Record<string, string | null>) => void };
}) {
  const rows = Array.isArray(query.data) ? query.data : (query.data?.items ?? []);
  const total = Array.isArray(query.data) ? query.data.length : (query.data?.total ?? 0);
  return (
    <Card>
      {filters && (
        <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2} sx={{ p: 2, flexWrap: 'wrap', alignItems: { sm: 'center' } }}>
          {filters}
        </Stack>
      )}
      {query.isFetching && <LinearProgress aria-label={`Loading ${label.toLowerCase()}`} />}
      {query.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(query.error)}</Alert>}
      <TableContainer>
        <Table size="small" aria-label={label}>
          <TableHead>
            <TableRow>
              {columns.map((c) => (
                <TableCell key={c.label} align={c.align}>
                  {c.label}
                </TableCell>
              ))}
            </TableRow>
          </TableHead>
          <TableBody>
            {rows.map((row) => (
              <TableRow key={rowKey(row)} hover>
                {columns.map((c) => (
                  <TableCell
                    key={c.label}
                    align={c.align}
                    sx={{ whiteSpace: c.nowrap ? 'nowrap' : undefined, fontVariantNumeric: c.align === 'right' ? 'tabular-nums' : undefined }}
                  >
                    {c.render(row)}
                  </TableCell>
                ))}
              </TableRow>
            ))}
            {query.isSuccess && rows.length === 0 && (
              <TableRow>
                <TableCell colSpan={columns.length}>
                  <Typography color="text.secondary" sx={{ py: 3, textAlign: 'center' }}>
                    {empty}
                  </Typography>
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </TableContainer>
      {pagination && <ListPagination total={total} {...pagination} />}
    </Card>
  );
}

/** Detail page states: loading skeleton, error (incl. 404), or the content. */
export function Loaded<T>({ query, children }: { query: { data?: T; isLoading: boolean; error: unknown }; children: (data: T) => ReactNode }) {
  if (query.isLoading) return <Skeleton variant="rounded" height={240} />;
  if (query.error || !query.data) return <Alert severity="error">{errorMessage(query.error ?? new Error('Not found'))}</Alert>;
  return <>{children(query.data)}</>;
}

/**
 * A confirmation with an optional reason. Shows the server's refusal (409/422) in the dialog
 * instead of closing it, so the admin can correct the reason or cancel.
 */
export function ConfirmDialog({
  open,
  title,
  text,
  confirmLabel,
  reason,
  color = 'primary',
  pending,
  error,
  onConfirm,
  onClose,
}: {
  open: boolean;
  title: string;
  text: ReactNode;
  confirmLabel: string;
  reason?: 'required' | 'optional';
  color?: 'primary' | 'error' | 'warning' | 'success';
  pending: boolean;
  error: unknown;
  onConfirm: (reason: string | null) => void;
  onClose: () => void;
}) {
  const [value, setValue] = useState('');
  useEffect(() => {
    if (open) setValue('');
  }, [open]);
  const trimmed = value.trim();
  const invalid = reason === 'required' ? trimmed.length < 3 : trimmed.length > 0 && trimmed.length < 3;
  return (
    <Dialog open={open} onClose={pending ? undefined : onClose} fullWidth maxWidth="sm">
      <DialogTitle>{title}</DialogTitle>
      <DialogContent>
        <DialogContentText component="div" sx={{ mb: reason ? 2 : 0 }}>
          {text}
        </DialogContentText>
        {reason && (
          <TextField
            autoFocus
            fullWidth
            multiline
            minRows={2}
            label={reason === 'required' ? 'Reason (required)' : 'Reason (optional)'}
            value={value}
            onChange={(e) => setValue(e.target.value)}
            slotProps={{ htmlInput: { maxLength: 300 } }}
            helperText={`${trimmed.length}/300. Recorded in the audit log${reason === 'required' ? '; at least 3 characters' : ''}.`}
          />
        )}
        {!!error && (
          <Alert severity="error" sx={{ mt: 2 }}>
            {errorMessage(error)}
          </Alert>
        )}
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose} disabled={pending}>
          Cancel
        </Button>
        <Button variant="contained" color={color} disabled={pending || invalid} onClick={() => onConfirm(trimmed || null)}>
          {confirmLabel}
        </Button>
      </DialogActions>
    </Dialog>
  );
}

export function KeyValue({ label, children }: { label: string; children: ReactNode }) {
  return (
    <Box>
      <Typography variant="caption" color="text.secondary" component="div">
        {label}
      </Typography>
      <Typography component="div">{children ?? '—'}</Typography>
    </Box>
  );
}

/** Search-as-you-type ground picker (grounds:view). */
export function GroundPicker({ value, onChange }: { value: { id: string; name: string } | null; onChange: (g: { id: string; name: string } | null) => void }) {
  const [input, setInput] = useState('');
  const [q, setQ] = useState('');
  useEffect(() => {
    const t = setTimeout(() => setQ(input), 300);
    return () => clearTimeout(t);
  }, [input]);
  const list = useAdminQuery(['ground-picker', q], (token) => adminData.grounds(token, { view: 'ALL', q, limit: 20, offset: 0 }), { keepPrevious: true });
  const options = (list.data?.items ?? []).map((g) => ({ id: g.id, name: g.name, owner: g.owner.name }));
  return (
    <Autocomplete
      sx={{ minWidth: 320 }}
      options={options}
      value={value ? { ...value, owner: '' } : null}
      onChange={(_, v) => onChange(v ? { id: v.id, name: v.name } : null)}
      inputValue={input}
      onInputChange={(_, v) => setInput(v)}
      filterOptions={(x) => x}
      isOptionEqualToValue={(a, b) => a.id === b.id}
      getOptionLabel={(o) => o.name}
      getOptionKey={(o) => o.id}
      renderOption={(props, o) => (
        <li {...props} key={o.id}>
          <Box>
            <Typography>{o.name}</Typography>
            <Typography variant="caption" color="text.secondary">
              {o.owner}
            </Typography>
          </Box>
        </li>
      )}
      loading={list.isFetching}
      renderInput={(params) => <TextField {...params} label="Ground" placeholder="Search grounds" />}
    />
  );
}
