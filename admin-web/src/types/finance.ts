/** Phase 7 finance, ADM-051–065 (backend/database/admin_finance.sql and the 0032 document gateways). Read-only. */
import type { BookingStatus, Page } from './admin';

export type PaymentOutcome = 'PAID' | 'FAILED' | 'PENDING';
export type PaymentView = 'ALL' | PaymentOutcome;

export interface FinanceOverview {
  from: string;
  to: string;
  currency: 'INR';
  totals: { orders: number; orderedMinor: number; capturedMinor: number; refundedMinor: number; netMinor: number; paid: number; failed: number; pending: number };
  refundsByStatus: Record<string, number>;
  openRefundRequests: number;
  settlements: { count: number; amountMinor: number };
  byDay: { date: string; capturedMinor: number; refundedMinor: number }[];
  topGrounds: { name: string; capturedMinor: number }[];
}

export interface PaymentOrder {
  id: string;
  status: string;
  outcome: PaymentOutcome;
  amountMinor: number;
  providerOrderId: string | null;
  createdAt: string;
  booking: { id: string; status: BookingStatus };
  customer: { id: string; displayName: string };
  ground: { id: string | null; name: string | null };
  owner: { id: string; name: string | null };
  capturedMinor: number;
  refundedMinor: number;
  attempts: number;
  failedAttempts: number;
}

export interface RefundRow {
  id: string;
  amountMinor: number;
  /** Latest provider status; RECORDED when no provider event exists yet. */
  status: string;
  updatedAt: string | null;
  requestedAt: string | null;
  reason: string | null;
  paymentId: string;
  orderId: string | null;
  booking: { id: string; status: BookingStatus } | null;
  customer: { id: string; displayName: string } | null;
  ground: string | null;
}

export interface PaymentDetail extends PaymentOrder {
  attemptList: { id: string; status: string; amountMinor: number; providerPaymentId: string | null }[];
  payments: {
    id: string;
    capturedMinor: number;
    refundedMinor: number;
    currency: string;
    allocatedMinor: number;
    events: { type: string; at: string; providerEventId: string | null }[];
  }[];
  refunds: RefundRow[];
}

export interface RefundDetail extends RefundRow {
  events: { status: string; at: string; providerEventId: string | null }[];
  payment: { id: string; capturedMinor: number; refundedMinor: number; currency: string } | null;
}

export type ApprovalKind = 'REFUND' | 'SETTLEMENT' | 'PAYOUT_CHANGE';

export interface ApprovalQueue {
  kind: ApprovalKind;
  decisionsEnabled: false;
  disabledReason: string;
  waiting: {
    id: string;
    status: string;
    amountMinor?: number;
    owner: { id: string; name: string | null };
    requestedBy?: string | null;
    periodFrom?: string | null;
    periodTo?: string | null;
    currentAccount?: string | null;
    proposedReference?: string | null;
  }[];
  decided: { id: string; decision: string; decidedAt: string | null; maker: string | null; checker: string | null; targetId: string }[];
}

export interface FinanceConfig {
  editable: false;
  agreements: {
    id: string;
    name: string;
    owner: { id: string; name: string | null };
    versions: {
      version: number;
      basis: string;
      rateBps: number | null;
      fixedMinor: number | null;
      base: string | null;
      effectiveFrom: string | null;
      effectiveTo: string | null;
      createdBy: string | null;
      approvedBy: string | null;
      approvedAt: string | null;
    }[];
  }[];
  legacyRules: { id: string; rateBps: number; owner: string | null; effectiveAt: string | null; expiresAt: string | null }[];
  taxRates: { category: string | null; categoryName: string | null; sacCode: string | null; rateBps: number; effectiveFrom: string; effectiveTo: string | null; legalReference: string | null; approvedBy: string | null }[];
  withholding: { code: string; rateBps: number; effectiveFrom: string; effectiveTo: string | null; legalReference: string | null; approvedBy: string | null }[];
  placeOfSupply: { supplyKind: string; rule: string; legalReference: string | null; approvedBy: string | null; approvedAt: string | null }[];
  switches: { code: string; enabled: boolean; approvalReference: string | null; changedBy: string | null; changedAt: string | null }[];
}

export interface Settlement {
  id: string;
  status: string;
  amountMinor: number;
  owner: { id: string; name: string | null };
  periodFrom: string | null;
  periodTo: string | null;
  lines: number;
}

export interface SettlementDetail extends Omit<Settlement, 'lines'> {
  account: { masked: string | null; status: string | null };
  lines: { id: string; paymentId: string; amountMinor: number }[];
  payouts: { id: string; status: string; amountMinor: number; providerPayoutId: string | null }[];
}

export interface ReconciliationRun {
  id: string;
  status: string;
  startedAt: string | null;
  completedAt: string | null;
  items: number;
  mismatches: number;
}

export interface ReconciliationItem {
  id: string;
  status: string;
  providerReference: string | null;
  expectedMinor: number | null;
  actualMinor: number | null;
  differenceMinor: number;
}

export interface Ledger {
  from: string;
  to: string;
  organizationId: string | null;
  journals: number;
  trialBalance: { code: string; name: string | null; type: string | null; debitMinor: number; creditMinor: number; netMinor: number }[];
  balanced: boolean;
  recent: { id: string; event: string; entryDate: string; owner: string | null; maker: string | null; checker: string | null; lines: { account: string; signedMinor: number }[] }[];
  periods: { startsOn: string; endsOn: string; owner: string | null; closed: boolean; closedBy: string | null }[];
}

export interface FinanceDocument {
  id: string;
  documentType: string;
  kind: string;
  number: string;
  issuedAt: string;
  bookingId: string | null;
  totalMinor: number;
  taxableMinor: number;
  taxMinor: number;
  originalId: string | null;
}

export interface TaxSummary {
  organizationId: string;
  from: string;
  to: string;
  currency: 'INR';
  basis: string;
  rows: { kind: string; rateBps: number; regime: string; taxableMinor: number; cgstMinor: number; sgstMinor: number; igstMinor: number; totalMinor: number }[];
}

export interface CommissionEarnings extends Page<{
  bookingId: string;
  supplyDate: string;
  grossMinor: number;
  taxableMinor: number;
  supplyTaxMinor: number;
  commissionBasis: string | null;
  commissionMinor: number;
  commissionTaxMinor: number;
  tcsMinor: number;
  tdsMinor: number;
  ownerNetMinor: number;
}> {
  organizationId: string;
  from: string;
  to: string;
  totals: { grossMinor: number; commissionMinor: number; commissionTaxMinor: number; tcsMinor: number; tdsMinor: number; ownerNetMinor: number };
}

export interface Range {
  from?: string | null;
  to?: string | null;
}

export interface AdminFinanceApi {
  financeOverview(token: string, range: Range): Promise<FinanceOverview>;
  payments(token: string, q: Range & { view?: PaymentView; q?: string; limit?: number; offset?: number }): Promise<Page<PaymentOrder> & { sumMinor: number }>;
  payment(token: string, id: string): Promise<PaymentDetail>;
  refunds(token: string, q: Range & { status?: string | null; limit?: number; offset?: number }): Promise<Page<RefundRow> & { sumMinor: number; byStatus: Record<string, number> }>;
  refund(token: string, id: string): Promise<RefundDetail>;
  approvals(token: string, kind: ApprovalKind): Promise<ApprovalQueue>;
  financeConfig(token: string): Promise<FinanceConfig>;
  settlements(token: string, q: { status?: string | null; limit?: number; offset?: number }): Promise<Page<Settlement> & { sumMinor: number }>;
  settlement(token: string, id: string): Promise<SettlementDetail>;
  reconciliationRuns(token: string, q: { limit?: number; offset?: number }): Promise<Page<ReconciliationRun>>;
  reconciliationItems(token: string, runId: string, q: { limit?: number; offset?: number }): Promise<Page<ReconciliationItem> & { runId: string }>;
  ledger(token: string, q: Range & { organizationId?: string | null }): Promise<Ledger>;
  financeOwners(token: string): Promise<{ id: string; name: string }[]>;
  financeDocuments(token: string, q: Range & { organizationId: string; kind?: string | null; limit?: number; offset?: number }): Promise<Page<FinanceDocument> & { organizationId: string; from: string; to: string }>;
  financeDocument(token: string, organizationId: string, id: string): Promise<Record<string, unknown>>;
  taxSummary(token: string, q: Range & { organizationId: string }): Promise<TaxSummary>;
  commissionEarnings(token: string, q: Range & { organizationId: string; limit?: number; offset?: number }): Promise<CommissionEarnings>;
}
