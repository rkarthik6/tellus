import { useEffect } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { Alert, Card, LinearProgress, Stack, Tab, Tabs } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { ListPagination } from '../../components/ListPagination';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { useListParams } from '../../hooks/useListParams';
import type { CustomerStatus } from '../../types/admin';
import { CustomersTable } from './CustomersTable';

const TABS: { status: CustomerStatus; label: string; empty: string }[] = [
  { status: 'SUSPENDED', label: 'Suspended', empty: 'No suspended customers.' },
  { status: 'INACTIVE', label: 'Inactive', empty: 'No inactive customers.' },
  { status: 'DELETED', label: 'Deleted', empty: 'No deleted accounts.' },
];

/** ADM-017. Customers who can't use the app. Read-only: suspending and reinstating come with the user management actions. */
export function SuspendedUsersPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const { params, limit, page, offset, update, pick } = useListParams();
  const status = pick<CustomerStatus>('status', TABS.map((t) => t.status)) ?? 'SUSPENDED';
  const tab = TABS.find((t) => t.status === status)!;
  const q = params.get('q') ?? '';

  const list = useQuery({
    queryKey: ['admin', 'customers', { q, status, limit, page }],
    queryFn: () => adminData.customers(token, { q, status, limit, offset }),
    placeholderData: keepPreviousData,
  });
  useEffect(() => {
    if (list.error) handleApiError(list.error);
  }, [list.error, handleApiError]);

  return (
    <>
      <PageHeader
        title="Blocked and suspended users"
        screenId="ADM-017"
        description="Customer accounts that are suspended, inactive or deleted. Contact details are partly hidden; open a customer to see them in full (audited)."
      />
      <Card>
        <Tabs value={status} onChange={(_, v: CustomerStatus) => update({ status: v === 'SUSPENDED' ? null : v, page: null })} sx={{ px: 2, borderBottom: 1, borderColor: 'divider' }}>
          {TABS.map((t) => (
            <Tab key={t.status} value={t.status} label={t.label} />
          ))}
        </Tabs>
        <Stack direction="row" sx={{ p: 2 }}>
          <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Name, email, phone or customer ID" />
        </Stack>
        {list.isFetching && <LinearProgress aria-label="Loading customers" />}
        {list.isError && <Alert severity="error" sx={{ m: 2 }}>{errorMessage(list.error)}</Alert>}
        <CustomersTable rows={list.data?.items ?? []} label={`${tab.label} customers`} empty={list.isSuccess ? (q ? 'No customers match this search.' : tab.empty) : null} />
        <ListPagination total={list.data?.total ?? 0} page={page} limit={limit} update={update} />
      </Card>
    </>
  );
}
