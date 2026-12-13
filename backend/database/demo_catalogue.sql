-- 0018: demo catalogue seed and customer read gateways for the Postgres booking store.
--
-- Seed: the 60 synthetic grounds produced by app/ground_catalogue.py (5 cities x 12) become
-- real organization/venue rows so the r9 tx_* gateways can quote, hold and confirm them.
--  * One organization per ground: reservation.lock_inventory locks the organization row, so
--    a single shared demo organization would serialize every booking in the system.
--  * Ids are deterministic: md5('pitchgo-demo:<kind>:<demo ground id>')::uuid. The API
--    derives the same ids (app/booking_store.py demo_uuid), so no lookup table is needed.
--  * Price, ball types and formats follow the catalogue rules. Hours are 06:00-23:59 every
--    day: reservation.is_open requires start and end on the same local date, so the
--    simulator's 22:30-24:00 evening slot is not bookable in the database (documented).
--  * Cancellation refunds 100% at any notice, matching the simulator.
--  * Idempotent: ON CONFLICT DO NOTHING everywhere, so a partial manual seed is completed.
--
-- Read gateways: pitchgo_app has no privileges on reservation tables (r3 revoked them).
-- The gateways below return only the bound actor's own bookings, plus anonymous occupancy
-- (which sides of which sessions are taken) needed to render availability.

-- ---------------------------------------------------------------- seed
CREATE TEMP TABLE demo_ground AS
SELECT format('demo-%s-%s', c, i) AS gid, c, i,
       CASE i WHEN 0 THEN 'Demo Turf Ground' WHEN 1 THEN 'Demo Cricket Arena' ELSE 'Demo Ground '||(i+1) END AS name,
       CASE i WHEN 0 THEN 250000 WHEN 1 THEN 180000 ELSE 100000+i*25000 END::bigint AS price,
       CASE i%3 WHEN 0 THEN ARRAY['TENNIS','LEATHER'] WHEN 1 THEN ARRAY['TENNIS'] ELSE ARRAY['LEATHER'] END AS balls
FROM generate_series(0,4) c, generate_series(0,11) i;

CREATE FUNCTION pg_temp.demo_id(kind text, gid text) RETURNS uuid LANGUAGE sql IMMUTABLE
AS $$ SELECT md5('pitchgo-demo:'||kind||':'||gid)::uuid $$;

INSERT INTO organization.organizations(id,name)
SELECT pg_temp.demo_id('org',gid), 'Demo organisation '||gid FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO organization.settings(id,organization_id,timezone,currency)
SELECT pg_temp.demo_id('settings',gid), pg_temp.demo_id('org',gid), 'Asia/Kolkata', 'INR' FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.grounds(organization_id,id,name)
SELECT pg_temp.demo_id('org',gid), pg_temp.demo_id('ground',gid), name FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.playing_areas(organization_id,ground_id,id)
SELECT pg_temp.demo_id('org',gid), pg_temp.demo_id('ground',gid), pg_temp.demo_id('area',gid) FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.inventory_resources(organization_id,ground_id,id)
SELECT pg_temp.demo_id('org',gid), pg_temp.demo_id('ground',gid), pg_temp.demo_id('resource',gid) FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.area_resources(organization_id,ground_id,area_id,resource_id)
SELECT pg_temp.demo_id('org',gid), pg_temp.demo_id('ground',gid), pg_temp.demo_id('area',gid), pg_temp.demo_id('resource',gid)
FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.operating_hours(id,organization_id,area_id,weekday,opens_at,closes_at)
SELECT pg_temp.demo_id('hours-'||d,gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('area',gid), d, '06:00', '23:59'
FROM demo_ground, generate_series(0,6) d ON CONFLICT DO NOTHING;
INSERT INTO venue.area_ball_types(id,organization_id,area_id,ball_type_id)
SELECT pg_temp.demo_id('ball-'||b.code,gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('area',gid), b.id
FROM demo_ground g JOIN master.ball_types b ON b.code=ANY(g.balls) ON CONFLICT DO NOTHING;
INSERT INTO venue.area_match_formats(id,organization_id,area_id,format_id)
SELECT pg_temp.demo_id('format-'||f.code,gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('area',gid), f.id
FROM demo_ground, master.match_formats f WHERE f.code IN ('T10','T20') ON CONFLICT DO NOTHING;
INSERT INTO venue.price_rules(id,organization_id,area_id,amount_minor,starts_at,ends_at,priority)
SELECT pg_temp.demo_id('price',gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('area',gid), price,
       '2020-01-01T00:00:00Z', '2100-01-01T00:00:00Z', 0
FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.booking_policies(id,organization_id,ground_id,version,hold_seconds,effective_at)
SELECT pg_temp.demo_id('policy',gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('ground',gid), 1, 600, '2020-01-01T00:00:00Z'
FROM demo_ground ON CONFLICT DO NOTHING;
INSERT INTO venue.cancellation_rules(id,organization_id,policy_id,notice_minutes,refund_bps)
SELECT pg_temp.demo_id('cancel-0',gid), pg_temp.demo_id('org',gid), pg_temp.demo_id('policy',gid), 0, 10000
FROM demo_ground ON CONFLICT DO NOTHING;

DO $$
DECLARE n integer;
BEGIN
 SELECT count(*) INTO n FROM venue.area_ball_types x JOIN demo_ground g ON x.area_id=md5('pitchgo-demo:area:'||g.gid)::uuid;
 IF n<>80 THEN RAISE EXCEPTION 'demo seed incomplete: % ball mappings (expected 80); master data missing?', n; END IF;
 SELECT count(*) INTO n FROM venue.area_match_formats x JOIN demo_ground g ON x.area_id=md5('pitchgo-demo:area:'||g.gid)::uuid;
 IF n<>120 THEN RAISE EXCEPTION 'demo seed incomplete: % format mappings (expected 120)', n; END IF;
END $$;
DROP FUNCTION pg_temp.demo_id(text,text);
DROP TABLE demo_ground;

-- ---------------------------------------------------------------- team names
-- The customer's team label for a quote. Not money-relevant, so it lives beside the
-- immutable quote instead of altering it.
CREATE TABLE reservation.quote_teams (
  organization_id uuid NOT NULL,
  quote_id uuid NOT NULL,
  team_name text NOT NULL CHECK (length(team_name) BETWEEN 1 AND 80),
  PRIMARY KEY (organization_id, quote_id),
  FOREIGN KEY (organization_id, quote_id) REFERENCES reservation.quotes(organization_id, id)
);
ALTER TABLE reservation.quote_teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.quote_teams FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.quote_teams FROM PUBLIC, pitchgo_app;
GRANT SELECT, INSERT ON reservation.quote_teams TO pitchgo_booking_owner;
CREATE POLICY booking_owner_rw ON reservation.quote_teams FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
-- tx_my_bookings reports which provider payments confirmed a booking (replay detection).
GRANT SELECT ON finance.payment_attempts TO pitchgo_booking_owner;
CREATE POLICY booking_owner_view ON finance.payment_attempts FOR SELECT TO pitchgo_booking_owner USING (true);

-- ---------------------------------------------------------------- gateways
CREATE FUNCTION reservation.tx_quote(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text,team text,
  OUT o_quote uuid, OUT o_total bigint, OUT o_expires timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF team IS NULL OR length(btrim(team)) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'invalid team name' USING ERRCODE='22023'; END IF;
 o_quote:=reservation.issue_quote(o,a,reservation.tx_actor(),p,ball,fmt,side_code);
 INSERT INTO reservation.quote_teams(organization_id,quote_id,team_name) VALUES(o,o_quote,btrim(team));
 SELECT total_minor,expires_at INTO STRICT o_total,o_expires FROM reservation.quotes WHERE organization_id=o AND id=o_quote;
END $$;

-- Accept a quote by id alone (the app only knows the quote id). Replays are idempotent: a
-- quote the actor already turned into a booking returns that booking.
CREATE FUNCTION reservation.tx_hold(q uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor(); o uuid; b uuid;
BEGIN
 SELECT organization_id INTO o FROM reservation.quotes WHERE id=q AND user_id=actor;
 IF o IS NULL THEN RAISE EXCEPTION 'quote not owned' USING ERRCODE='42501'; END IF;
 SELECT id INTO b FROM reservation.bookings WHERE organization_id=o AND quote_id=q;
 IF b IS NOT NULL THEN RETURN b; END IF;
 RETURN reservation.tx_accept_quote(o,q);
END $$;

-- The actor's bookings (all, or one). Status is the effective one: an unpaid booking whose
-- hold has lapsed reads EXPIRED even before expire_holds has run for that organization.
CREATE FUNCTION reservation.tx_my_bookings(p_booking uuid DEFAULT NULL)
RETURNS TABLE(booking_id uuid, organization_id uuid, area_id uuid, quote_id uuid, period tstzrange,
  side text, ball_type text, match_format text, team_name text, status text, hold_expires timestamptz,
  total_minor bigint, revision integer, paid_minor bigint, payment_ids text[], refund_minor bigint,
  created_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT k.id, k.organization_id, s.area_id, k.quote_id, s.period, q.side, s.ball_type, s.match_format, t.team_name,
        CASE WHEN k.status='PENDING_PAYMENT' AND (h.status<>'ACTIVE' OR h.expires_at<=clock_timestamp()) THEN 'EXPIRED' ELSE k.status END,
        h.expires_at, k.total_minor,
        (SELECT max(v.version) FROM reservation.booking_price_snapshots v WHERE v.organization_id=k.organization_id AND v.booking_id=k.id)
          - 1 + (k.status='CANCELLED')::integer,
        (SELECT sum(pa.amount_minor) FROM finance.payment_orders po JOIN finance.payment_allocations pa
           ON pa.organization_id=po.organization_id AND pa.order_id=po.id
         WHERE po.organization_id=k.organization_id AND po.booking_id=k.id AND po.status='CAPTURED')::bigint,
        (SELECT array_agg(pt.provider_payment_id) FROM finance.payment_orders po JOIN finance.payment_attempts pt
           ON pt.organization_id=po.organization_id AND pt.order_id=po.id
         WHERE po.organization_id=k.organization_id AND po.booking_id=k.id AND pt.status='CAPTURED'),
        (SELECT c.refund_minor FROM reservation.cancellations c WHERE c.organization_id=k.organization_id AND c.booking_id=k.id),
        k.created_at
 FROM reservation.bookings k
 JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
 JOIN reservation.quotes q ON q.organization_id=k.organization_id AND q.id=k.quote_id
 LEFT JOIN reservation.holds h ON h.organization_id=k.organization_id AND h.quote_id=k.quote_id
 LEFT JOIN reservation.quote_teams t ON t.organization_id=k.organization_id AND t.quote_id=k.quote_id
 WHERE k.user_id=reservation.tx_actor() AND (p_booking IS NULL OR k.id=p_booking)
 ORDER BY lower(s.period) DESC, k.created_at DESC
 LIMIT 500
$$;

-- One of the actor's quotes (used to validate a reschedule before moving the booking).
CREATE FUNCTION reservation.tx_my_quote(p_quote uuid)
RETURNS TABLE(organization_id uuid, area_id uuid, period tstzrange, side text, ball_type text,
  match_format text, total_minor bigint, expires_at timestamptz, team_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT q.organization_id, q.area_id, q.period, q.side, q.ball_type, q.match_format, q.total_minor, q.expires_at, t.team_name
 FROM reservation.quotes q
 LEFT JOIN reservation.quote_teams t ON t.organization_id=q.organization_id AND t.quote_id=q.id
 WHERE q.id=p_quote AND q.user_id=reservation.tx_actor()
$$;

-- Live occupancy for availability screens: which sides of which sessions are taken, never who
-- took them. A right counts while its booking is confirmed or its hold is still running.
CREATE FUNCTION reservation.tx_occupancy(p_orgs uuid[], p_areas uuid[], p_window tstzrange)
RETURNS TABLE(area_id uuid, period tstzrange, ball_type text, match_format text, side text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_orgs IS NULL OR p_areas IS NULL OR cardinality(p_orgs) NOT BETWEEN 1 AND 100
    OR cardinality(p_areas) NOT BETWEEN 1 AND 100 OR p_window IS NULL OR isempty(p_window)
    OR lower_inf(p_window) OR upper_inf(p_window) OR upper(p_window)-lower(p_window)>interval '2 days' THEN
   RAISE EXCEPTION 'invalid occupancy request' USING ERRCODE='22023';
 END IF;
 RETURN QUERY
 SELECT s.area_id, s.period, s.ball_type, s.match_format, r.side
 FROM reservation.match_sessions s
 JOIN reservation.participation_rights r ON r.organization_id=s.organization_id AND r.session_id=s.id
 JOIN reservation.bookings k ON k.organization_id=r.organization_id AND k.id=r.booking_id
 LEFT JOIN reservation.holds h ON h.organization_id=k.organization_id AND h.quote_id=k.quote_id
 WHERE s.organization_id=ANY(p_orgs) AND s.area_id=ANY(p_areas) AND s.active AND s.period && p_window
   AND (k.status='CONFIRMED' OR (k.status='PENDING_PAYMENT' AND h.status='ACTIVE' AND h.expires_at>clock_timestamp()));
END $$;

ALTER FUNCTION reservation.tx_quote(uuid,uuid,tstzrange,text,text,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_my_bookings(uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_hold(uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_my_quote(uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_occupancy(uuid[],uuid[],tstzrange) OWNER TO pitchgo_booking_owner;
REVOKE ALL ON FUNCTION reservation.tx_quote(uuid,uuid,tstzrange,text,text,text,text),
  reservation.tx_hold(uuid), reservation.tx_my_quote(uuid), reservation.tx_my_bookings(uuid), reservation.tx_occupancy(uuid[],uuid[],tstzrange) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION reservation.tx_quote(uuid,uuid,tstzrange,text,text,text,text),
  reservation.tx_hold(uuid), reservation.tx_my_quote(uuid), reservation.tx_my_bookings(uuid), reservation.tx_occupancy(uuid[],uuid[],tstzrange) TO pitchgo_app;
