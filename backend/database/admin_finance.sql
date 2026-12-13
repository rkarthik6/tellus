-- Admin web phase 7, finance (ADM-051 to ADM-065). Read-only: no live refunds, payouts or settlements.
-- SECURITY DEFINER gateways owned by pitchgo_admin_owner; every one requires finance:view.
-- Finance configuration (commission, GST, TCS/TDS, place of supply, policy switches) is maker-checker by
-- PostgreSQL login (finance branch, 0031/0032) and is only shown here, never written.
-- Invoices, credit notes, tax summary and per-owner commission earnings reuse the 0032 gateways
-- (operations.admin_finance_*); this file adds payments, refunds, approval queues, configuration,
-- settlements, reconciliation and the ledger.

-- 1. Read access for the gateway owner (SELECT only).
GRANT USAGE ON SCHEMA master TO pitchgo_admin_owner;
GRANT SELECT ON finance.payment_events, finance.refund_requests, finance.approvals, finance.commission_rules,
  finance.commission_agreements, finance.commission_agreement_versions, finance.policy_switches, finance.withholding_rates,
  finance.tax_rate_versions, finance.place_of_supply_rules, finance.settlements, finance.settlement_lines, finance.payouts,
  finance.payout_accounts, finance.payout_account_changes, finance.reconciliation_runs, finance.reconciliation_items,
  finance.journals, finance.journal_lines, finance.accounts, finance.ledger_periods, master.tax_categories
TO pitchgo_admin_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['finance.payment_events','finance.refund_requests','finance.approvals','finance.commission_rules',
   'finance.commission_agreements','finance.commission_agreement_versions','finance.policy_switches','finance.withholding_rates',
   'finance.tax_rate_versions','finance.place_of_supply_rules','finance.settlements','finance.settlement_lines','finance.payouts',
   'finance.payout_accounts','finance.payout_account_changes','finance.reconciliation_runs','finance.reconciliation_items',
   'finance.journals','finance.journal_lines','finance.accounts','finance.ledger_periods','master.tax_categories'] LOOP
   EXECUTE format('CREATE POLICY admin_finance_read ON %s FOR SELECT TO pitchgo_admin_owner USING (true)', t);
 END LOOP;
END $$;

-- 2. Helpers (owner only).

-- One row per payment order with its booking, customer, ground and money. Captured and refunded come from
-- the payments allocated to the order. Orders are dated by their booking's creation (payments carry no time).
CREATE FUNCTION operations.admin_fin_order_base(p_id uuid)
RETURNS TABLE(id uuid, organization_id uuid, status text, amount_minor bigint, provider_order_id text,
              booking_id uuid, booking_status text, created_at timestamptz, user_id uuid, customer_name text,
              ground_id uuid, ground_name text, organization_name text, captured_minor bigint, refunded_minor bigint,
              attempts bigint, failed_attempts bigint, kind text)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT o.id, o.organization_id, o.status, o.amount_minor, o.provider_order_id,
        b.id, b.status, b.created_at, b.user_id, u.display_name, g.id, g.name, org.name,
        COALESCE(m.captured, 0), COALESCE(m.refunded, 0),
        (SELECT count(*) FROM finance.payment_attempts pt WHERE pt.order_id = o.id),
        (SELECT count(*) FROM finance.payment_attempts pt WHERE pt.order_id = o.id AND pt.status = 'FAILED'),
        CASE WHEN o.status = 'CAPTURED' THEN 'PAID'
             WHEN EXISTS (SELECT 1 FROM finance.payment_attempts pt WHERE pt.order_id = o.id AND pt.status = 'FAILED')
               OR b.status IN ('EXPIRED','CANCELLED') THEN 'FAILED'
             ELSE 'PENDING' END
 FROM finance.payment_orders o
 JOIN reservation.bookings b ON b.organization_id = o.organization_id AND b.id = o.booking_id
 JOIN iam.users u ON u.id = b.user_id
 LEFT JOIN organization.organizations org ON org.id = o.organization_id
 LEFT JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 LEFT JOIN venue.playing_areas pa ON pa.organization_id = s.organization_id AND pa.id = s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id
 LEFT JOIN LATERAL (SELECT sum(p.captured_minor) AS captured, sum(p.refunded_minor) AS refunded
                    FROM finance.payment_allocations al JOIN finance.payments p ON p.id = al.payment_id
                    WHERE al.order_id = o.id) m ON true
 WHERE o.booking_id IS NOT NULL AND (p_id IS NULL OR o.id = p_id)
$$;

CREATE FUNCTION operations.admin_fin_order_json(r record) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
BEGIN
 RETURN jsonb_build_object(
   'id', r.id, 'status', r.status, 'outcome', r.kind, 'amountMinor', r.amount_minor, 'providerOrderId', r.provider_order_id,
   'createdAt', operations.admin_ts(r.created_at),
   'booking', jsonb_build_object('id', r.booking_id, 'status', r.booking_status),
   'customer', jsonb_build_object('id', r.user_id, 'displayName', r.customer_name),
   'ground', jsonb_build_object('id', r.ground_id, 'name', r.ground_name),
   'owner', jsonb_build_object('id', r.organization_id, 'name', r.organization_name),
   'capturedMinor', r.captured_minor, 'refundedMinor', r.refunded_minor,
   'attempts', r.attempts, 'failedAttempts', r.failed_attempts);
END $$;

-- One row per refund with its latest provider event, cancellation and booking.
CREATE FUNCTION operations.admin_fin_refund_base(p_id uuid)
RETURNS TABLE(id uuid, organization_id uuid, amount_minor bigint, payment_id uuid, status text, updated_at timestamptz,
              booking_id uuid, booking_status text, user_id uuid, customer_name text, ground_name text,
              requested_at timestamptz, reason text, order_id uuid)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT rf.id, rf.organization_id, rf.amount_minor, rf.payment_id,
        COALESCE(ev.status, 'RECORDED'), ev.occurred_at,
        b.id, b.status, b.user_id, u.display_name, g.name, c.requested_at, cr.description, o.id
 FROM finance.refunds rf
 LEFT JOIN LATERAL (SELECT e.status, e.occurred_at FROM finance.refund_events e WHERE e.refund_id = rf.id
                    ORDER BY e.occurred_at DESC, e.id LIMIT 1) ev ON true
 LEFT JOIN LATERAL (SELECT al.order_id FROM finance.payment_allocations al WHERE al.payment_id = rf.payment_id LIMIT 1) al ON true
 LEFT JOIN finance.payment_orders o ON o.id = al.order_id
 LEFT JOIN reservation.bookings b ON b.organization_id = o.organization_id AND b.id = o.booking_id
 LEFT JOIN iam.users u ON u.id = b.user_id
 LEFT JOIN reservation.cancellations c ON c.organization_id = b.organization_id AND c.booking_id = b.id
 LEFT JOIN master.cancellation_reasons cr ON cr.id = c.reason_id
 LEFT JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 LEFT JOIN venue.playing_areas pa ON pa.organization_id = s.organization_id AND pa.id = s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id
 WHERE p_id IS NULL OR rf.id = p_id
$$;

CREATE FUNCTION operations.admin_fin_refund_json(r record) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
BEGIN
 RETURN jsonb_build_object(
   'id', r.id, 'amountMinor', r.amount_minor, 'status', r.status, 'updatedAt', operations.admin_ts(r.updated_at),
   'requestedAt', operations.admin_ts(r.requested_at), 'reason', r.reason, 'paymentId', r.payment_id, 'orderId', r.order_id,
   'booking', CASE WHEN r.booking_id IS NULL THEN NULL ELSE jsonb_build_object('id', r.booking_id, 'status', r.booking_status) END,
   'customer', CASE WHEN r.user_id IS NULL THEN NULL ELSE jsonb_build_object('id', r.user_id, 'displayName', r.customer_name) END,
   'ground', r.ground_name);
END $$;

CREATE FUNCTION operations.admin_fin_status_code(v text) RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF v IS NULL THEN RETURN NULL; END IF;
 IF v !~ '^[A-Z_]{2,30}$' THEN RAISE EXCEPTION 'invalid status filter' USING ERRCODE='22023'; END IF;
 RETURN v;
END $$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-051. Money summary for orders whose booking was created in the range (India dates, default 30 days).
CREATE FUNCTION operations.admin_fin_overview(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 result jsonb;
BEGIN
 WITH o AS (
   SELECT x.*, (x.created_at AT TIME ZONE 'Asia/Kolkata')::date AS d FROM operations.admin_fin_order_base(NULL) x
   WHERE (x.created_at AT TIME ZONE 'Asia/Kolkata')::date <@ r
 ), days AS (
   SELECT g::date AS d FROM generate_series(lower(r), upper(r) - 1, interval '1 day') g
 ), refunds AS (
   SELECT x.* FROM operations.admin_fin_refund_base(NULL) x
 )
 SELECT jsonb_build_object(
   'from', lower(r)::text, 'to', (upper(r) - 1)::text, 'currency', 'INR',
   'totals', jsonb_build_object(
      'orders', (SELECT count(*) FROM o), 'orderedMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM o),
      'capturedMinor', (SELECT COALESCE(sum(captured_minor), 0) FROM o),
      'refundedMinor', (SELECT COALESCE(sum(refunded_minor), 0) FROM o),
      'netMinor', (SELECT COALESCE(sum(captured_minor - refunded_minor), 0) FROM o),
      'paid', (SELECT count(*) FROM o WHERE kind = 'PAID'), 'failed', (SELECT count(*) FROM o WHERE kind = 'FAILED'),
      'pending', (SELECT count(*) FROM o WHERE kind = 'PENDING')),
   'refundsByStatus', COALESCE((SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM refunds GROUP BY status) z), '{}'::jsonb),
   'openRefundRequests', (SELECT count(*) FROM finance.refund_requests WHERE status NOT IN ('APPROVED','REJECTED','PROCESSED','CANCELLED')),
   'settlements', jsonb_build_object('count', (SELECT count(*) FROM finance.settlements),
                                     'amountMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM finance.settlements)),
   'byDay', (SELECT jsonb_agg(jsonb_build_object('date', days.d::text,
                 'capturedMinor', (SELECT COALESCE(sum(captured_minor), 0) FROM o WHERE o.d = days.d),
                 'refundedMinor', (SELECT COALESCE(sum(refunded_minor), 0) FROM o WHERE o.d = days.d)) ORDER BY days.d) FROM days),
   'topGrounds', COALESCE((SELECT jsonb_agg(jsonb_build_object('name', ground_name, 'capturedMinor', c) ORDER BY c DESC)
                  FROM (SELECT ground_name, sum(captured_minor) c FROM o WHERE ground_name IS NOT NULL GROUP BY ground_name ORDER BY 2 DESC LIMIT 5) t), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-052 (ALL) and ADM-054 (FAILED). PENDING lists unpaid orders on live bookings. A search is audited.
CREATE FUNCTION operations.admin_fin_payments(p_view text, p_query text, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 v text := COALESCE(p_view, 'ALL');
 q text := NULLIF(btrim(COALESCE(p_query, '')), '');
 pattern text;
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF v NOT IN ('ALL','PAID','FAILED','PENDING') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := operations.admin_search_pattern(q);
   PERFORM operations.admin_audit(a, 'admin.payments_searched', 'finance.payment_orders', NULL, jsonb_build_object('query', q, 'view', v));
 END IF;
 WITH m AS (
   SELECT x.* FROM operations.admin_fin_order_base(NULL) x
   WHERE (v = 'ALL' OR x.kind = v)
     AND (p_from IS NULL OR (x.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
     AND (p_to IS NULL OR (x.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
     AND (pattern IS NULL OR x.id::text = lower(q) OR x.booking_id::text = lower(q) OR x.provider_order_id = q
          OR x.customer_name ILIKE pattern OR x.ground_name ILIKE pattern OR x.organization_name ILIKE pattern)
 ), page AS (SELECT * FROM m ORDER BY created_at DESC, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'sumMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM m),
   'items', COALESCE((SELECT jsonb_agg(operations.admin_fin_order_json(p) ORDER BY p.created_at DESC, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-053. One order with attempts, provider events, payments and refunds. Opening it is audited.
CREATE FUNCTION operations.admin_fin_payment(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 r record;
BEGIN
 SELECT * INTO r FROM operations.admin_fin_order_base(p_id);
 IF NOT FOUND THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, 'admin.payment_viewed', 'finance.payment_orders', p_id, '{}'::jsonb);
 RETURN operations.admin_fin_order_json(r) || jsonb_build_object(
   'attemptList', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', pt.id, 'status', pt.status, 'amountMinor', pt.amount_minor,
       'providerPaymentId', pt.provider_payment_id) ORDER BY pt.id) FROM finance.payment_attempts pt WHERE pt.order_id = p_id), '[]'::jsonb),
   'payments', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'capturedMinor', p.captured_minor, 'refundedMinor', p.refunded_minor,
       'currency', p.currency, 'allocatedMinor', al.amount_minor,
       'events', COALESCE((SELECT jsonb_agg(jsonb_build_object('type', e.event_type, 'at', operations.admin_ts(e.occurred_at),
                    'providerEventId', e.provider_event_id) ORDER BY e.occurred_at) FROM finance.payment_events e WHERE e.payment_id = p.id), '[]'::jsonb))
       ORDER BY p.id) FROM finance.payment_allocations al JOIN finance.payments p ON p.id = al.payment_id WHERE al.order_id = p_id), '[]'::jsonb),
   'refunds', COALESCE((SELECT jsonb_agg(operations.admin_fin_refund_json(x) ORDER BY x.requested_at NULLS LAST, x.id)
       FROM operations.admin_fin_refund_base(NULL) x WHERE x.order_id = p_id), '[]'::jsonb));
END $$;

-- ADM-055. Refunds created by cancellations, with their latest provider status (RECORDED = no provider
-- event yet). Live refunds are disabled, so SKIPPED means the provider call was deliberately not made.
CREATE FUNCTION operations.admin_fin_refunds(p_status text, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 st text := operations.admin_fin_status_code(p_status);
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 WITH allr AS (SELECT * FROM operations.admin_fin_refund_base(NULL)),
 m AS (
   SELECT * FROM allr x
   WHERE (st IS NULL OR x.status = st)
     AND (p_from IS NULL OR (COALESCE(x.requested_at, x.updated_at) AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
     AND (p_to IS NULL OR (COALESCE(x.requested_at, x.updated_at) AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
 ), page AS (SELECT * FROM m ORDER BY COALESCE(requested_at, updated_at) DESC NULLS LAST, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'sumMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM m),
   'byStatus', COALESCE((SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM allr GROUP BY status) z), '{}'::jsonb),
   'items', COALESCE((SELECT jsonb_agg(operations.admin_fin_refund_json(p) ORDER BY COALESCE(p.requested_at, p.updated_at) DESC NULLS LAST, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-056. One refund with every provider event. Opening it is audited.
CREATE FUNCTION operations.admin_fin_refund(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 r record;
BEGIN
 SELECT * INTO r FROM operations.admin_fin_refund_base(p_id);
 IF NOT FOUND THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, 'admin.refund_viewed', 'finance.refunds', p_id, '{}'::jsonb);
 RETURN operations.admin_fin_refund_json(r) || jsonb_build_object(
   'events', COALESCE((SELECT jsonb_agg(jsonb_build_object('status', e.status, 'at', operations.admin_ts(e.occurred_at),
       'providerEventId', e.provider_event_id) ORDER BY e.occurred_at, e.id) FROM finance.refund_events e WHERE e.refund_id = p_id), '[]'::jsonb),
   'payment', (SELECT jsonb_build_object('id', p.id, 'capturedMinor', p.captured_minor, 'refundedMinor', p.refunded_minor, 'currency', p.currency)
               FROM finance.payments p WHERE p.id = r.payment_id));
END $$;

-- ADM-057 (REFUND) and ADM-062 (SETTLEMENT); PAYOUT_CHANGE for bank-account changes. Queues and past
-- decisions. Decisions are not possible from the admin web: live refunds and settlements are not authorised.
CREATE FUNCTION operations.admin_fin_approvals(p_kind text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 k text := COALESCE(p_kind, 'REFUND');
 waiting jsonb;
BEGIN
 IF k NOT IN ('REFUND','SETTLEMENT','PAYOUT_CHANGE') THEN RAISE EXCEPTION 'invalid kind' USING ERRCODE='22023'; END IF;
 IF k = 'REFUND' THEN
   SELECT COALESCE(jsonb_agg(jsonb_build_object('id', rq.id, 'status', rq.status, 'amountMinor', rq.amount_minor, 'paymentId', rq.payment_id,
            'owner', jsonb_build_object('id', rq.organization_id, 'name', o.name),
            'requestedBy', (SELECT display_name FROM iam.users WHERE id = rq.requested_by)) ORDER BY rq.id), '[]'::jsonb)
   INTO waiting FROM finance.refund_requests rq LEFT JOIN organization.organizations o ON o.id = rq.organization_id
   WHERE NOT EXISTS (SELECT 1 FROM finance.approvals ap WHERE ap.refund_request_id = rq.id AND ap.decision IS NOT NULL);
 ELSIF k = 'SETTLEMENT' THEN
   SELECT COALESCE(jsonb_agg(jsonb_build_object('id', st.id, 'status', st.status, 'amountMinor', st.amount_minor,
            'owner', jsonb_build_object('id', st.organization_id, 'name', o.name),
            'periodFrom', operations.admin_ts(lower(st.period)), 'periodTo', operations.admin_ts(upper(st.period))) ORDER BY lower(st.period) DESC, st.id), '[]'::jsonb)
   INTO waiting FROM finance.settlements st LEFT JOIN organization.organizations o ON o.id = st.organization_id
   WHERE NOT EXISTS (SELECT 1 FROM finance.approvals ap WHERE ap.settlement_id = st.id AND ap.decision IS NOT NULL);
 ELSE
   SELECT COALESCE(jsonb_agg(jsonb_build_object('id', ch.id, 'status', ch.status,
            'owner', jsonb_build_object('id', ch.organization_id, 'name', o.name),
            'currentAccount', pa.masked_account,
            'proposedReference', CASE WHEN ch.proposed_provider_ref IS NULL THEN NULL ELSE '••••' || right(ch.proposed_provider_ref, 4) END) ORDER BY ch.id), '[]'::jsonb)
   INTO waiting FROM finance.payout_account_changes ch
   LEFT JOIN organization.organizations o ON o.id = ch.organization_id
   LEFT JOIN finance.payout_accounts pa ON pa.id = ch.account_id
   WHERE NOT EXISTS (SELECT 1 FROM finance.approvals ap WHERE ap.payout_change_id = ch.id AND ap.decision IS NOT NULL);
 END IF;
 RETURN jsonb_build_object('kind', k, 'decisionsEnabled', false,
   'disabledReason', 'Live refunds, payouts and settlements are not authorised. Decisions open when their release gates are met.',
   'waiting', waiting,
   'decided', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', ap.id, 'decision', ap.decision, 'decidedAt', operations.admin_ts(ap.decided_at),
        'maker', (SELECT display_name FROM iam.users WHERE id = ap.maker_id), 'checker', (SELECT display_name FROM iam.users WHERE id = ap.checker_id),
        'targetId', COALESCE(ap.refund_request_id, ap.settlement_id, ap.payout_change_id)) ORDER BY ap.decided_at DESC NULLS LAST, ap.id)
      FROM finance.approvals ap WHERE ap.decision IS NOT NULL
        AND ((k = 'REFUND' AND ap.refund_request_id IS NOT NULL) OR (k = 'SETTLEMENT' AND ap.settlement_id IS NOT NULL)
             OR (k = 'PAYOUT_CHANGE' AND ap.payout_change_id IS NOT NULL))), '[]'::jsonb));
END $$;

-- ADM-058. Commission and tax configuration, read-only. Changes are made by two distinct PostgreSQL logins
-- (maker and checker), not from the admin web.
CREATE FUNCTION operations.admin_fin_config() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view');
BEGIN
 RETURN jsonb_build_object(
   'editable', false,
   'agreements', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', ag.id, 'name', ag.name,
        'owner', jsonb_build_object('id', ag.organization_id, 'name', o.name),
        'versions', COALESCE((SELECT jsonb_agg(jsonb_build_object('version', v.version, 'basis', v.basis, 'rateBps', v.rate_bps,
             'fixedMinor', v.fixed_minor, 'base', v.base, 'effectiveFrom', operations.admin_ts(v.effective_from),
             'effectiveTo', operations.admin_ts(v.effective_to), 'createdBy', v.created_by, 'approvedBy', v.approved_by,
             'approvedAt', operations.admin_ts(v.approved_at)) ORDER BY v.version DESC)
           FROM finance.commission_agreement_versions v WHERE v.agreement_id = ag.id), '[]'::jsonb)) ORDER BY o.name NULLS LAST, ag.name)
      FROM finance.commission_agreements ag LEFT JOIN organization.organizations o ON o.id = ag.organization_id), '[]'::jsonb),
   'legacyRules', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', cr.id, 'rateBps', cr.rate_bps, 'owner', o.name,
        'effectiveAt', operations.admin_ts(cr.effective_at), 'expiresAt', operations.admin_ts(cr.expires_at)) ORDER BY cr.effective_at DESC)
      FROM finance.commission_rules cr LEFT JOIN organization.organizations o ON o.id = cr.organization_id), '[]'::jsonb),
   'taxRates', COALESCE((SELECT jsonb_agg(jsonb_build_object('category', tc.code, 'categoryName', tc.name, 'sacCode', t.sac_code,
        'rateBps', t.rate_bps, 'effectiveFrom', t.effective_from::text, 'effectiveTo', t.effective_to::text,
        'legalReference', t.legal_reference, 'approvedBy', t.approved_by) ORDER BY tc.code, t.effective_from DESC)
      FROM finance.tax_rate_versions t LEFT JOIN master.tax_categories tc ON tc.id = t.tax_category_id), '[]'::jsonb),
   'withholding', COALESCE((SELECT jsonb_agg(jsonb_build_object('code', w.code, 'rateBps', w.rate_bps, 'effectiveFrom', w.effective_from::text,
        'effectiveTo', w.effective_to::text, 'legalReference', w.legal_reference, 'approvedBy', w.approved_by) ORDER BY w.code, w.effective_from DESC)
      FROM finance.withholding_rates w), '[]'::jsonb),
   'placeOfSupply', COALESCE((SELECT jsonb_agg(jsonb_build_object('supplyKind', ps.supply_kind, 'rule', ps.rule,
        'legalReference', ps.legal_reference, 'approvedBy', ps.approved_by, 'approvedAt', operations.admin_ts(ps.approved_at)) ORDER BY ps.supply_kind)
      FROM finance.place_of_supply_rules ps), '[]'::jsonb),
   'switches', COALESCE((SELECT jsonb_agg(jsonb_build_object('code', s.code, 'enabled', s.enabled, 'approvalReference', s.approval_reference,
        'changedBy', s.changed_by, 'changedAt', operations.admin_ts(s.changed_at)) ORDER BY s.code)
      FROM finance.policy_switches s), '[]'::jsonb));
END $$;

-- ADM-060. Owner settlements. Payout account numbers stay masked.
CREATE FUNCTION operations.admin_fin_settlements(p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 st text := operations.admin_fin_status_code(p_status);
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 WITH m AS (
   SELECT s.*, o.name AS owner_name FROM finance.settlements s LEFT JOIN organization.organizations o ON o.id = s.organization_id
   WHERE st IS NULL OR s.status = st
 ), page AS (SELECT * FROM m ORDER BY lower(period) DESC NULLS LAST, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'sumMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM m),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'status', p.status, 'amountMinor', p.amount_minor,
       'owner', jsonb_build_object('id', p.organization_id, 'name', p.owner_name),
       'periodFrom', operations.admin_ts(lower(p.period)), 'periodTo', operations.admin_ts(upper(p.period)),
       'lines', (SELECT count(*) FROM finance.settlement_lines l WHERE l.settlement_id = p.id))
     ORDER BY lower(p.period) DESC NULLS LAST, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-061. One settlement with its payment lines and payouts. Opening it is audited.
CREATE FUNCTION operations.admin_fin_settlement(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 s record;
BEGIN
 SELECT st.*, o.name AS owner_name, pa.masked_account, pa.status AS account_status INTO s
 FROM finance.settlements st
 LEFT JOIN organization.organizations o ON o.id = st.organization_id
 LEFT JOIN finance.payout_accounts pa ON pa.id = st.account_id
 WHERE st.id = p_id;
 IF NOT FOUND THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, 'admin.settlement_viewed', 'finance.settlements', p_id, '{}'::jsonb);
 RETURN jsonb_build_object('id', s.id, 'status', s.status, 'amountMinor', s.amount_minor,
   'owner', jsonb_build_object('id', s.organization_id, 'name', s.owner_name),
   'account', jsonb_build_object('masked', s.masked_account, 'status', s.account_status),
   'periodFrom', operations.admin_ts(lower(s.period)), 'periodTo', operations.admin_ts(upper(s.period)),
   'lines', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'paymentId', l.payment_id, 'amountMinor', l.amount_minor) ORDER BY l.id)
                      FROM finance.settlement_lines l WHERE l.settlement_id = p_id), '[]'::jsonb),
   'payouts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', po.id, 'status', po.status, 'amountMinor', po.amount_minor,
                         'providerPayoutId', po.provider_payout_id) ORDER BY po.id)
                      FROM finance.payouts po WHERE po.settlement_id = p_id), '[]'::jsonb));
END $$;

-- ADM-063. Reconciliation runs with item counts; with p_run, that run's items.
CREATE FUNCTION operations.admin_fin_reconciliation(p_run uuid, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF p_run IS NULL THEN
   WITH page AS (SELECT * FROM finance.reconciliation_runs ORDER BY started_at DESC NULLS LAST, id LIMIT lim OFFSET off)
   SELECT jsonb_build_object('total', (SELECT count(*) FROM finance.reconciliation_runs), 'limit', lim, 'offset', off,
     'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'status', p.status,
         'startedAt', operations.admin_ts(p.started_at), 'completedAt', operations.admin_ts(p.completed_at),
         'items', (SELECT count(*) FROM finance.reconciliation_items i WHERE i.run_id = p.id),
         'mismatches', (SELECT count(*) FROM finance.reconciliation_items i WHERE i.run_id = p.id AND i.expected_minor IS DISTINCT FROM i.actual_minor))
       ORDER BY p.started_at DESC NULLS LAST, p.id) FROM page p), '[]'::jsonb)) INTO result;
 ELSE
   IF NOT EXISTS (SELECT 1 FROM finance.reconciliation_runs WHERE id = p_run) THEN RETURN NULL; END IF;
   WITH m AS (SELECT * FROM finance.reconciliation_items WHERE run_id = p_run),
   page AS (SELECT * FROM m ORDER BY (expected_minor IS DISTINCT FROM actual_minor) DESC, id LIMIT lim OFFSET off)
   SELECT jsonb_build_object('runId', p_run, 'total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
     'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'status', p.status, 'providerReference', p.provider_reference,
         'expectedMinor', p.expected_minor, 'actualMinor', p.actual_minor,
         'differenceMinor', COALESCE(p.actual_minor, 0) - COALESCE(p.expected_minor, 0))
       ORDER BY (p.expected_minor IS DISTINCT FROM p.actual_minor) DESC, p.id) FROM page p), '[]'::jsonb)) INTO result;
 END IF;
 RETURN result;
END $$;

-- ADM-065. Trial balance of posted journals for one owner organization (or all) between two dates,
-- the latest journals with their lines, and the ledger periods. Read-only.
CREATE FUNCTION operations.admin_fin_ledger(p_org uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 result jsonb;
BEGIN
 WITH j AS (
   SELECT * FROM finance.journals WHERE posted AND entry_date <@ r AND (p_org IS NULL OR organization_id = p_org)
 ), bal AS (
   SELECT l.account_code, sum(l.signed_minor) AS net,
          sum(CASE WHEN l.signed_minor > 0 THEN l.signed_minor ELSE 0 END) AS debit,
          sum(CASE WHEN l.signed_minor < 0 THEN -l.signed_minor ELSE 0 END) AS credit
   FROM j JOIN finance.journal_lines l ON l.organization_id = j.organization_id AND l.journal_id = j.id
   GROUP BY l.account_code
 )
 SELECT jsonb_build_object('from', lower(r)::text, 'to', (upper(r) - 1)::text, 'organizationId', p_org,
   'journals', (SELECT count(*) FROM j),
   'trialBalance', COALESCE((SELECT jsonb_agg(jsonb_build_object('code', b.account_code,
        'name', (SELECT min(ac.name) FROM finance.accounts ac WHERE ac.code = b.account_code),
        'type', (SELECT min(ac.account_type) FROM finance.accounts ac WHERE ac.code = b.account_code),
        'debitMinor', b.debit, 'creditMinor', b.credit, 'netMinor', b.net) ORDER BY b.account_code) FROM bal b), '[]'::jsonb),
   'balanced', (SELECT COALESCE(sum(net), 0) = 0 FROM bal),
   'recent', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'event', x.ledger_event, 'entryDate', x.entry_date::text,
        'owner', (SELECT name FROM organization.organizations WHERE id = x.organization_id),
        'maker', x.maker_role, 'checker', x.checker_role,
        'lines', (SELECT jsonb_agg(jsonb_build_object('account', l.account_code, 'signedMinor', l.signed_minor) ORDER BY l.signed_minor DESC, l.id)
                  FROM finance.journal_lines l WHERE l.organization_id = x.organization_id AND l.journal_id = x.id))
      ORDER BY x.entry_date DESC, x.id) FROM (SELECT * FROM j ORDER BY entry_date DESC, id LIMIT 50) x), '[]'::jsonb),
   'periods', COALESCE((SELECT jsonb_agg(jsonb_build_object('startsOn', lp.starts_on::text, 'endsOn', lp.ends_on::text,
        'owner', (SELECT name FROM organization.organizations WHERE id = lp.organization_id),
        'closed', lp.closed_at IS NOT NULL, 'closedBy', lp.closed_by) ORDER BY lp.starts_on DESC)
      FROM (SELECT * FROM finance.ledger_periods WHERE p_org IS NULL OR organization_id = p_org ORDER BY starts_on DESC LIMIT 24) lp), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-059 / ADM-064 pickers: owner organizations that have finance activity.
CREATE FUNCTION operations.admin_fin_owners() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view');
BEGIN
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name) ORDER BY o.name)
   FROM organization.organizations o
   WHERE EXISTS (SELECT 1 FROM finance.payment_orders po WHERE po.organization_id = o.id)
      OR EXISTS (SELECT 1 FROM finance.booking_financial_snapshots s WHERE s.organization_id = o.id)
      OR EXISTS (SELECT 1 FROM finance.invoices i WHERE i.organization_id = o.id)), '[]'::jsonb);
END $$;

-- 4. Ownership and execute rights.
DO $$
DECLARE f regprocedure;
BEGIN
 FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'operations' AND p.proname LIKE 'admin\_fin\_%' ESCAPE '\' LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_admin_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION operations.admin_fin_overview(date, date), operations.admin_fin_payments(text, text, date, date, int, int),
  operations.admin_fin_payment(uuid), operations.admin_fin_refunds(text, date, date, int, int), operations.admin_fin_refund(uuid),
  operations.admin_fin_approvals(text), operations.admin_fin_config(), operations.admin_fin_settlements(text, int, int),
  operations.admin_fin_settlement(uuid), operations.admin_fin_reconciliation(uuid, int, int), operations.admin_fin_ledger(uuid, date, date),
  operations.admin_fin_owners()
TO pitchgo_app;
