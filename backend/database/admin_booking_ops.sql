-- Admin web bookings, remaining phase 6 screens (ADM-047, 048, 049). Read-only.
-- Same model as admin_bookings.sql: SECURITY DEFINER gateways owned by pitchgo_admin_owner, permission
-- checked in the database. No booking is changed here; admins never bypass the booking engine.
-- Customers reschedule themselves (same ground only); owners' staff create manual bookings.

-- 1. Read access for the gateway owner (SELECT only).
GRANT SELECT ON reservation.manual_booking_details, reservation.maintenance_blocks TO pitchgo_admin_owner;
CREATE POLICY admin_access_read ON reservation.manual_booking_details FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.maintenance_blocks FOR SELECT TO pitchgo_admin_owner USING (true);

-- 2. Helpers (owner only).
CREATE FUNCTION operations.admin_page_limit(p_limit int) RETURNS int LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT least(greatest(COALESCE(p_limit, 25), 1), 100)
$$;

CREATE FUNCTION operations.admin_search_pattern(q text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN q IS NULL THEN NULL
             ELSE '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%' END
$$;

-- A session as {startsAt, endsAt, area, ground}.
CREATE FUNCTION operations.admin_session_json(p_org uuid, p_session uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', s.id, 'startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)),
   'area', jsonb_build_object('id', s.area_id, 'name', COALESCE(pa.name, 'Playing area')),
   'ground', jsonb_build_object('id', g.id, 'name', g.name))
 FROM reservation.match_sessions s
 LEFT JOIN venue.playing_areas pa ON pa.organization_id = s.organization_id AND pa.id = s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id
 WHERE s.organization_id = p_org AND s.id = p_session
$$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-047. Reschedules customers made through the booking engine (same ground only), newest slot first.
-- reservation.reschedules records no timestamp, so rows are ordered by the new slot's start.
-- A non-empty search is audited, as on the bookings list.
CREATE FUNCTION operations.admin_reschedules(p_query text, p_limit int, p_offset int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 q text := NULLIF(btrim(COALESCE(p_query, '')), '');
 pattern text;
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := operations.admin_search_pattern(q);
   PERFORM operations.admin_audit(a, 'admin.reschedules_searched', 'reservation.reschedules', NULL, jsonb_build_object('query', q));
 END IF;
 WITH rows AS (
   SELECT r.id AS reschedule_id, r.status AS reschedule_status, r.old_session_id, r.new_session_id,
          ns.period AS new_period, x.*
   FROM reservation.reschedules r
   JOIN reservation.match_sessions ns ON ns.organization_id = r.organization_id AND ns.id = r.new_session_id
   CROSS JOIN LATERAL operations.admin_booking_base(r.booking_id) x
   WHERE pattern IS NULL OR x.id::text = lower(q) OR x.customer_name ILIKE pattern OR x.team_name ILIKE pattern OR x.ground_name ILIKE pattern
 ), page AS (
   SELECT * FROM rows ORDER BY lower(new_period) DESC, reschedule_id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
       'id', p.reschedule_id, 'status', p.reschedule_status,
       'booking', jsonb_build_object('id', p.id, 'status', p.status, 'teamName', p.team_name, 'totalMinor', p.total_minor,
                                     'customer', jsonb_build_object('id', p.user_id, 'displayName', p.customer_name)),
       'from', operations.admin_session_json(p.organization_id, p.old_session_id),
       'to', operations.admin_session_json(p.organization_id, p.new_session_id))
     ORDER BY lower(p.new_period) DESC, p.reschedule_id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-048. Bookings an owner's staff entered for walk-in or phone customers (reservation.manual_hold).
-- Read-only: manual bookings are created by ground staff, not by platform admins.
CREATE FUNCTION operations.admin_manual_bookings(p_query text, p_limit int, p_offset int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 q text := NULLIF(btrim(COALESCE(p_query, '')), '');
 pattern text;
 lim int := operations.admin_page_limit(p_limit);
 off int := greatest(COALESCE(p_offset, 0), 0);
 result jsonb;
BEGIN
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := operations.admin_search_pattern(q);
   PERFORM operations.admin_audit(a, 'admin.manual_bookings_searched', 'reservation.manual_booking_details', NULL, jsonb_build_object('query', q));
 END IF;
 WITH rows AS (
   SELECT m.customer_label, m.staff_id, su.display_name AS staff_name, x.*
   FROM reservation.manual_booking_details m
   LEFT JOIN iam.users su ON su.id = m.staff_id
   CROSS JOIN LATERAL operations.admin_booking_base(m.booking_id) x
   WHERE pattern IS NULL OR m.customer_label ILIKE pattern OR x.ground_name ILIKE pattern OR x.team_name ILIKE pattern
 ), page AS (
   SELECT * FROM rows ORDER BY lower(period) DESC, created_at DESC, id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.admin_booking_json(p) || jsonb_build_object(
       'customerLabel', p.customer_label,
       'staff', jsonb_build_object('id', p.staff_id, 'displayName', COALESCE(p.staff_name, 'Ground staff')))
     ORDER BY lower(p.period) DESC, p.created_at DESC, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-049. Integrity checks over live inventory. Each check lists up to 50 bookings.
-- Live = PENDING_PAYMENT or CONFIRMED. Upcoming = the match has not ended.
-- Each check is one query; operations.admin_conflict_check builds the {code, severity, ...} entry.
CREATE FUNCTION operations.admin_conflict_check(p_code text, p_severity text, p_title text, p_help text, p_count bigint, p_items jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('code', p_code, 'severity', p_severity, 'title', p_title, 'help', p_help,
                           'count', p_count, 'items', COALESCE(p_items, '[]'::jsonb))
$$;

CREATE FUNCTION operations.admin_booking_conflicts()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('bookings:view');
 now_ts timestamptz := clock_timestamp();
 checks jsonb := '[]'::jsonb;
 n bigint;
 items jsonb;
BEGIN
 -- 1. Upcoming live booking overlapping an unreleased closure on any of its session's resources.
 WITH found AS (
   SELECT x.*, w.why FROM operations.admin_booking_base(NULL) x
   JOIN reservation.match_sessions s ON s.organization_id = x.organization_id AND s.id = x.session_id
   CROSS JOIN LATERAL (SELECT string_agg(DISTINCT mb.reason, '; ') AS why FROM reservation.maintenance_blocks mb
                       WHERE mb.organization_id = s.organization_id AND mb.released_at IS NULL
                         AND mb.resource_id = ANY (s.resource_ids) AND mb.period && s.period) w
   WHERE x.status IN ('PENDING_PAYMENT','CONFIRMED') AND upper(x.period) > now_ts AND w.why IS NOT NULL
 )
 SELECT (SELECT count(*) FROM found),
        (SELECT jsonb_agg(operations.admin_booking_json(f) || jsonb_build_object('detail', f.why) ORDER BY lower(f.period))
         FROM (SELECT * FROM found ORDER BY lower(period) LIMIT 50) f) INTO n, items;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('CLOSURE_OVERLAP', 'HIGH', 'Booking overlaps an active closure',
   'The ground or area was closed after this booking was made. Contact the customer or release the closure.', n, items));

 -- 2. Upcoming live booking on an inactive ground or session.
 WITH found AS (
   SELECT x.*, CASE WHEN NOT COALESCE(g.active, true) THEN 'Ground is inactive' ELSE 'Session is inactive' END AS why
   FROM operations.admin_booking_base(NULL) x
   JOIN reservation.match_sessions s ON s.organization_id = x.organization_id AND s.id = x.session_id
   LEFT JOIN venue.grounds g ON g.organization_id = x.organization_id AND g.id = x.ground_id
   WHERE x.status IN ('PENDING_PAYMENT','CONFIRMED') AND upper(x.period) > now_ts AND (NOT COALESCE(g.active, true) OR NOT s.active)
 )
 SELECT (SELECT count(*) FROM found),
        (SELECT jsonb_agg(operations.admin_booking_json(f) || jsonb_build_object('detail', f.why) ORDER BY lower(f.period))
         FROM (SELECT * FROM found ORDER BY lower(period) LIMIT 50) f) INTO n, items;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('INACTIVE_GROUND', 'HIGH', 'Upcoming booking on an inactive ground',
   'Customers can still turn up for these. Reactivate the ground or contact the customer.', n, items));

 -- 3. Upcoming confirmed booking that holds no side.
 WITH found AS (
   SELECT x.* FROM operations.admin_booking_base(NULL) x
   WHERE x.status = 'CONFIRMED' AND upper(x.period) > now_ts
     AND NOT EXISTS (SELECT 1 FROM reservation.participation_rights r WHERE r.organization_id = x.organization_id AND r.booking_id = x.id)
 )
 SELECT (SELECT count(*) FROM found),
        (SELECT jsonb_agg(operations.admin_booking_json(f) ORDER BY lower(f.period))
         FROM (SELECT * FROM found ORDER BY lower(period) LIMIT 50) f) INTO n, items;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('RIGHTS_MISSING', 'HIGH', 'Confirmed booking holds no side',
   'The slot is not reserved for this booking, so someone else could book it. Escalate to engineering.', n, items));

 -- 4. Cancelled or expired booking that still holds a side of an upcoming session.
 WITH found AS (
   SELECT x.*, w.sides FROM operations.admin_booking_base(NULL) x
   CROSS JOIN LATERAL (SELECT string_agg(r.side, ', ' ORDER BY r.side) AS sides FROM reservation.participation_rights r
                       WHERE r.organization_id = x.organization_id AND r.booking_id = x.id) w
   WHERE x.status IN ('CANCELLED','EXPIRED') AND upper(x.period) > now_ts AND w.sides IS NOT NULL
 )
 SELECT (SELECT count(*) FROM found),
        (SELECT jsonb_agg(operations.admin_booking_json(f) || jsonb_build_object('detail', 'Holds side ' || f.sides) ORDER BY lower(f.period))
         FROM (SELECT * FROM found ORDER BY lower(period) LIMIT 50) f) INTO n, items;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('RIGHTS_STALE', 'MEDIUM', 'Ended booking still blocks the slot',
   'A cancelled or expired booking still holds a side, so customers cannot book it. Escalate to engineering.', n, items));

 -- 5. Unpaid booking whose match has already started.
 WITH found AS (
   SELECT x.* FROM operations.admin_booking_base(NULL) x WHERE x.status = 'PENDING_PAYMENT' AND lower(x.period) <= now_ts
 )
 SELECT (SELECT count(*) FROM found),
        (SELECT jsonb_agg(operations.admin_booking_json(f) ORDER BY lower(f.period) DESC)
         FROM (SELECT * FROM found ORDER BY lower(period) DESC LIMIT 50) f) INTO n, items;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('UNPAID_PAST_START', 'MEDIUM', 'Unpaid booking whose match has started',
   'Payment never completed and the hold was not swept. These expire when the hold sweeper runs.', n, items));

 -- 6. Active holds past expiry (listed on ADM-046).
 SELECT count(*) INTO n FROM reservation.holds h WHERE h.status = 'ACTIVE' AND h.expires_at <= now_ts;
 checks := checks || jsonb_build_array(operations.admin_conflict_check('LAPSED_HOLDS', 'LOW', 'Holds past expiry, not yet swept',
   'Listed on Expired booking holds (ADM-046). They release when the sweeper runs.', n, NULL));

 RETURN jsonb_build_object('checkedAt', operations.admin_ts(now_ts), 'checks', checks);
END $$;

-- 4. Ownership and execute rights.
ALTER FUNCTION operations.admin_page_limit(int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_search_pattern(text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_session_json(uuid, uuid) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_reschedules(text, int, int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_manual_bookings(text, int, int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_conflict_check(text, text, text, text, bigint, jsonb) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_booking_conflicts() OWNER TO pitchgo_admin_owner;
REVOKE ALL ON FUNCTION operations.admin_page_limit(int), operations.admin_search_pattern(text),
  operations.admin_session_json(uuid, uuid), operations.admin_reschedules(text, int, int),
  operations.admin_manual_bookings(text, int, int), operations.admin_booking_conflicts(),
  operations.admin_conflict_check(text, text, text, text, bigint, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operations.admin_reschedules(text, int, int), operations.admin_manual_bookings(text, int, int),
  operations.admin_booking_conflicts() TO pitchgo_app;
