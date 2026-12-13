-- Admin web phase 11, reports (ADM-090 to ADM-098). Read-only reports computed from existing data, plus
-- an export log: exporting returns the same data for a CSV download and records an operations.report_jobs
-- row with an audit entry. No file is stored (file storage is not built).
-- Reports need reports:view. Money columns need finance:view as well; without it they are left out.
-- Dates are India dates. Bookings are dated by creation, except occupancy, which uses the match date.

-- 1. Access.
GRANT SELECT ON venue.operating_hours TO pitchgo_admin_owner;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='venue' AND tablename='operating_hours' AND policyname='admin_reports_read') THEN
   CREATE POLICY admin_reports_read ON venue.operating_hours FOR SELECT TO pitchgo_admin_owner USING (true);
 END IF;
END $$;

-- The export log is written by pitchgo_platform_owner (0030), never by pitchgo_admin_owner.
GRANT SELECT, INSERT ON operations.report_jobs TO pitchgo_platform_owner;
GRANT SELECT ON operations.report_jobs TO pitchgo_admin_owner;
CREATE POLICY platform_owner_reports ON operations.report_jobs FOR ALL TO pitchgo_platform_owner USING (true) WITH CHECK (true);
CREATE POLICY admin_reports_read ON operations.report_jobs FOR SELECT TO pitchgo_admin_owner USING (true);

-- 2. Helpers (owner only).

-- Report rows are generic: {columns:[{key,label,type}], rows:[{...}]}. type: text | count | money | percent | hours.
CREATE FUNCTION operations.admin_rpt_col(k text, l text, t text) RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('key', k, 'label', l, 'type', t)
$$;

-- Bookings with ground, owner and city, created in the range. Money is the booking total.
CREATE FUNCTION operations.admin_rpt_bookings_in(r daterange)
RETURNS TABLE(id uuid, organization_id uuid, status text, total_minor bigint, created_at timestamptz, user_id uuid,
              period tstzrange, match_format text, ground_id uuid, ground_name text, owner_name text, city text, created_on date)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT x.id, x.organization_id, x.status, x.total_minor, x.created_at, x.user_id, x.period, x.match_format, x.ground_id,
        x.ground_name, o.name, x.city, (x.created_at AT TIME ZONE 'Asia/Kolkata')::date
 FROM operations.admin_booking_base(NULL) x
 LEFT JOIN organization.organizations o ON o.id = x.organization_id
 WHERE (x.created_at AT TIME ZONE 'Asia/Kolkata')::date <@ r
$$;

-- Captured minus refunded per booking (payments allocated to its orders).
CREATE FUNCTION operations.admin_rpt_net(p_booking uuid) RETURNS bigint LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE(sum(p.captured_minor - p.refunded_minor), 0)::bigint
 FROM finance.payment_orders o JOIN finance.payment_allocations al ON al.order_id = o.id JOIN finance.payments p ON p.id = al.payment_id
 WHERE o.booking_id = p_booking
$$;

-- Builds one report. No permission check of its own: callers check first. SECURITY DEFINER so the export
-- (run as pitchgo_platform_owner) reads as pitchgo_admin_owner; only the two gateways may execute it.
CREATE FUNCTION operations.admin_report_data(p_kind text, r daterange, money boolean) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 cols jsonb;
 rows jsonb;
 chart jsonb;
 basis text := 'Bookings created in the period.';
BEGIN
 IF p_kind = 'BOOKINGS' THEN
   cols := jsonb_build_array(operations.admin_rpt_col('date', 'Day', 'text'), operations.admin_rpt_col('total', 'Bookings', 'count'),
     operations.admin_rpt_col('confirmed', 'Confirmed or completed', 'count'), operations.admin_rpt_col('cancelled', 'Cancelled', 'count'),
     operations.admin_rpt_col('expired', 'Expired', 'count'), operations.admin_rpt_col('pending', 'Awaiting payment', 'count'));
   WITH b AS (SELECT * FROM operations.admin_rpt_bookings_in(r)),
   d AS (SELECT g::date AS day FROM generate_series(lower(r), upper(r) - 1, interval '1 day') g)
   SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
       'total', (SELECT count(*) FROM b WHERE b.created_on = d.day),
       'confirmed', (SELECT count(*) FROM b WHERE b.created_on = d.day AND b.status IN ('CONFIRMED','COMPLETED')),
       'cancelled', (SELECT count(*) FROM b WHERE b.created_on = d.day AND b.status = 'CANCELLED'),
       'expired', (SELECT count(*) FROM b WHERE b.created_on = d.day AND b.status = 'EXPIRED'),
       'pending', (SELECT count(*) FROM b WHERE b.created_on = d.day AND b.status = 'PENDING_PAYMENT')) ORDER BY d.day)
   INTO rows FROM d;
   chart := jsonb_build_object('label', 'Bookings per day', 'valueKey', 'total', 'labelKey', 'date', 'type', 'count');

 ELSIF p_kind = 'REVENUE' THEN
   cols := jsonb_build_array(operations.admin_rpt_col('date', 'Day', 'text'), operations.admin_rpt_col('paid', 'Paid bookings', 'count'),
     operations.admin_rpt_col('capturedMinor', 'Captured', 'money'), operations.admin_rpt_col('refundedMinor', 'Refunded', 'money'),
     operations.admin_rpt_col('netMinor', 'Net', 'money'));
   WITH o AS (SELECT x.*, (x.created_at AT TIME ZONE 'Asia/Kolkata')::date AS day FROM operations.admin_fin_order_base(NULL) x
              WHERE (x.created_at AT TIME ZONE 'Asia/Kolkata')::date <@ r),
   d AS (SELECT g::date AS day FROM generate_series(lower(r), upper(r) - 1, interval '1 day') g)
   SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
       'paid', (SELECT count(*) FROM o WHERE o.day = d.day AND o.kind = 'PAID'),
       'capturedMinor', (SELECT COALESCE(sum(captured_minor), 0) FROM o WHERE o.day = d.day),
       'refundedMinor', (SELECT COALESCE(sum(refunded_minor), 0) FROM o WHERE o.day = d.day),
       'netMinor', (SELECT COALESCE(sum(captured_minor - refunded_minor), 0) FROM o WHERE o.day = d.day)) ORDER BY d.day)
   INTO rows FROM d;
   chart := jsonb_build_object('label', 'Net revenue per day', 'valueKey', 'netMinor', 'labelKey', 'date', 'type', 'money');
   basis := 'Payment orders for bookings created in the period. Simulated payments in development.';

 ELSIF p_kind IN ('GROUND_PERFORMANCE', 'OWNER_PERFORMANCE', 'CITY') THEN
   cols := jsonb_build_array(
     operations.admin_rpt_col('name', CASE p_kind WHEN 'GROUND_PERFORMANCE' THEN 'Ground' WHEN 'OWNER_PERFORMANCE' THEN 'Owner' ELSE 'City' END, 'text'),
     operations.admin_rpt_col('grounds', 'Grounds', 'count'), operations.admin_rpt_col('bookings', 'Bookings', 'count'),
     operations.admin_rpt_col('confirmed', 'Confirmed or completed', 'count'), operations.admin_rpt_col('cancelRate', 'Cancelled', 'percent'),
     operations.admin_rpt_col('customers', 'Customers', 'count'))
     || CASE WHEN money THEN jsonb_build_array(operations.admin_rpt_col('netMinor', 'Net revenue', 'money')) ELSE '[]'::jsonb END;
   WITH b AS (SELECT x.*, CASE p_kind WHEN 'GROUND_PERFORMANCE' THEN COALESCE(x.ground_name, 'Unknown ground')
                                       WHEN 'OWNER_PERFORMANCE' THEN COALESCE(x.owner_name, 'Unknown owner')
                                       ELSE COALESCE(x.city, 'No city') END AS grp
              FROM operations.admin_rpt_bookings_in(r) x),
   agg AS (
     SELECT grp, count(DISTINCT ground_id) AS grounds, count(*) AS bookings,
            count(*) FILTER (WHERE status IN ('CONFIRMED','COMPLETED')) AS confirmed,
            count(*) FILTER (WHERE status = 'CANCELLED') AS cancelled, count(DISTINCT user_id) AS customers,
            CASE WHEN money THEN sum(operations.admin_rpt_net(id)) END AS net
     FROM b GROUP BY grp)
   SELECT jsonb_agg(jsonb_build_object('name', grp, 'grounds', grounds, 'bookings', bookings, 'confirmed', confirmed,
       'cancelRate', CASE WHEN bookings = 0 THEN 0 ELSE round(100.0 * cancelled / bookings, 1) END, 'customers', customers)
       || CASE WHEN money THEN jsonb_build_object('netMinor', COALESCE(net, 0)) ELSE '{}'::jsonb END
       ORDER BY bookings DESC, grp)
   INTO rows FROM agg;
   chart := jsonb_build_object('label', 'Bookings', 'valueKey', 'bookings', 'labelKey', 'name', 'type', 'count', 'bar', true);

 ELSIF p_kind = 'CUSTOMER_ACQUISITION' THEN
   cols := jsonb_build_array(operations.admin_rpt_col('date', 'Day', 'text'), operations.admin_rpt_col('signups', 'New customers', 'count'),
     operations.admin_rpt_col('firstBookings', 'First bookings', 'count'), operations.admin_rpt_col('repeatBookings', 'Repeat bookings', 'count'));
   WITH d AS (SELECT g::date AS day FROM generate_series(lower(r), upper(r) - 1, interval '1 day') g),
   firsts AS (SELECT user_id, min(created_at) AS first_at FROM reservation.bookings GROUP BY user_id),
   b AS (SELECT x.*, (x.created_at <= f.first_at) AS is_first FROM operations.admin_rpt_bookings_in(r) x JOIN firsts f ON f.user_id = x.user_id)
   SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
       'signups', (SELECT count(*) FROM iam.users u WHERE (u.created_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
                     AND NOT EXISTS (SELECT 1 FROM iam.user_roles ur WHERE ur.user_id = u.id)),
       'firstBookings', (SELECT count(*) FROM b WHERE b.created_on = d.day AND b.is_first),
       'repeatBookings', (SELECT count(*) FROM b WHERE b.created_on = d.day AND NOT b.is_first)) ORDER BY d.day)
   INTO rows FROM d;
   chart := jsonb_build_object('label', 'New customers per day', 'valueKey', 'signups', 'labelKey', 'date', 'type', 'count');
   basis := 'Customers who signed up in the period (admin accounts excluded), and bookings created in the period split by whether it was the customer''s first.';

 ELSIF p_kind = 'OCCUPANCY' THEN
   cols := jsonb_build_array(operations.admin_rpt_col('name', 'Ground', 'text'), operations.admin_rpt_col('openHours', 'Open hours', 'hours'),
     operations.admin_rpt_col('bookedHours', 'Booked hours', 'hours'), operations.admin_rpt_col('occupancy', 'Occupancy', 'percent'),
     operations.admin_rpt_col('bookings', 'Bookings', 'count'));
   WITH d AS (SELECT g::date AS day FROM generate_series(lower(r), upper(r) - 1, interval '1 day') g),
   open_h AS (
     SELECT pa.ground_id, sum(extract(epoch FROM (h.closes_at - h.opens_at)) / 3600.0) AS hours
     FROM d JOIN venue.operating_hours h ON h.weekday = extract(dow FROM d.day)
     JOIN venue.playing_areas pa ON pa.organization_id = h.organization_id AND pa.id = h.area_id
     GROUP BY pa.ground_id),
   booked AS (
     SELECT x.ground_id, max(x.ground_name) AS name, count(*) AS bookings,
            sum(extract(epoch FROM (upper(x.period) - lower(x.period))) / 3600.0) AS hours
     FROM operations.admin_booking_base(NULL) x
     WHERE x.status IN ('CONFIRMED','COMPLETED') AND (lower(x.period) AT TIME ZONE 'Asia/Kolkata')::date <@ r
     GROUP BY x.ground_id)
   SELECT jsonb_agg(jsonb_build_object('name', COALESCE(bk.name, g.name), 'openHours', round(COALESCE(oh.hours, 0)::numeric, 1),
       'bookedHours', round(COALESCE(bk.hours, 0)::numeric, 1), 'bookings', COALESCE(bk.bookings, 0),
       'occupancy', CASE WHEN COALESCE(oh.hours, 0) = 0 THEN 0 ELSE round((100.0 * COALESCE(bk.hours, 0) / oh.hours)::numeric, 1) END)
       ORDER BY COALESCE(bk.hours, 0) DESC, g.name)
   INTO rows
   FROM venue.grounds g
   LEFT JOIN open_h oh ON oh.ground_id = g.id
   LEFT JOIN booked bk ON bk.ground_id = g.id
   WHERE g.active AND (bk.ground_id IS NOT NULL OR oh.ground_id IS NOT NULL);
   chart := jsonb_build_object('label', 'Occupancy', 'valueKey', 'occupancy', 'labelKey', 'name', 'type', 'percent', 'bar', true);
   basis := 'Confirmed and completed bookings whose match falls in the period, against each active ground''s operating hours across all its areas.';

 ELSIF p_kind = 'CANCELLATIONS' THEN
   cols := jsonb_build_array(operations.admin_rpt_col('reason', 'Reason', 'text'), operations.admin_rpt_col('cancellations', 'Cancellations', 'count'),
     operations.admin_rpt_col('share', 'Share', 'percent'))
     || CASE WHEN money THEN jsonb_build_array(operations.admin_rpt_col('refundMinor', 'Refunded', 'money'), operations.admin_rpt_col('averageRefundMinor', 'Average refund', 'money')) ELSE '[]'::jsonb END;
   WITH c AS (
     SELECT COALESCE(cr.description, 'No reason given') AS reason, c.refund_minor
     FROM reservation.cancellations c LEFT JOIN master.cancellation_reasons cr ON cr.id = c.reason_id
     WHERE (c.requested_at AT TIME ZONE 'Asia/Kolkata')::date <@ r),
   agg AS (SELECT reason, count(*) AS n, sum(refund_minor) AS refund FROM c GROUP BY reason),
   tot AS (SELECT GREATEST(count(*), 1) AS n FROM c)
   SELECT jsonb_agg(jsonb_build_object('reason', agg.reason, 'cancellations', agg.n, 'share', round(100.0 * agg.n / tot.n, 1))
       || CASE WHEN money THEN jsonb_build_object('refundMinor', agg.refund, 'averageRefundMinor', round(agg.refund::numeric / agg.n)) ELSE '{}'::jsonb END
       ORDER BY agg.n DESC, agg.reason)
   INTO rows FROM agg, tot;
   chart := jsonb_build_object('label', 'Cancellations by reason', 'valueKey', 'cancellations', 'labelKey', 'reason', 'type', 'count', 'bar', true);
   basis := 'Cancellations requested in the period.';
 ELSE
   RAISE EXCEPTION 'unknown report' USING ERRCODE='22023';
 END IF;
 RETURN jsonb_build_object('kind', p_kind, 'from', lower(r)::text, 'to', (upper(r) - 1)::text, 'basis', basis,
   'moneyShown', money, 'columns', cols, 'rows', COALESCE(rows, '[]'::jsonb), 'chart', chart);
END $$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-090 to ADM-097. REVENUE needs finance:view; other reports drop money columns without it.
CREATE FUNCTION operations.admin_report(p_kind text, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('reports:view');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 money boolean := iam.admin_can(a, 'finance:view');
BEGIN
 IF p_kind = 'REVENUE' AND NOT money THEN RAISE EXCEPTION 'permission denied: finance:view' USING ERRCODE='42501'; END IF;
 RETURN operations.admin_report_data(p_kind, r, money);
END $$;

-- ADM-098. Export history: who exported which report and when (time from the audit entry).
CREATE FUNCTION operations.admin_report_exports(p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('reports:view');
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 WITH m AS (
   SELECT j.*, u.display_name, al.occurred_at, al.details
   FROM operations.report_jobs j
   LEFT JOIN iam.users u ON u.id = j.requested_by
   LEFT JOIN LATERAL (SELECT l.occurred_at, l.details FROM operations.audit_logs l
                      WHERE l.action = 'admin.report_exported' AND l.target_id = j.id ORDER BY l.occurred_at LIMIT 1) al ON true
 ), page AS (SELECT * FROM m ORDER BY occurred_at DESC NULLS LAST, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM m), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'report', p.report_type, 'status', p.status,
       'requestedBy', jsonb_build_object('id', p.requested_by, 'displayName', p.display_name),
       'exportedAt', operations.admin_ts(p.occurred_at), 'from', p.details->>'from', 'to', p.details->>'to',
       'rows', (p.details->>'rows')::int) ORDER BY p.occurred_at DESC NULLS LAST, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- Export: reports:export (plus finance:view for REVENUE). Records the job and returns the data.
CREATE FUNCTION operations.platform_report_export(p_kind text, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('reports:export');
 r daterange := operations.admin_range(p_from, p_to, 30, 366);
 money boolean := iam.admin_can(a, 'finance:view');
 data jsonb;
 job uuid := gen_random_uuid();
BEGIN
 IF NOT iam.admin_can(a, 'reports:view') THEN RAISE EXCEPTION 'permission denied: reports:view' USING ERRCODE='42501'; END IF;
 IF p_kind = 'REVENUE' AND NOT money THEN RAISE EXCEPTION 'permission denied: finance:view' USING ERRCODE='42501'; END IF;
 data := operations.admin_report_data(p_kind, r, money);
 INSERT INTO operations.report_jobs(id, requested_by, report_type, status, file_id) VALUES (job, a, p_kind, 'COMPLETED', NULL);
 PERFORM operations.admin_audit(a, 'admin.report_exported', 'operations.report_jobs', job,
   jsonb_build_object('report', p_kind, 'from', data->>'from', 'to', data->>'to', 'rows', jsonb_array_length(data->'rows'), 'moneyShown', money));
 RETURN data || jsonb_build_object('exportId', job);
END $$;

-- 4. Ownership and execute rights.
ALTER FUNCTION operations.admin_rpt_col(text, text, text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_rpt_bookings_in(daterange) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_rpt_net(uuid) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_report_data(text, daterange, boolean) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_report(text, date, date) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_report_exports(int, int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.platform_report_export(text, date, date) OWNER TO pitchgo_platform_owner;
REVOKE ALL ON FUNCTION operations.admin_rpt_col(text, text, text), operations.admin_rpt_bookings_in(daterange), operations.admin_rpt_net(uuid),
  operations.admin_report_data(text, daterange, boolean), operations.admin_report(text, date, date), operations.admin_report_exports(int, int),
  operations.platform_report_export(text, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operations.admin_report_data(text, daterange, boolean), operations.admin_range(date, date, int, int)
  TO pitchgo_platform_owner;
GRANT EXECUTE ON FUNCTION operations.admin_report(text, date, date), operations.admin_report_exports(int, int),
  operations.platform_report_export(text, date, date) TO pitchgo_app;
