import { Chip, type ChipProps } from '@mui/material';
import { humanize } from '../utils/format';

const COLORS: Record<string, ChipProps['color']> = {
  ACTIVE: 'success',
  CONFIRMED: 'success',
  COMPLETED: 'primary',
  PENDING_PAYMENT: 'warning',
  INACTIVE: 'default',
  EXPIRED: 'default',
  SUSPENDED: 'error',
  CANCELLED: 'error',
  DELETED: 'default',
  LAPSED: 'warning',
  CONSUMED: 'default',
  CAPTURED: 'success',
  PROCESSED: 'success',
  FAILED: 'error',
  SKIPPED: 'default',
  PENDING: 'warning',
};

export function StatusChip({ status, label }: { status: string; label?: string }) {
  return <Chip size="small" label={label ?? humanize(status)} color={COLORS[status] ?? 'default'} variant={status === 'DELETED' ? 'outlined' : 'filled'} />;
}
