-- Query-plan evidence for Finance Increment 4 (0032). Isolated test databases only: seeds synthetic
-- volume inside one transaction and rolls it back. Triggers and FK checks are suspended for the
-- seed (session_replication_role = replica); CHECK constraints still apply to every seeded row.
-- Run: psql -v ON_ERROR_STOP=1 -f finance_r16_explain.sql
BEGIN;
SET LOCAL session_replication_role = replica;

-- 40 organizations x 1,500 bookings = 60,000 snapshots, 60,000 customer invoices, 60,000 commission
-- invoices, 6,000 credit notes, 240,000 tax lines and 120,000 document events.
CREATE TEMP TABLE seed_org AS SELECT gen_random_uuid() AS o, n FROM generate_series(1, 40) n;
CREATE TEMP TABLE seed_booking AS
SELECT o, n, k, gen_random_uuid() AS b, gen_random_uuid() AS s, gen_random_uuid() AS ci, gen_random_uuid() AS pi,
       timestamptz '2025-04-01 00:00+05:30' + (k * interval '5 hours') AS at
FROM seed_org, generate_series(1, 1500) k;

INSERT INTO finance.booking_financial_snapshots(organization_id, id, booking_id, payment_id, booked_at, supply_date, gross_minor, pricing_mode,
  supplier_registration_id, supplier_registration_type, supplier_state_code, place_of_supply_code, supply_regime, supply_rate_bps,
  taxable_minor, cgst_minor, sgst_minor, igst_minor, commission_version_id, commission_basis, commission_base_minor, commission_minor,
  commission_regime, commission_rate_bps, commission_cgst_minor, commission_sgst_minor, commission_igst_minor, tcs_minor, tds_minor,
  owner_net_minor, policy)
SELECT o, s, b, gen_random_uuid(), at, (at AT TIME ZONE 'Asia/Kolkata')::date, 118000, 'INCLUSIVE', gen_random_uuid(), 'REGULAR', '29', '29', 'INTRA', 1800,
  100000, 9000, 9000, 0, gen_random_uuid(), 'PERCENT', 100000, 10000, 'INTRA', 1800, 900, 900, 0, 0, 0, 106200, '{}'
FROM seed_booking;

INSERT INTO finance.invoices(id, organization_id, booking_id, invoice_number, total_minor, issued_at, document_kind, snapshot_id, supplier_key,
  financial_year, sequence_number, supplier_legal_name, supplier_state_code, recipient_name, recipient_state_code, place_of_supply_code,
  tax_regime, pricing_mode, taxable_minor, cgst_minor, sgst_minor, igst_minor, rate_bps)
SELECT ci, o, b, 'INV/2526/' || lpad(k::text, 6, '0'), 118000, at, 'CUSTOMER_BOOKING', s, 'ORG:' || o, '2025-26', k, 'Seed owner', '29', 'Seed customer', '29', '29',
  'INTRA', 'INCLUSIVE', 100000, 9000, 9000, 0, 1800 FROM seed_booking
UNION ALL
SELECT pi, o, b, 'PGC/2526/' || lpad(((n - 1) * 1500 + k)::text, 6, '0'), 11800, at, 'PLATFORM_COMMISSION', s, 'PLATFORM:SEED', '2025-26', (n - 1) * 1500 + k,
  'Seed platform', '29', 'Seed owner', '29', '29', 'INTRA', 'EXCLUSIVE', 10000, 900, 900, 0, 1800 FROM seed_booking;

INSERT INTO finance.credit_notes(id, organization_id, invoice_id, refund_id, note_number, amount_minor, note_type, status, supplier_key, financial_year,
  sequence_number, taxable_minor, cgst_minor, sgst_minor, igst_minor, issued_at)
SELECT gen_random_uuid(), o, ci, gen_random_uuid(), 'CRN/2526/' || lpad(k::text, 6, '0'), 59000, 'CREDIT', 'ISSUED', 'ORG:' || o, '2025-26', k,
  50000, 4500, 4500, 0, at + interval '1 day'
FROM seed_booking WHERE k % 10 = 0;

INSERT INTO finance.tax_lines(id, organization_id, booking_id, tax_category_id, taxable_minor, tax_minor, snapshot_id, subject, component, rate_bps)
SELECT gen_random_uuid(), o, b, gen_random_uuid(), 100000, 9000, s, subject, component, 900
FROM seed_booking, (VALUES ('SUPPLY','CGST'),('SUPPLY','SGST'),('COMMISSION','CGST'),('COMMISSION','SGST')) x(subject, component);

INSERT INTO finance.document_events(organization_id, document_type, document_id, action, actor_kind, occurred_at)
SELECT o, 'INVOICE', ci, 'ISSUED', 'SYSTEM', at FROM seed_booking
UNION ALL SELECT o, 'INVOICE', pi, 'ISSUED', 'SYSTEM', at FROM seed_booking;

ANALYZE finance.booking_financial_snapshots, finance.invoices, finance.credit_notes, finance.tax_lines, finance.document_events;
SET LOCAL session_replication_role = origin;

\echo '== Q1 admin/owner document list: one organization, 30 India days, newest first (invoices_report)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT i.id, i.invoice_number, i.issued_at FROM finance.invoices i
WHERE i.organization_id = (SELECT o FROM seed_org WHERE n = 7) AND i.document_kind IS NOT NULL
  AND i.issued_at >= finance.fin_ist_start(date '2025-06-01') AND i.issued_at < finance.fin_ist_start(date '2025-07-01')
ORDER BY i.issued_at DESC, i.id LIMIT 25;

\echo '== Q2 issued credit notes in the same window (credit_notes_report, partial on status)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT c.id FROM finance.credit_notes c
WHERE c.organization_id = (SELECT o FROM seed_org WHERE n = 7) AND c.status = 'ISSUED'
  AND c.issued_at >= finance.fin_ist_start(date '2025-06-01') AND c.issued_at < finance.fin_ist_start(date '2025-07-01');

\echo '== Q3 commission report: snapshots by organization and supply date (booking_snapshots_supply_date)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT booking_id, commission_minor FROM finance.booking_financial_snapshots
WHERE organization_id = (SELECT o FROM seed_org WHERE n = 7) AND supply_date >= date '2025-06-01' AND supply_date < date '2025-07-01'
ORDER BY supply_date DESC, booking_id LIMIT 25;

\echo '== Q4 duplicate-invoice guard: invoice of a kind for a booking (invoice_once_per_booking)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM finance.invoices WHERE organization_id = (SELECT o FROM seed_booking WHERE n = 7 AND k = 700)
  AND booking_id = (SELECT b FROM seed_booking WHERE n = 7 AND k = 700) AND document_kind = 'CUSTOMER_BOOKING';

\echo '== Q5 snapshot by booking (booking_financial_snapshots unique organization_id, booking_id)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM finance.booking_financial_snapshots WHERE organization_id = (SELECT o FROM seed_booking WHERE n = 7 AND k = 700)
  AND booking_id = (SELECT b FROM seed_booking WHERE n = 7 AND k = 700);

\echo '== Q6 prior credits on an invoice before a new note (note_once_per_refund prefix)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT sum(amount_minor) FROM finance.credit_notes WHERE organization_id = (SELECT o FROM seed_booking WHERE n = 7 AND k = 700)
  AND invoice_id = (SELECT ci FROM seed_booking WHERE n = 7 AND k = 700);

\echo '== Q7 tax lines of a snapshot (tax_lines_snapshot)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT component, tax_minor FROM finance.tax_lines WHERE organization_id = (SELECT o FROM seed_booking WHERE n = 7 AND k = 700)
  AND snapshot_id = (SELECT s FROM seed_booking WHERE n = 7 AND k = 700);

\echo '== Q8 audit trail of a document (document_events_document)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT action, occurred_at FROM finance.document_events WHERE organization_id = (SELECT o FROM seed_booking WHERE n = 7 AND k = 700)
  AND document_id = (SELECT ci FROM seed_booking WHERE n = 7 AND k = 700) ORDER BY occurred_at;

\echo '== Q9 invoice number uniqueness per supplier (invoices_supplier_number)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM finance.invoices WHERE supplier_key = 'PLATFORM:SEED' AND invoice_number = 'PGC/2526/012345';

\echo '== Q10 document sequence row lock target (document_sequences primary key)'
EXPLAIN (COSTS OFF)
SELECT last_number FROM finance.document_sequences WHERE supplier_key = 'ORG:x' AND document_type = 'INVOICE' AND financial_year = '2025-26';

ROLLBACK;
