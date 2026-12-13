import type { Page } from '../types/admin';
import type {
  AdminFinanceApi,
  ApprovalQueue,
  CommissionEarnings,
  FinanceConfig,
  FinanceDocument,
  FinanceOverview,
  Ledger,
  PaymentDetail,
  PaymentOrder,
  ReconciliationItem,
  ReconciliationRun,
  RefundDetail,
  RefundRow,
  Settlement,
  SettlementDetail,
  TaxSummary,
} from '../types/finance';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

const id = encodeURIComponent;

/** HTTP adapter for finance (backend/app/admin_finance_api.py and app/finance_documents_api.py). */
export function createLiveFinance(call: Call): AdminFinanceApi {
  return {
    financeOverview: (token, r) => call<FinanceOverview>('GET', '/finance/overview', { token, query: { from: r.from, to: r.to } }),
    payments: (token, q) =>
      call<Page<PaymentOrder> & { sumMinor: number }>('GET', '/finance/payments', {
        token,
        query: { view: q.view, q: q.q?.trim(), from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
    payment: (token, pid) => call<PaymentDetail>('GET', `/finance/payments/${id(pid)}`, { token }),
    refunds: (token, q) =>
      call<Page<RefundRow> & { sumMinor: number; byStatus: Record<string, number> }>('GET', '/finance/refunds', {
        token,
        query: { status: q.status, from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
    refund: (token, rid) => call<RefundDetail>('GET', `/finance/refunds/${id(rid)}`, { token }),
    approvals: (token, kind) => call<ApprovalQueue>('GET', '/finance/approvals', { token, query: { kind } }),
    financeConfig: (token) => call<FinanceConfig>('GET', '/finance/config', { token }),
    settlements: (token, q) =>
      call<Page<Settlement> & { sumMinor: number }>('GET', '/finance/settlements', { token, query: { status: q.status, limit: q.limit, offset: q.offset } }),
    settlement: (token, sid) => call<SettlementDetail>('GET', `/finance/settlements/${id(sid)}`, { token }),
    reconciliationRuns: (token, q) => call<Page<ReconciliationRun>>('GET', '/finance/reconciliation', { token, query: { limit: q.limit, offset: q.offset } }),
    reconciliationItems: (token, run, q) =>
      call<Page<ReconciliationItem> & { runId: string }>('GET', `/finance/reconciliation/${id(run)}`, { token, query: { limit: q.limit, offset: q.offset } }),
    ledger: (token, q) => call<Ledger>('GET', '/finance/ledger', { token, query: { organizationId: q.organizationId, from: q.from, to: q.to } }),
    financeOwners: (token) => call<{ id: string; name: string }[]>('GET', '/finance/owners', { token }),
    financeDocuments: (token, q) =>
      call<Page<FinanceDocument> & { organizationId: string; from: string; to: string }>('GET', '/finance/documents', {
        token,
        query: { organizationId: q.organizationId, kind: q.kind, from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
    financeDocument: (token, org, did) => call<Record<string, unknown>>('GET', `/finance/documents/${id(did)}`, { token, query: { organizationId: org } }),
    taxSummary: (token, q) => call<TaxSummary>('GET', '/finance/tax-summary', { token, query: { organizationId: q.organizationId, from: q.from, to: q.to } }),
    commissionEarnings: (token, q) =>
      call<CommissionEarnings>('GET', '/finance/commissions', {
        token,
        query: { organizationId: q.organizationId, from: q.from, to: q.to, limit: q.limit, offset: q.offset },
      }),
  };
}
