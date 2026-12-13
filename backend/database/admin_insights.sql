-- Admin web insights and customer follow-ups, read-only (roadmap stage 5, slice 5.8):
-- ADM-010 booking analytics, ADM-011 revenue analytics, ADM-012 pending actions,
-- ADM-015 customer bookings, ADM-016 customer transactions, ADM-018 deletion requests,
-- ADM-019 customer activity. (ADM-017 reuses operations.admin_customers.)
-- Same model as admin_access.sql. No tables or columns.
--
-- Data notes, so the screens say what they really measure:
--  * finance.payments and payment_attempts carry no timestamps and finance.payment_events is not
--    written yet, so revenue is dated by the booking's creation time.
--  * Mobile sign-ins are not written to iam.login_events; a MOBILE session's creation is the
--    sign-in event.

-- 1. More read access for the gateway owner.
GRANT USAGE ON SCHEMA compliance TO pitchgo_admin_owner;
GRANT SELECT ON compliance.privacy_requests, compliance.deletion_requests, compliance.deletion_actions,
  operations.security_events, operations.audit_logs, iam.login_events, organization.verification_requests
  TO pitchgo_admin_owner;
CREATE POLICY admin_access_read ON compliance.privacy_requests FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON compliance.deletion_requests FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON compliance.deletion_actions FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON operations.security_events FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON operations.audit_logs FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.login_events FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON organization.verification_requests FOR SELECT TO pitchgo_admin_owner USING (true);

-- 2. Helpers (owner only).
-- Validates a date range and fills defaults: the last p_default days, at most p_max days long.
CREATE FUNCTION operations.admin_range(p_from date, p_to date, p_default int, p_max int) RETURNS daterange
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE
 today date := (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date;
 t date := COALESCE(p_to, today);
 f date := COALESCE(p_from, t - (p_default - 1));
BEGIN
 IF t < f THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 IF t - f + 1 > p_max THEN RAISE EXCEPTION 'date range too long' USING ERRCODE='22023'; END IF;
 RETURN daterange(f, t, '[]');
END $$;

CREATE FUNCTION operations.ist_date(t timestamptz) RETURNS date LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT (t AT TIME ZONE 'Asia/Kolkata')::date
$$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-010. Bookings created in the range (India dates), at most 366 days.
CREATE FUNCTION operations.admin_booking_analytics(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('dashboard:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 result jsonb;
BEGIN
 WITH b AS (
   SELECT x.*, operations.ist_date(x.created_at) AS day,
          x.status IN ('CONFIRMED','COMPLETED','CANCELLED') AS was_paid
   FROM operations.admin_booking_base(NULL) x
   WHERE operations.ist_date(x.created_at) <@ r
 ), days AS (
   SELECT generate_series(lower(r), upper(r) - 1, interval '1 day')::date AS day
 ), counted AS (
   SELECT count(*) AS total,
          count(*) FILTER (WHERE was_paid) AS paid,
          count(*) FILTER (WHERE status = 'CANCELLED') AS cancelled,
          count(*) FILTER (WHERE status = 'EXPIRED') AS expired
   FROM b
 )
 SELECT jsonb_build_object(
   'from', lower(r)::text, 'to', (upper(r) - 1)::text,
   'totals', (SELECT jsonb_build_object('created', total, 'paid', paid, 'cancelled', cancelled, 'expired', expired,
       -- Share of created bookings that were paid for (confirmed at some point).
       'paymentRate', CASE WHEN total > 0 THEN round(paid::numeric / total, 4) END,
       -- Share of paid bookings that were later cancelled.
       'cancellationRate', CASE WHEN paid > 0 THEN round(cancelled::numeric / paid, 4) END) FROM counted),
   'daily', (SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
       'created', (SELECT count(*) FROM b WHERE b.day = d.day),
       'paid', (SELECT count(*) FROM b WHERE b.day = d.day AND b.was_paid),
       'cancelled', (SELECT count(*) FROM b WHERE b.day = d.day AND b.status = 'CANCELLED')) ORDER BY d.day) FROM days d),
   'byStatus', (SELECT jsonb_object_agg(st, (SELECT count(*) FROM b WHERE b.status = st))
                FROM unnest(ARRAY['PENDING_PAYMENT','CONFIRMED','COMPLETED','CANCELLED','EXPIRED']) st),
   'byGround', COALESCE((SELECT jsonb_agg(g ORDER BY (g->>'paid')::int DESC, g->>'name') FROM (
       SELECT jsonb_build_object('id', ground_id, 'name', COALESCE(ground_name, 'Unknown ground'), 'city', city,
              'created', count(*), 'paid', count(*) FILTER (WHERE was_paid)) AS g
       FROM b GROUP BY ground_id, ground_name, city ORDER BY count(*) FILTER (WHERE was_paid) DESC LIMIT 10) t), '[]'::jsonb),
   'byFormat', COALESCE((SELECT jsonb_object_agg(match_format, n) FROM (SELECT match_format, count(*) n FROM b WHERE was_paid GROUP BY 1) t), '{}'::jsonb),
   'byBallType', COALESCE((SELECT jsonb_object_agg(ball_type, n) FROM (SELECT ball_type, count(*) n FROM b WHERE was_paid GROUP BY 1) t), '{}'::jsonb),
   'bySide', COALESCE((SELECT jsonb_object_agg(COALESCE(side, 'UNKNOWN'), n) FROM (SELECT side, count(*) n FROM b WHERE was_paid GROUP BY 1) t), '{}'::jsonb),
   -- Paid bookings by match start hour (India time).
   'byStartHour', (SELECT jsonb_agg(jsonb_build_object('hour', h,
       'count', (SELECT count(*) FROM b WHERE b.was_paid AND extract(hour FROM lower(b.period) AT TIME ZONE 'Asia/Kolkata') = h)) ORDER BY h)
     FROM generate_series(0, 23) h),
   -- Paid bookings by days between booking and match.
   'leadTime', (SELECT jsonb_agg(jsonb_build_object('bucket', k, 'count', n) ORDER BY o) FROM (
       SELECT k, o, (SELECT count(*) FROM b WHERE b.was_paid AND
                (operations.ist_date(lower(b.period)) - b.day) BETWEEN lo AND hi) AS n
       FROM (VALUES ('Same day',1,0,0),('1-2 days',2,1,2),('3-7 days',3,3,7),('8-14 days',4,8,14),('15+ days',5,15,100000)) v(k,o,lo,hi)) t)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-011. Booking value by booking date. Needs finance:view.
CREATE FUNCTION operations.admin_revenue_analytics(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 result jsonb;
BEGIN
 WITH b AS (
   SELECT x.*, operations.ist_date(x.created_at) AS day FROM operations.admin_booking_base(NULL) x
   WHERE operations.ist_date(x.created_at) <@ r AND x.status IN ('CONFIRMED','COMPLETED','CANCELLED')
 ), refunds AS (
   SELECT operations.ist_date(c.requested_at) AS day, c.refund_minor, c.booking_id
   FROM reservation.cancellations c WHERE operations.ist_date(c.requested_at) <@ r
 ), days AS (
   SELECT generate_series(lower(r), upper(r) - 1, interval '1 day')::date AS day
 )
 SELECT jsonb_build_object(
   'from', lower(r)::text, 'to', (upper(r) - 1)::text, 'currency', 'INR',
   'basis', 'Paid bookings by the date they were made; refunds by the date the cancellation was requested.',
   'totals', jsonb_build_object(
      'bookedMinor', (SELECT COALESCE(sum(total_minor), 0) FROM b),
      'refundedMinor', (SELECT COALESCE(sum(refund_minor), 0) FROM refunds),
      'netMinor', (SELECT COALESCE(sum(total_minor), 0) FROM b) - (SELECT COALESCE(sum(refund_minor), 0) FROM refunds),
      'paidBookings', (SELECT count(*) FROM b),
      'averageBookingMinor', (SELECT round(avg(total_minor))::bigint FROM b)),
   'daily', (SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
       'bookedMinor', (SELECT COALESCE(sum(total_minor), 0) FROM b WHERE b.day = d.day),
       'refundedMinor', (SELECT COALESCE(sum(refund_minor), 0) FROM refunds WHERE refunds.day = d.day)) ORDER BY d.day) FROM days d),
   'byGround', COALESCE((SELECT jsonb_agg(g ORDER BY (g->>'bookedMinor')::bigint DESC, g->>'name') FROM (
       SELECT jsonb_build_object('id', ground_id, 'name', COALESCE(ground_name, 'Unknown ground'), 'city', city,
              'bookings', count(*), 'bookedMinor', sum(total_minor)) AS g
       FROM b GROUP BY ground_id, ground_name, city ORDER BY sum(total_minor) DESC LIMIT 10) t), '[]'::jsonb),
   -- All-time captured and refunded at the provider (no dates are stored for these yet).
   'provider', jsonb_build_object(
      'capturedMinor', (SELECT COALESCE(sum(captured_minor), 0) FROM finance.payments),
      'refundedMinor', (SELECT COALESCE(sum(refunded_minor), 0) FROM finance.payments))
 ) INTO result;
 RETURN result;
END $$;

-- ADM-012. Work waiting for someone. Each item appears only if the admin holds its permission.
CREATE FUNCTION operations.admin_pending_actions() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('dashboard:view');
 now_ts timestamptz := clock_timestamp();
 items jsonb := '[]'::jsonb;
BEGIN
 IF iam.admin_can(a, 'owners:view') THEN
  items := items || jsonb_build_object('key', 'ownerApplications', 'permission', 'owners:view', 'severity', 'MEDIUM',
    'label', 'Owner applications waiting for review',
    'count', (SELECT count(*) FROM organization.verification_requests WHERE status = 'PENDING'));
 END IF;
 IF iam.admin_can(a, 'bookings:view') THEN
  items := items || jsonb_build_object('key', 'awaitingCompletion', 'permission', 'bookings:view', 'severity', 'LOW',
    'label', 'Confirmed bookings whose match has ended (completion job not running)',
    'count', (SELECT count(*) FROM reservation.bookings b JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
              WHERE b.status = 'CONFIRMED' AND upper(s.period) <= now_ts));
  items := items || jsonb_build_object('key', 'lapsedHolds', 'permission', 'bookings:view', 'severity', 'LOW',
    'label', 'Holds past expiry, not yet swept',
    'count', (SELECT count(*) FROM reservation.holds WHERE status = 'ACTIVE' AND expires_at <= now_ts));
 END IF;
 IF iam.admin_can(a, 'finance:view') THEN
  items := items || jsonb_build_object('key', 'refundsAwaitingProvider', 'permission', 'finance:view', 'severity', 'MEDIUM',
    'label', 'Refunds not yet confirmed by the payment provider',
    'count', (SELECT count(*) FROM finance.refunds rf WHERE NOT EXISTS (
                SELECT 1 FROM finance.refund_events e WHERE e.refund_id = rf.id AND e.status IN ('PROCESSED','SKIPPED'))));
 END IF;
 IF iam.admin_can(a, 'users:manage') THEN
  items := items || jsonb_build_object('key', 'deletionRequests', 'permission', 'users:manage', 'severity', 'HIGH',
    'label', 'Account deletion requests not yet processed',
    'count', (SELECT count(*) FROM compliance.privacy_requests WHERE kind = 'DELETION' AND status IN ('PENDING','IN_PROGRESS')));
 END IF;
 IF iam.admin_can(a, 'security:view') THEN
  items := items || jsonb_build_object('key', 'securityEvents', 'permission', 'security:view', 'severity', 'HIGH',
    'label', 'High or critical security events in the last 24 hours',
    'count', (SELECT count(*) FROM operations.security_events WHERE severity IN ('HIGH','CRITICAL') AND occurred_at > now_ts - interval '24 hours'));
  items := items || jsonb_build_object('key', 'adminLockouts', 'permission', 'security:view', 'severity', 'MEDIUM',
    'label', 'Admin sign-in lockouts in the last 24 hours',
    'count', (SELECT count(*) FROM iam.login_events WHERE channel = 'ADMIN_WEB' AND outcome = 'LOCKED' AND occurred_at > now_ts - interval '24 hours'));
 END IF;
 RETURN jsonb_build_object('generatedAt', operations.admin_ts(now_ts), 'items', items);
END $$;

-- ADM-015. One customer's bookings, newest match first. Null when the id is not a customer.
CREATE FUNCTION operations.admin_customer_bookings(p_user uuid, p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('users:view');
 lim int := least(greatest(COALESCE(p_limit, 25), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 name text;
 result jsonb;
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('PENDING_PAYMENT','CONFIRMED','COMPLETED','CANCELLED','EXPIRED') THEN
   RAISE EXCEPTION 'invalid status filter' USING ERRCODE='22023';
 END IF;
 SELECT display_name INTO name FROM iam.users WHERE id = p_user;
 IF name IS NULL OR iam.is_admin_user(p_user) THEN RETURN NULL; END IF;
 WITH m AS (
   SELECT x.* FROM operations.admin_booking_base(NULL) x WHERE x.user_id = p_user AND (p_status IS NULL OR x.status = p_status)
 ), page AS (
   SELECT m.*, row_number() OVER (ORDER BY lower(m.period) DESC, m.created_at DESC, m.id) AS n FROM m ORDER BY n LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object('customer', jsonb_build_object('id', p_user, 'displayName', name),
   'total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.admin_booking_json(p) ORDER BY p.n) FROM page p), '[]'::jsonb)) INTO result;
 RETURN result;
END $$;

-- ADM-016. One customer's payments and refunds. Needs finance:view; audited.
CREATE FUNCTION operations.admin_customer_transactions(p_user uuid, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('finance:view');
 lim int := least(greatest(COALESCE(p_limit, 25), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 name text;
 result jsonb;
BEGIN
 SELECT display_name INTO name FROM iam.users WHERE id = p_user;
 IF name IS NULL OR iam.is_admin_user(p_user) THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, 'admin.customer_transactions_viewed', 'iam.users', p_user, '{}'::jsonb);
 WITH tx AS (
   SELECT 'PAYMENT'::text AS kind, o.id, b.id AS booking_id, o.amount_minor, o.status, o.provider_order_id AS reference,
          b.created_at AS at
   FROM finance.payment_orders o JOIN reservation.bookings b ON b.id = o.booking_id
   WHERE b.user_id = p_user
   UNION ALL
   SELECT 'REFUND', rf.id, po.booking_id, rf.amount_minor,
          COALESCE((SELECT e.status FROM finance.refund_events e WHERE e.refund_id = rf.id ORDER BY e.occurred_at DESC LIMIT 1), 'REQUESTED'),
          (SELECT e.provider_event_id FROM finance.refund_events e WHERE e.refund_id = rf.id ORDER BY e.occurred_at DESC LIMIT 1),
          COALESCE((SELECT max(e.occurred_at) FROM finance.refund_events e WHERE e.refund_id = rf.id),
                   (SELECT max(c.requested_at) FROM reservation.cancellations c WHERE c.booking_id = po.booking_id))
   FROM finance.refunds rf
   JOIN finance.payment_allocations pa ON pa.payment_id = rf.payment_id
   JOIN finance.payment_orders po ON po.id = pa.order_id
   JOIN reservation.bookings b ON b.id = po.booking_id
   WHERE b.user_id = p_user
 ), page AS (
   SELECT * FROM tx ORDER BY at DESC NULLS LAST, id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object('customer', jsonb_build_object('id', p_user, 'displayName', name),
   'totals', jsonb_build_object(
      'paidMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM tx WHERE kind = 'PAYMENT' AND status = 'CAPTURED'),
      'refundedMinor', (SELECT COALESCE(sum(amount_minor), 0) FROM tx WHERE kind = 'REFUND')),
   'total', (SELECT count(*) FROM tx), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', kind, 'id', id, 'bookingId', booking_id, 'amountMinor', amount_minor,
       'status', status, 'reference', reference, 'at', operations.admin_ts(at)) ORDER BY at DESC NULLS LAST, id) FROM page), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-018. Account deletion requests. Needs users:manage. Read-only until the deletion
-- pipeline (B7) exists; nothing here deletes or anonymises data.
CREATE FUNCTION operations.admin_deletion_requests(p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('users:manage');
 lim int := least(greatest(COALESCE(p_limit, 25), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('PENDING','IN_PROGRESS','COMPLETED','REJECTED') THEN
   RAISE EXCEPTION 'invalid status filter' USING ERRCODE='22023';
 END IF;
 WITH m AS (
   SELECT pr.*, d.scheduled_at, d.completed_at, d.id AS deletion_id, u.display_name, u.status AS user_status
   FROM compliance.privacy_requests pr
   JOIN iam.users u ON u.id = pr.user_id
   LEFT JOIN compliance.deletion_requests d ON d.request_id = pr.id
   WHERE pr.kind = 'DELETION' AND (p_status IS NULL OR pr.status = p_status)
 ), page AS (
   SELECT * FROM m ORDER BY requested_at DESC, id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'open', (SELECT count(*) FROM m WHERE status IN ('PENDING','IN_PROGRESS')),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
       'id', p.id, 'status', p.status, 'requestedAt', operations.admin_ts(p.requested_at),
       'scheduledAt', operations.admin_ts(p.scheduled_at), 'completedAt', operations.admin_ts(p.completed_at),
       'customer', jsonb_build_object('id', p.user_id, 'displayName', p.display_name, 'status', p.user_status),
       'actions', (SELECT count(*) FROM compliance.deletion_actions x WHERE x.request_id = p.deletion_id))
     ORDER BY p.requested_at DESC, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-019. Customer activity: app sign-ins and sign-outs, booking status changes, privacy
-- requests, and admins viewing the customer. Needs audit:view. p_kind filters one kind.
CREATE FUNCTION operations.admin_customer_activity(p_user uuid, p_kind text, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('audit:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 lim int := least(greatest(COALESCE(p_limit, 50), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF p_kind IS NOT NULL AND p_kind NOT IN ('SIGN_IN','SIGN_OUT','BOOKING','PRIVACY','ADMIN_VIEW') THEN
   RAISE EXCEPTION 'invalid kind' USING ERRCODE='22023';
 END IF;
 WITH ev AS (
   SELECT 'SIGN_IN'::text AS kind, s.user_id, s.created_at AS at,
          'Signed in on ' || COALESCE(initcap(s.platform), 'a device') || COALESCE(' (app ' || s.app_version || ')', '') AS summary,
          NULL::text AS ref_type, NULL::uuid AS ref_id
   FROM iam.sessions s WHERE s.kind = 'MOBILE'
   UNION ALL
   SELECT 'SIGN_OUT', s.user_id, s.revoked_at, 'Session ended on ' || COALESCE(initcap(s.platform), 'a device'), NULL, NULL
   FROM iam.sessions s WHERE s.kind = 'MOBILE' AND s.revoked_at IS NOT NULL
   UNION ALL
   SELECT 'BOOKING', b.user_id, h.changed_at,
          'Booking ' || lower(replace(h.status, '_', ' ')) ||
            CASE WHEN h.actor_id IS NULL THEN ' (system)' WHEN h.actor_id = b.user_id THEN '' ELSE ' (by staff)' END,
          'booking', b.id
   FROM reservation.booking_status_history h JOIN reservation.bookings b ON b.id = h.booking_id
   UNION ALL
   SELECT 'PRIVACY', pr.user_id, pr.requested_at, initcap(pr.kind) || ' request ' || lower(replace(pr.status, '_', ' ')), NULL, NULL
   FROM compliance.privacy_requests pr
   UNION ALL
   SELECT 'ADMIN_VIEW', l.target_id, l.occurred_at,
          CASE l.action WHEN 'admin.customer_viewed' THEN 'Profile viewed by ' ELSE 'Transactions viewed by ' END || COALESCE(au.display_name, 'an admin'),
          NULL, NULL
   FROM operations.audit_logs l LEFT JOIN iam.users au ON au.id = l.actor_id
   WHERE l.action IN ('admin.customer_viewed','admin.customer_transactions_viewed')
 ), m AS (
   SELECT ev.*, u.display_name FROM ev JOIN iam.users u ON u.id = ev.user_id
   WHERE (p_user IS NULL OR ev.user_id = p_user) AND (p_kind IS NULL OR ev.kind = p_kind)
     AND operations.ist_date(ev.at) <@ r AND NOT iam.is_admin_user(ev.user_id)
 ), page AS (
   SELECT * FROM m ORDER BY at DESC, kind LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object('from', lower(r)::text, 'to', (upper(r) - 1)::text,
   'total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', kind, 'at', operations.admin_ts(at), 'summary', summary,
       'customer', jsonb_build_object('id', user_id, 'displayName', display_name),
       'ref', CASE WHEN ref_id IS NULL THEN NULL ELSE jsonb_build_object('type', ref_type, 'id', ref_id) END) ORDER BY at DESC, kind) FROM page), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- 4. Ownership and execute rights.
ALTER FUNCTION operations.admin_range(date,date,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.ist_date(timestamptz) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_booking_analytics(date,date) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_revenue_analytics(date,date) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_pending_actions() OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_customer_bookings(uuid,text,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_customer_transactions(uuid,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_deletion_requests(text,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_customer_activity(uuid,text,date,date,int,int) OWNER TO pitchgo_admin_owner;

REVOKE ALL ON FUNCTION operations.admin_range(date,date,int,int), operations.ist_date(timestamptz),
  operations.admin_booking_analytics(date,date), operations.admin_revenue_analytics(date,date), operations.admin_pending_actions(),
  operations.admin_customer_bookings(uuid,text,int,int), operations.admin_customer_transactions(uuid,int,int),
  operations.admin_deletion_requests(text,int,int), operations.admin_customer_activity(uuid,text,date,date,int,int)
FROM PUBLIC;

DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT EXECUTE ON FUNCTION operations.admin_booking_analytics(date,date), operations.admin_revenue_analytics(date,date),
    operations.admin_pending_actions(), operations.admin_customer_bookings(uuid,text,int,int),
    operations.admin_customer_transactions(uuid,int,int), operations.admin_deletion_requests(text,int,int),
    operations.admin_customer_activity(uuid,text,date,date,int,int) TO pitchgo_app;
 END IF;
END $$;
