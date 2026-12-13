import { TablePagination } from '@mui/material';
import { PAGE_SIZES } from '../hooks/useListParams';

export function ListPagination({ total, page, limit, update }: { total: number; page: number; limit: number; update: (c: Record<string, string | null>) => void }) {
  return (
    <TablePagination
      component="div"
      count={total}
      page={page * limit >= total && page > 0 ? 0 : page}
      rowsPerPage={limit}
      rowsPerPageOptions={PAGE_SIZES}
      onPageChange={(_, p) => update({ page: p ? String(p) : null })}
      onRowsPerPageChange={(e) => update({ limit: e.target.value === '25' ? null : e.target.value, page: null })}
    />
  );
}
