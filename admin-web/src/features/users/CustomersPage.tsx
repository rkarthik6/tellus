import { useEffect } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Card, LinearProgress, MenuItem, Stack, TextField } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { useListParams } from '../../hooks/useListParams';
import { CUSTOMER_STATUSES, type CustomerStatus } from '../../types/admin';
import { humanize } from '../../utils/format';
import { CustomersTable } from './CustomersTable';

/** ADM-013. Customers, newest first. Contact details are masked here; the detail page shows them and is audited. */
export function CustomersPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const status = pick<CustomerStatus>('status', CUSTOMER_STATUSES);

  const list = useQuery({
    queryKey: ['admin', 'customers', { q, status, limit, page }],
    queryFn: () => adminData.customers(token, { q, status, limit, offset }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);

  const rows = list.data?.items ?? [];

  return (
    <>
      <PageHeader
        title="Customers"
        screenId="ADM-013"
        description="Everyone with a pitchGo customer account. Email and phone are partly hidden in this list. Opening a customer shows them in full and is recorded in the audit log."
      />
      <Card>
        <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2} sx={{ p: 2 }}>
          <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Name, email, phone or customer ID" />
          <TextField
            select
            label="Status"
            value={status ?? ''}
            onChange={(e) => update({ status: e.target.value || null, page: null })}
            sx={{ minWidth: 180 }}
          >
            <MenuItem value="">All statuses</MenuItem>
            {CUSTOMER_STATUSES.map((s) => (
              <MenuItem key={s} value={s}>
                {humanize(s)}
              </MenuItem>
            ))}
          </TextField>
        </Stack>
        {list.isFetching && <LinearProgress aria-label="Loading customers" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <CustomersTable rows={rows} empty={list.isSuccess ? (q || status ? 'No customers match these filters.' : 'No customers yet.') : null} />
        <ListPagination total={list.data?.total ?? 0} page={page} limit={limit} update={update} />
      </Card>
    </>
  );
}
