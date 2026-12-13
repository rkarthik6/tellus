-- Migration 0047_live_grounds (CR-024, item 17 scenario 2). User decisions 2026-12-08:
--   * customers see owner-approved grounds instead of the generated demo list (the demo list stays for local tests);
--   * a ground is live when its owner is APPROVED (ADM-024), an admin has verified the ground (APPROVED), the owner
--     has it switched on, and it has a live playing area with a price;
--   * an organisation can be marked PitchGo-owned when its application is approved: PitchGo's own grounds need no
--     commission agreement, GST registration or payout account.
-- Owner grounds also gain what the booking engine needs before it can quote them: accepted ball types and a booking
-- (cancellation) policy. No finance table is read or written here.

-- 1. PitchGo-owned organisations ------------------------------------------------------------
ALTER TABLE organization.organizations ADD COLUMN platform_owned boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN organization.organizations.platform_owned IS
  'PitchGo''s own grounds: no commission agreement, GST registration or payout account is needed (CR-024).';

-- 2. Booking prerequisites for owner grounds --------------------------------------------------
GRANT SELECT ON master.ball_types TO pitchgo_partner_owner;
GRANT SELECT, INSERT, DELETE ON venue.area_ball_types TO pitchgo_partner_owner;
GRANT SELECT, INSERT ON venue.booking_policies, venue.cancellation_rules TO pitchgo_partner_owner;
DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['venue.area_ball_types','venue.booking_policies','venue.cancellation_rules'] LOOP
   IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname||'.'||tablename=t AND policyname='partner_owner_all') THEN
     EXECUTE format('CREATE POLICY partner_owner_all ON %s FOR ALL TO pitchgo_partner_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
 IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='master' AND tablename='ball_types'
                AND 'pitchgo_partner_owner'=ANY(roles)) THEN
   CREATE POLICY partner_owner_read ON master.ball_types FOR SELECT TO pitchgo_partner_owner USING (true);
 END IF;
END $$;

-- Accepted ball types for every live area of a ground, and a first booking policy when the ground has none.
-- Default policy (same terms as the approved development catalogue): 10-minute hold, full refund at any notice.
-- Payments stay in test mode; an admin-managed policy can replace this later with a newer version.
CREATE FUNCTION organization.ground_booking_setup(o uuid, g uuid, balls text[]) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE ball_ids uuid[]; pol uuid;
BEGIN
 ball_ids := ARRAY(SELECT id FROM master.ball_types WHERE code=ANY(balls));
 IF cardinality(balls) < 1 OR cardinality(ball_ids) <> (SELECT count(DISTINCT x) FROM unnest(balls) x) THEN
   RAISE EXCEPTION 'Unknown ball type' USING ERRCODE='22023';
 END IF;
 DELETE FROM venue.area_ball_types x USING venue.playing_areas pa
 WHERE x.organization_id=o AND pa.organization_id=o AND pa.id=x.area_id AND pa.ground_id=g;
 INSERT INTO venue.area_ball_types(id, organization_id, area_id, ball_type_id)
 SELECT gen_random_uuid(), o, pa.id, b FROM venue.playing_areas pa, unnest(ball_ids) b
 WHERE pa.organization_id=o AND pa.ground_id=g AND pa.retired_at IS NULL;
 IF NOT EXISTS (SELECT 1 FROM venue.booking_policies WHERE organization_id=o AND ground_id=g) THEN
   pol := gen_random_uuid();
   INSERT INTO venue.booking_policies(id, organization_id, ground_id, version, hold_seconds, effective_at)
   VALUES (pol, o, g, 1, 600, clock_timestamp());
   INSERT INTO venue.cancellation_rules(id, organization_id, policy_id, notice_minutes, refund_bps)
   VALUES (gen_random_uuid(), o, pol, 0, 10000);
 END IF;
END $$;

-- The owner's ground view gains ball_types (first live area, like formats).
CREATE OR REPLACE FUNCTION organization.ground_json(o uuid, g uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 WITH areas AS (
   SELECT a.id, a.name, a.sort_order FROM venue.playing_areas a
   WHERE a.organization_id=o AND a.ground_id=g AND a.retired_at IS NULL AND a.name IS NOT NULL),
 first_area AS (SELECT id FROM areas ORDER BY sort_order, name LIMIT 1),
 hours AS (
   SELECT extract(hour FROM h.opens_at)::int AS opens,
          CASE WHEN h.closes_at='24:00'::time THEN 24 ELSE extract(hour FROM h.closes_at)::int END AS closes
   FROM venue.operating_hours h WHERE h.organization_id=o AND h.area_id=(SELECT id FROM first_area)
   ORDER BY h.weekday LIMIT 1)
 SELECT jsonb_build_object(
   'id', gr.id, 'organization_id', gr.organization_id, 'name', gr.name, 'location', gr.location,
   'facilities', to_jsonb(gr.facility_labels),
   'areas', COALESCE((SELECT jsonb_agg(name ORDER BY sort_order, name) FROM areas), '[]'::jsonb),
   'team_a_minor', gr.team_a_minor, 'team_b_minor', gr.team_b_minor, 'full_minor', gr.full_minor,
   'opens', (SELECT opens FROM hours), 'closes', (SELECT closes FROM hours), 'active', gr.active,
   'formats', COALESCE((SELECT jsonb_agg(f.code ORDER BY f.code) FROM venue.area_match_formats x
                        JOIN master.match_formats f ON f.id=x.format_id
                        WHERE x.organization_id=o AND x.area_id=(SELECT id FROM first_area)), '[]'::jsonb),
   'ball_types', COALESCE((SELECT jsonb_agg(b.code ORDER BY b.code) FROM venue.area_ball_types x
                        JOIN master.ball_types b ON b.id=x.ball_type_id
                        WHERE x.organization_id=o AND x.area_id=(SELECT id FROM first_area)), '[]'::jsonb),
   'image_labels', to_jsonb(gr.image_labels))
 FROM venue.grounds gr WHERE gr.organization_id=o AND gr.id=g
$$;

-- Same as 0023 plus ball types and the booking policy (organization.ground_booking_setup).
-- `ball_types` is optional in the request body; without it a new ground accepts TENNIS and LEATHER and an
-- existing ground keeps its current ball types.
CREATE OR REPLACE FUNCTION organization.tx_owner_ground_save(p_ground uuid, p_key uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 u uuid:=reservation.tx_actor(); o uuid; done jsonb; g uuid:=COALESCE(p_ground, gen_random_uuid());
 op text:=CASE WHEN p_ground IS NULL THEN 'ground:create' ELSE 'ground:update:' || p_ground END;
 opens int:=(p_body->>'opens')::int; closes int:=(p_body->>'closes')::int; v_active boolean:=(p_body->>'active')::boolean;
 names text[]:=ARRAY(SELECT jsonb_array_elements_text(p_body->'areas'));
 formats text[]:=ARRAY(SELECT jsonb_array_elements_text(p_body->'formats'));
 balls text[]; format_ids uuid[]; a uuid; r uuid; i int; nm text;
BEGIN
 o:=organization.owner_ground(u, p_ground);
 done:=organization.partner_replay(u, op, p_key, p_body);
 IF done IS NOT NULL THEN RETURN done; END IF;
 IF opens IS NULL OR closes IS NULL OR opens NOT BETWEEN 0 AND 23 OR closes NOT BETWEEN 1 AND 24 OR opens>=closes
    OR cardinality(names) NOT BETWEEN 1 AND 20 OR (SELECT count(DISTINCT x) FROM unnest(names) x)<>cardinality(names)
    OR cardinality(formats)<1 THEN
   RAISE EXCEPTION 'Invalid hours or resources' USING ERRCODE='22023';
 END IF;
 format_ids:=ARRAY(SELECT id FROM master.match_formats WHERE code=ANY(formats));
 IF cardinality(format_ids)<>(SELECT count(DISTINCT x) FROM unnest(formats) x) THEN
   RAISE EXCEPTION 'Unknown match format' USING ERRCODE='22023';
 END IF;
 IF jsonb_typeof(p_body->'ball_types')='array' THEN
   balls:=ARRAY(SELECT jsonb_array_elements_text(p_body->'ball_types'));
 ELSIF p_ground IS NOT NULL THEN
   balls:=ARRAY(SELECT DISTINCT b.code FROM venue.area_ball_types x JOIN master.ball_types b ON b.id=x.ball_type_id
                JOIN venue.playing_areas pa ON pa.organization_id=x.organization_id AND pa.id=x.area_id
                WHERE x.organization_id=o AND pa.ground_id=g);
 END IF;
 IF COALESCE(cardinality(balls), 0)=0 THEN balls:=ARRAY['TENNIS','LEATHER']; END IF;
 PERFORM reservation.lock_inventory(o);

 IF p_ground IS NULL THEN
   INSERT INTO venue.grounds(organization_id, id, name, location, active, team_a_minor, team_b_minor, full_minor,
                             facility_labels, image_labels, created_by, updated_at)
   VALUES (o, g, p_body->>'name', p_body->>'location', v_active, (p_body->>'team_a_minor')::bigint,
           (p_body->>'team_b_minor')::bigint, (p_body->>'full_minor')::bigint,
           ARRAY(SELECT jsonb_array_elements_text(p_body->'facilities')),
           ARRAY(SELECT jsonb_array_elements_text(p_body->'image_labels')), u, clock_timestamp());
 ELSE
   -- Upcoming blocks must stay valid: ground active, area kept, inside the new hours.
   IF EXISTS(
     SELECT 1 FROM reservation.maintenance_blocks m
     JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
     JOIN venue.playing_areas pa ON pa.organization_id=x.organization_id AND pa.id=x.area_id
     WHERE m.organization_id=o AND pa.ground_id=g AND m.released_at IS NULL AND upper(m.period)>clock_timestamp()
       AND (NOT v_active OR NOT (pa.name=ANY(names))
            OR extract(hour FROM lower(m.period) AT TIME ZONE 'Asia/Kolkata')<opens
            OR CASE WHEN (upper(m.period) AT TIME ZONE 'Asia/Kolkata')::date > (lower(m.period) AT TIME ZONE 'Asia/Kolkata')::date
                    THEN 24 ELSE extract(hour FROM upper(m.period) AT TIME ZONE 'Asia/Kolkata') END > closes)) THEN
     RAISE EXCEPTION 'Existing reservation conflicts with change' USING ERRCODE='55000';
   END IF;
   UPDATE venue.grounds SET name=p_body->>'name', location=p_body->>'location', active=v_active,
     team_a_minor=(p_body->>'team_a_minor')::bigint, team_b_minor=(p_body->>'team_b_minor')::bigint,
     full_minor=(p_body->>'full_minor')::bigint,
     facility_labels=ARRAY(SELECT jsonb_array_elements_text(p_body->'facilities')),
     image_labels=ARRAY(SELECT jsonb_array_elements_text(p_body->'image_labels')), updated_at=clock_timestamp()
   WHERE organization_id=o AND id=g;
   UPDATE venue.playing_areas SET retired_at=clock_timestamp()
   WHERE organization_id=o AND ground_id=g AND retired_at IS NULL AND NOT (name=ANY(names));
   DELETE FROM venue.operating_hours h USING venue.playing_areas pa
   WHERE h.organization_id=o AND pa.organization_id=o AND pa.id=h.area_id AND pa.ground_id=g;
   DELETE FROM venue.area_match_formats f USING venue.playing_areas pa
   WHERE f.organization_id=o AND pa.organization_id=o AND pa.id=f.area_id AND pa.ground_id=g;
 END IF;

 FOR i IN 1..cardinality(names) LOOP
   nm:=names[i];
   SELECT id INTO a FROM venue.playing_areas WHERE organization_id=o AND ground_id=g AND name=nm AND retired_at IS NULL;
   IF NOT FOUND THEN
     a:=gen_random_uuid(); r:=gen_random_uuid();
     INSERT INTO venue.playing_areas(organization_id, ground_id, id, name, sort_order) VALUES (o, g, a, nm, i-1);
     INSERT INTO venue.inventory_resources(organization_id, ground_id, id) VALUES (o, g, r);
     INSERT INTO venue.area_resources(organization_id, ground_id, area_id, resource_id) VALUES (o, g, a, r);
     INSERT INTO venue.price_rules(id, organization_id, area_id, amount_minor, starts_at, ends_at, priority)
     VALUES (gen_random_uuid(), o, a, (p_body->>'full_minor')::bigint, '2020-01-01 00:00+05:30', '2100-01-01 00:00+05:30', 0);
   ELSE
     UPDATE venue.playing_areas SET sort_order=i-1 WHERE organization_id=o AND id=a;
     UPDATE venue.price_rules SET amount_minor=(p_body->>'full_minor')::bigint WHERE organization_id=o AND area_id=a AND priority=0;
   END IF;
   INSERT INTO venue.operating_hours(id, organization_id, area_id, weekday, opens_at, closes_at)
   SELECT gen_random_uuid(), o, a, d, make_time(opens, 0, 0), CASE WHEN closes=24 THEN '24:00'::time ELSE make_time(closes, 0, 0) END
   FROM generate_series(0, 6) d;
   INSERT INTO venue.area_match_formats(id, organization_id, area_id, format_id)
   SELECT gen_random_uuid(), o, a, f FROM unnest(format_ids) f;
 END LOOP;
 PERFORM organization.ground_booking_setup(o, g, balls);
 RETURN organization.partner_record(u, op, p_key, p_body, 'ground', g, organization.ground_json(o, g));
END $$;

-- Backfill: existing owner grounds accept both ball types and get the default policy.
DO $$
DECLARE r record;
BEGIN
 FOR r IN SELECT organization_id, id FROM venue.grounds WHERE created_by IS NOT NULL LOOP
   IF NOT EXISTS (SELECT 1 FROM venue.area_ball_types x JOIN venue.playing_areas pa
                  ON pa.organization_id=x.organization_id AND pa.id=x.area_id
                  WHERE pa.organization_id=r.organization_id AND pa.ground_id=r.id) THEN
     PERFORM organization.ground_booking_setup(r.organization_id, r.id, ARRAY['TENNIS','LEATHER']);
   ELSE
     PERFORM organization.ground_booking_setup(r.organization_id, r.id,
       ARRAY(SELECT DISTINCT b.code FROM venue.area_ball_types x JOIN master.ball_types b ON b.id=x.ball_type_id
             JOIN venue.playing_areas pa ON pa.organization_id=x.organization_id AND pa.id=x.area_id
             WHERE pa.organization_id=r.organization_id AND pa.ground_id=r.id));
   END IF;
 END LOOP;
END $$;

-- 3. Customer discovery: live owner grounds ----------------------------------------------------
-- Live: owner APPROVED, ground verified APPROVED, active, owner-created (seeded demo grounds never qualify), with a
-- live playing area that has a current price.
CREATE FUNCTION organization.ground_live(o uuid, g uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT EXISTS (
   SELECT 1 FROM venue.grounds gr
   WHERE gr.organization_id=o AND gr.id=g AND gr.active AND gr.created_by IS NOT NULL
     AND organization.adm_owner_status(o)='APPROVED'
     AND organization.adm_ground_verification(o, g)='APPROVED'
     AND organization.adm_ground_price(o, g) IS NOT NULL)
$$;

CREATE FUNCTION organization.cx_ground_view(o uuid, g uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 WITH first_area AS (
   SELECT a.id, a.name FROM venue.playing_areas a
   WHERE a.organization_id=o AND a.ground_id=g AND a.retired_at IS NULL
   ORDER BY a.sort_order NULLS LAST, a.name LIMIT 1)
 SELECT organization.ground_json(o, g) || jsonb_build_object(
   'area_id', (SELECT id FROM first_area), 'area_name', (SELECT name FROM first_area),
   'price_minor', organization.adm_ground_price(o, g),
   'city', (SELECT v.city FROM organization.verification_requests v WHERE v.organization_id=o
            ORDER BY v.submitted_at DESC LIMIT 1),
   'platform_owned', (SELECT platform_owned FROM organization.organizations WHERE id=o))
$$;

-- Live grounds, optionally for one city and/or one ground. Any signed-in caller (public catalogue data).
CREATE FUNCTION organization.cx_live_grounds(p_city text, p_ground uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(v ORDER BY v->>'name', v->>'id'), '[]'::jsonb) FROM (
   SELECT organization.cx_ground_view(gr.organization_id, gr.id) AS v
   FROM venue.grounds gr
   WHERE gr.created_by IS NOT NULL AND (p_ground IS NULL OR gr.id=p_ground)
     AND organization.ground_live(gr.organization_id, gr.id)) x
 WHERE p_city IS NULL OR v->>'city'=p_city
$$;

-- Ground names for booking areas (owner grounds only), live or not, so past bookings keep their ground name.
CREATE FUNCTION organization.cx_area_grounds(p_areas uuid[]) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('area_id', pa.id, 'ground_id', gr.id, 'organization_id', gr.organization_id,
          'name', gr.name,
          'city', (SELECT v.city FROM organization.verification_requests v WHERE v.organization_id=gr.organization_id
                   ORDER BY v.submitted_at DESC LIMIT 1))), '[]'::jsonb)
 FROM venue.playing_areas pa JOIN venue.grounds gr ON gr.organization_id=pa.organization_id AND gr.id=pa.ground_id
 WHERE pa.id=ANY(p_areas) AND gr.created_by IS NOT NULL
$$;

-- 4. Admin: PitchGo-owned flag ------------------------------------------------------------------
CREATE OR REPLACE FUNCTION organization.adm_owner_json(o uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', org.id, 'name', org.name, 'status', organization.adm_owner_status(org.id),
   'contactName', c.contact_name, 'phone', iam.mask_phone(c.phone),
   'city', v.city, 'applicationId', v.id,
   'submittedAt', operations.admin_ts(v.submitted_at), 'reviewedAt', operations.admin_ts(v.reviewed_at),
   'grounds', (SELECT count(*) FROM venue.grounds g WHERE g.organization_id=org.id),
   'activeGrounds', (SELECT count(*) FROM venue.grounds g WHERE g.organization_id=org.id AND g.active),
   'platformOwned', org.platform_owned)
 FROM organization.organizations org
 LEFT JOIN LATERAL (SELECT contact_name, phone FROM organization.contacts x WHERE x.organization_id=org.id ORDER BY x.id LIMIT 1) c ON true
 LEFT JOIN LATERAL (SELECT * FROM organization.verification_requests x WHERE x.organization_id=org.id ORDER BY submitted_at DESC LIMIT 1) v ON true
 WHERE org.id=o
$$;

CREATE OR REPLACE FUNCTION organization.adm_application_json(r uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', v.id, 'ownerId', v.organization_id, 'businessName', o.name, 'status', v.status,
   'contactName', c.contact_name, 'phone', iam.mask_phone(c.phone), 'city', v.city,
   'submittedAt', operations.admin_ts(v.submitted_at), 'reviewedAt', operations.admin_ts(v.reviewed_at),
   'reason', v.decision_reason,
   'submittedBy', jsonb_build_object('id', u.id, 'displayName', u.display_name),
   'reviewedBy', CASE WHEN rv.id IS NULL THEN NULL ELSE jsonb_build_object('id', rv.id, 'displayName', rv.display_name) END,
   'documents', (SELECT count(*) FROM organization.verification_documents d WHERE d.organization_id=v.organization_id AND d.request_id=v.id),
   'platformOwned', o.platform_owned)
 FROM organization.verification_requests v
 JOIN organization.organizations o ON o.id=v.organization_id
 LEFT JOIN iam.users u ON u.id=v.submitted_by
 LEFT JOIN iam.users rv ON rv.id=v.reviewed_by
 LEFT JOIN LATERAL (SELECT contact_name, phone FROM organization.contacts x WHERE x.organization_id=v.organization_id ORDER BY x.id LIMIT 1) c ON true
 WHERE v.id=r
$$;

-- Mark or unmark an organisation as PitchGo-owned. Same permission as approving owners; audited.
CREATE FUNCTION organization.admin_owner_platform(p_owner uuid, p_platform boolean, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:verify'); cur boolean; reason text;
BEGIN
 SELECT platform_owned INTO cur FROM organization.organizations WHERE id=p_owner FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Owner not found' USING ERRCODE='P0002'; END IF;
 IF p_platform IS NULL THEN RAISE EXCEPTION 'invalid flag' USING ERRCODE='22023'; END IF;
 IF EXISTS (SELECT 1 FROM organization.verification_requests WHERE organization_id=p_owner AND submitted_by=a) THEN
   RAISE EXCEPTION 'You cannot change your own organisation' USING ERRCODE='42501';
 END IF;
 IF cur = p_platform THEN RETURN organization.adm_owner_json(p_owner); END IF;
 reason := organization.adm_reason(p_reason, false);
 UPDATE organization.organizations SET platform_owned=p_platform WHERE id=p_owner;
 PERFORM operations.admin_audit(a, 'admin.owner_platform_changed', 'organization.organizations', p_owner,
   jsonb_build_object('from', cur, 'to', p_platform, 'reason', reason));
 RETURN organization.adm_owner_json(p_owner);
END $$;

-- 5. Ownership and execute rights ----------------------------------------------------------------
DO $$
DECLARE f text;
 internal text[] := ARRAY['organization.ground_booking_setup(uuid,uuid,text[])','organization.ground_live(uuid,uuid)',
   'organization.cx_ground_view(uuid,uuid)'];
 gateways text[] := ARRAY['organization.cx_live_grounds(text,uuid)','organization.cx_area_grounds(uuid[])',
   'organization.admin_owner_platform(uuid,boolean,text)'];
BEGIN
 FOREACH f IN ARRAY internal || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_partner_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
