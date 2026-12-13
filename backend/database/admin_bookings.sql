-- Admin web bookings, read-only (roadmap stage 5, slice 5.2): ADM-041 to ADM-046 and ADM-050.
-- Same model as admin_access.sql: SECURITY DEFINER gateways owned by pitchgo_admin_owner,
-- permission checked in the database, read-only, no new tables or columns.
-- Bookings are never changed here. Admin booking changes (slice 5.9) will go through the booking
-- engine's gateways.

-- 1. More read access for the gateway owner.
GRANT USAGE ON SCHEMA master TO pitchgo_admin_owner;
GRANT SELECT ON reservation.holds, reservation.quotes, reservation.quote_lines, reservation.quote_teams,
  reservation.cancellations, reservation.reschedules, reservation.booking_price_snapshots,
  reservation.participation_rights, reservation.resource_allocations, reservation.booking_status_history,
  finance.payment_attempts, finance.refund_events, master.cancellation_reasons, master.cities,
  venue.ground_addresses TO pitchgo_admin_owner;

CREATE POLICY admin_access_read ON reservation.holds FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.quotes FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.quote_lines FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.quote_teams FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.cancellations FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.reschedules FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.booking_price_snapshots FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.participation_rights FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.resource_allocations FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.booking_status_history FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.payment_attempts FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.refund_events FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON master.cancellation_reasons FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON master.cities FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON venue.ground_addresses FOR SELECT TO pitchgo_admin_owner USING (true);

-- 2. Helpers (owner only).
CREATE FUNCTION operations.admin_ts(t timestamptz) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT to_char(t AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')
$$;

-- One row per booking with everything a list or detail view shows. p_id narrows to one booking.
-- Side: TEAM_A, TEAM_B or FULL. What the customer booked (quote), else what it still holds.
CREATE FUNCTION operations.admin_booking_base(p_id uuid)
RETURNS TABLE(id uuid, organization_id uuid, status text, total_minor bigint, created_at timestamptz,
              user_id uuid, customer_name text, quote_id uuid, session_id uuid, period tstzrange,
              ball_type text, match_format text, area_id uuid, area_name text, ground_id uuid,
              ground_name text, city text, side text, team_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT b.id, b.organization_id, b.status, b.total_minor, b.created_at,
        b.user_id, u.display_name, b.quote_id, b.session_id, s.period,
        s.ball_type, s.match_format, s.area_id, COALESCE(pa.name, 'Playing area'), g.id,
        g.name, c.name,
        COALESCE(NULLIF(q.side, ''),
          (SELECT CASE WHEN count(DISTINCT r.side) = 2 THEN 'FULL' ELSE 'TEAM_' || min(r.side) END
           FROM reservation.participation_rights r WHERE r.booking_id = b.id HAVING count(*) > 0)),
        t.team_name
 FROM reservation.bookings b
 JOIN iam.users u ON u.id = b.user_id
 JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 LEFT JOIN venue.playing_areas pa ON pa.organization_id = s.organization_id AND pa.id = s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id
 LEFT JOIN LATERAL (SELECT ci.name FROM venue.ground_addresses ga JOIN master.cities ci ON ci.id = ga.city_id
                    WHERE ga.ground_id = g.id LIMIT 1) c ON true
 LEFT JOIN reservation.quotes q ON q.organization_id = b.organization_id AND q.id = b.quote_id
 LEFT JOIN reservation.quote_teams t ON t.organization_id = b.organization_id AND t.quote_id = b.quote_id
 WHERE p_id IS NULL OR b.id = p_id
$$;

CREATE FUNCTION operations.admin_booking_json(r record) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
BEGIN
 RETURN jsonb_build_object(
   'id', r.id, 'status', r.status, 'totalMinor', r.total_minor, 'createdAt', operations.admin_ts(r.created_at),
   'customer', jsonb_build_object('id', r.user_id, 'displayName', r.customer_name),
   'startsAt', operations.admin_ts(lower(r.period)), 'endsAt', operations.admin_ts(upper(r.period)),
   'matchEnded', upper(r.period) <= clock_timestamp(),
   'ground', jsonb_build_object('id', r.ground_id, 'name', r.ground_name, 'city', r.city),
   'area', jsonb_build_object('id', r.area_id, 'name', r.area_name),
   'side', r.side, 'teamName', r.team_name, 'ballType', r.ball_type, 'format', r.match_format);
END $$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-041/043/044/045. p_view: ALL | UPCOMING | COMPLETED | CANCELLED.
-- COMPLETED also lists CONFIRMED bookings whose match has ended: the completion job (B6) is not
-- built yet, so nothing is moved to COMPLETED today. Those rows carry matchEnded=true.
-- p_from / p_to filter on the match start date in India time. A non-empty search is audited.
CREATE FUNCTION operations.admin_bookings(p_view text, p_query text, p_status text, p_from date, p_to date, p_limit int, p_offset int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 v text := COALESCE(p_view, 'ALL');
 q text := NULLIF(btrim(COALESCE(p_query, '')), '');
 pattern text;
 lim int := least(greatest(COALESCE(p_limit, 25), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 now_ts timestamptz := clock_timestamp();
 result jsonb;
BEGIN
 IF v NOT IN ('ALL','UPCOMING','COMPLETED','CANCELLED') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 IF p_status IS NOT NULL AND p_status NOT IN ('PENDING_PAYMENT','CONFIRMED','COMPLETED','CANCELLED','EXPIRED') THEN
   RAISE EXCEPTION 'invalid status filter' USING ERRCODE='22023';
 END IF;
 IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
   PERFORM operations.admin_audit(a, 'admin.bookings_searched', 'reservation.bookings', NULL,
     jsonb_build_object('query', q, 'view', v, 'status', p_status));
 END IF;
 WITH matches AS (
   SELECT x.* FROM operations.admin_booking_base(NULL) x
   WHERE (p_status IS NULL OR x.status = p_status)
     AND (v = 'ALL'
       OR (v = 'UPCOMING' AND x.status = 'CONFIRMED' AND lower(x.period) > now_ts)
       OR (v = 'COMPLETED' AND (x.status = 'COMPLETED' OR (x.status = 'CONFIRMED' AND upper(x.period) <= now_ts)))
       OR (v = 'CANCELLED' AND x.status = 'CANCELLED'))
     AND (p_from IS NULL OR (lower(x.period) AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
     AND (p_to IS NULL OR (lower(x.period) AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
     AND (pattern IS NULL OR x.id::text = lower(q) OR x.customer_name ILIKE pattern OR x.team_name ILIKE pattern OR x.ground_name ILIKE pattern)
 ), page AS (
   SELECT m.*, row_number() OVER (ORDER BY
       CASE WHEN v = 'UPCOMING' THEN lower(m.period) END ASC,
       CASE WHEN v <> 'UPCOMING' THEN lower(m.period) END DESC,
       m.created_at DESC, m.id) AS n
   FROM matches m ORDER BY n LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM matches), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.admin_booking_json(p) ORDER BY p.n) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-042. One booking with its history. Provider references and refund records need finance:view.
-- Customer contacts stay masked here; the customer page (ADM-014) shows them and audits that view.
CREATE FUNCTION operations.admin_booking(p_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 money boolean := iam.admin_can(a, 'finance:view');
 r record;
 u record;
 result jsonb;
BEGIN
 SELECT * INTO r FROM operations.admin_booking_base(p_id);
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT email, phone, status INTO u FROM iam.users WHERE id = r.user_id;
 PERFORM operations.admin_audit(a, 'admin.booking_viewed', 'reservation.bookings', p_id, '{}'::jsonb);
 result := operations.admin_booking_json(r) || jsonb_build_object(
   'customer', jsonb_build_object('id', r.user_id, 'displayName', r.customer_name,
      'email', iam.mask_email(u.email), 'phone', iam.mask_phone(u.phone), 'status', u.status),
   'sessionId', r.session_id,
   'hold', (SELECT jsonb_build_object('id', h.id, 'status', h.status, 'expiresAt', operations.admin_ts(h.expires_at))
            FROM reservation.holds h WHERE h.organization_id = r.organization_id AND h.quote_id = r.quote_id LIMIT 1),
   'price', jsonb_build_object(
      'lines', COALESCE((SELECT jsonb_agg(jsonb_build_object('description', l.description, 'amountMinor', l.amount_minor) ORDER BY l.amount_minor DESC, l.description)
                FROM reservation.quote_lines l WHERE l.organization_id = r.organization_id AND l.quote_id = r.quote_id), '[]'::jsonb),
      'snapshot', (SELECT jsonb_build_object('version', ps.version, 'totalMinor', ps.total_minor, 'policyVersion', ps.policy_version,
                     'cancellationPolicy', ps.cancellation_policy)
                   FROM reservation.booking_price_snapshots ps WHERE ps.booking_id = r.id ORDER BY ps.version DESC LIMIT 1)),
   'statusHistory', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'status', h.status, 'changedAt', operations.admin_ts(h.changed_at),
        'actor', CASE WHEN h.actor_id IS NULL THEN 'System' WHEN h.actor_id = r.user_id THEN 'Customer'
                      WHEN iam.is_admin_user(h.actor_id) THEN 'Admin: ' || au.display_name ELSE 'Other user' END)
      ORDER BY h.changed_at, h.id)
      FROM reservation.booking_status_history h LEFT JOIN iam.users au ON au.id = h.actor_id
      WHERE h.booking_id = r.id), '[]'::jsonb),
   'cancellation', (SELECT jsonb_build_object('requestedAt', operations.admin_ts(c.requested_at), 'refundMinor', c.refund_minor,
                      'reason', COALESCE(cr.description, cr.code))
                    FROM reservation.cancellations c LEFT JOIN master.cancellation_reasons cr ON cr.id = c.reason_id
                    WHERE c.booking_id = r.id ORDER BY c.requested_at DESC LIMIT 1),
   'reschedules', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', rs.id, 'status', rs.status,
        'from', (SELECT jsonb_build_object('startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)))
                 FROM reservation.match_sessions s WHERE s.id = rs.old_session_id),
        'to', (SELECT jsonb_build_object('startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)))
               FROM reservation.match_sessions s WHERE s.id = rs.new_session_id)) ORDER BY rs.id)
      FROM reservation.reschedules rs WHERE rs.booking_id = r.id), '[]'::jsonb),
   'payment', (SELECT jsonb_build_object(
        'orders', COALESCE(jsonb_agg(jsonb_build_object(
            'id', o.id, 'status', o.status, 'amountMinor', o.amount_minor,
            'providerOrderId', CASE WHEN money THEN o.provider_order_id END,
            'attempts', (SELECT COALESCE(jsonb_agg(jsonb_build_object('status', pt.status, 'amountMinor', pt.amount_minor,
                            'providerPaymentId', CASE WHEN money THEN pt.provider_payment_id END) ORDER BY pt.id), '[]'::jsonb)
                         FROM finance.payment_attempts pt WHERE pt.order_id = o.id)) ORDER BY o.id), '[]'::jsonb),
        'capturedMinor', (SELECT COALESCE(sum(p.captured_minor), 0) FROM finance.payment_allocations pa JOIN finance.payments p ON p.id = pa.payment_id
                          WHERE pa.order_id IN (SELECT id FROM finance.payment_orders WHERE booking_id = r.id)),
        'refundedMinor', (SELECT COALESCE(sum(p.refunded_minor), 0) FROM finance.payment_allocations pa JOIN finance.payments p ON p.id = pa.payment_id
                          WHERE pa.order_id IN (SELECT id FROM finance.payment_orders WHERE booking_id = r.id)),
        'refunds', CASE WHEN money THEN (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', rf.id, 'amountMinor', rf.amount_minor,
                        'status', (SELECT e.status FROM finance.refund_events e WHERE e.refund_id = rf.id ORDER BY e.occurred_at DESC LIMIT 1),
                        'updatedAt', (SELECT operations.admin_ts(max(e.occurred_at)) FROM finance.refund_events e WHERE e.refund_id = rf.id))
                        ORDER BY rf.id), '[]'::jsonb)
                      FROM finance.refunds rf WHERE rf.payment_id IN (
                        SELECT pa.payment_id FROM finance.payment_allocations pa JOIN finance.payment_orders po ON po.id = pa.order_id WHERE po.booking_id = r.id)) END,
        'financeDetail', money)
      FROM finance.payment_orders o WHERE o.booking_id = r.id));
 RETURN result;
END $$;

-- ADM-046. Holds that ran out before payment. LAPSED = past expiry but not yet swept to EXPIRED
-- (the sweeper, B6, isn't scheduled yet). Newest expiry first.
CREATE FUNCTION operations.admin_expired_holds(p_from date, p_to date, p_limit int, p_offset int)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 lim int := least(greatest(COALESCE(p_limit, 25), 1), 100);
 off int := greatest(COALESCE(p_offset, 0), 0);
 now_ts timestamptz := clock_timestamp();
 result jsonb;
BEGIN
 IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 WITH matches AS (
   SELECT h.*, CASE WHEN h.status = 'ACTIVE' THEN 'LAPSED' ELSE h.status END AS shown_status,
          q.user_id, q.period, q.side, q.total_minor, q.match_format, q.area_id
   FROM reservation.holds h
   JOIN reservation.quotes q ON q.organization_id = h.organization_id AND q.id = h.quote_id
   WHERE (h.status = 'EXPIRED' OR (h.status = 'ACTIVE' AND h.expires_at <= now_ts))
     AND (p_from IS NULL OR (h.expires_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
     AND (p_to IS NULL OR (h.expires_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
 ), page AS (
   SELECT * FROM matches ORDER BY expires_at DESC, id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM matches), 'limit', lim, 'offset', off,
   'lapsed', (SELECT count(*) FROM matches WHERE shown_status = 'LAPSED'),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
       'id', p.id, 'status', p.shown_status, 'expiresAt', operations.admin_ts(p.expires_at),
       'customer', jsonb_build_object('id', p.user_id, 'displayName', u.display_name),
       'ground', jsonb_build_object('id', g.id, 'name', g.name),
       'area', jsonb_build_object('id', p.area_id, 'name', COALESCE(pa.name, 'Playing area')),
       'startsAt', operations.admin_ts(lower(p.period)), 'endsAt', operations.admin_ts(upper(p.period)),
       'side', p.side, 'format', p.match_format, 'totalMinor', p.total_minor,
       'teamName', (SELECT t.team_name FROM reservation.quote_teams t WHERE t.organization_id = p.organization_id AND t.quote_id = p.quote_id),
       'booking', (SELECT jsonb_build_object('id', b.id, 'status', b.status) FROM reservation.bookings b
                   WHERE b.organization_id = p.organization_id AND b.quote_id = p.quote_id LIMIT 1))
     ORDER BY p.expires_at DESC, p.id)
     FROM page p
     JOIN iam.users u ON u.id = p.user_id
     LEFT JOIN venue.playing_areas pa ON pa.organization_id = p.organization_id AND pa.id = p.area_id
     LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-050. The match session behind a booking: who holds Team A and Team B now, and every
-- booking ever made on this session (cancelled and expired ones release their side).
CREATE FUNCTION operations.admin_match_session(p_booking uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 r record;
 s record;
BEGIN
 SELECT * INTO r FROM operations.admin_booking_base(p_booking);
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT * INTO s FROM reservation.match_sessions WHERE organization_id = r.organization_id AND id = r.session_id;
 RETURN jsonb_build_object(
   'id', s.id, 'bookingId', p_booking, 'active', s.active,
   'startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)),
   'ballType', s.ball_type, 'format', s.match_format,
   'ground', jsonb_build_object('id', r.ground_id, 'name', r.ground_name, 'city', r.city),
   'area', jsonb_build_object('id', r.area_id, 'name', r.area_name),
   'resources', jsonb_build_object(
      'required', COALESCE(cardinality(s.resource_ids), 0),
      'allocated', (SELECT count(*) FROM reservation.resource_allocations ra WHERE ra.organization_id = s.organization_id AND ra.session_id = s.id)),
   'sides', (SELECT jsonb_agg(jsonb_build_object('side', 'TEAM_' || sd,
        'holder', (SELECT jsonb_build_object('bookingId', b.id, 'status', b.status, 'customerName', u.display_name,
                     'teamName', (SELECT t.team_name FROM reservation.quote_teams t WHERE t.organization_id = b.organization_id AND t.quote_id = b.quote_id))
                   FROM reservation.participation_rights pr
                   JOIN reservation.bookings b ON b.id = pr.booking_id
                   JOIN iam.users u ON u.id = b.user_id
                   WHERE pr.organization_id = s.organization_id AND pr.session_id = s.id AND pr.side = sd LIMIT 1))
      ORDER BY sd) FROM unnest(ARRAY['A','B']) sd),
   'bookings', (SELECT COALESCE(jsonb_agg(operations.admin_booking_json(x) ORDER BY x.created_at), '[]'::jsonb)
                FROM operations.admin_booking_base(NULL) x WHERE x.session_id = s.id AND x.organization_id = s.organization_id));
END $$;

-- 4. Ownership and execute rights.
ALTER FUNCTION operations.admin_ts(timestamptz) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_booking_base(uuid) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_booking_json(record) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_bookings(text,text,text,date,date,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_booking(uuid) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_expired_holds(date,date,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_match_session(uuid) OWNER TO pitchgo_admin_owner;

REVOKE ALL ON FUNCTION operations.admin_ts(timestamptz), operations.admin_booking_base(uuid), operations.admin_booking_json(record),
  operations.admin_bookings(text,text,text,date,date,int,int), operations.admin_booking(uuid),
  operations.admin_expired_holds(date,date,int,int), operations.admin_match_session(uuid)
FROM PUBLIC;

DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT EXECUTE ON FUNCTION operations.admin_bookings(text,text,text,date,date,int,int), operations.admin_booking(uuid),
    operations.admin_expired_holds(date,date,int,int), operations.admin_match_session(uuid) TO pitchgo_app;
 END IF;
END $$;
