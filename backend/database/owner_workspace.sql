-- Migration 0023: partner (owner) applications, admin review, owner grounds and owner
-- reservations on PostgreSQL. Replaces the in-memory dicts behind /api/v1/demo/owner.
--
-- Storage (no new tables; columns added to existing entities):
--   application  organization.organizations (name = business name) + settings + contacts
--                + verification_requests (status, city, decision) + status_history
--   approval     organization.members (ACTIVE/SUSPENDED) + member_roles (OWNER)
--   admin role   iam.user_roles VERIFICATION_ADMIN or SUPER_ADMIN
--   ground       venue.grounds (+ owner listing columns) + playing_areas (named) + one inventory
--                resource per area + area_resources + operating_hours (7 weekdays)
--                + area_match_formats + price_rules (full price, read by the booking engine)
--   reservation  reservation.maintenance_blocks (kind MAINTENANCE/MANUAL). guard_maintenance
--                serialises on the organisation and rejects overlaps (23P01); available()
--                already refuses customer quotes that touch a block.
--   idempotency  operations.idempotency_keys (per user, operation, request id, payload digest)
--   audit        operations.audit_logs, action 'partner.<operation>'
--
-- Access: pitchgo_app only EXECUTEs organization.tx_partner_* / tx_owner_* / tx_admin_*.
-- The gateways are SECURITY DEFINER, owned by NOLOGIN pitchgo_partner_owner, take the actor from
-- app.actor_id (reservation.tx_actor(), set by iam.mobile_bind) and authorise every call themselves.
-- Errors: 42501 forbidden, P0002 not found, 55000 invalid state, 22023 invalid input,
--         23P01 overlap, 23505 duplicate, 22000 idempotency key reused with another payload.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_partner_owner') THEN
   CREATE ROLE pitchgo_partner_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_partner_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_partner_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_partner_owner') THEN
   RAISE EXCEPTION 'pitchgo_partner_owner must have no members';
 END IF;
END $$;

-- 1. Columns ------------------------------------------------------------------------------
ALTER TABLE organization.verification_requests
  ADD COLUMN city text CHECK (length(city) BETWEEN 2 AND 80),
  ADD COLUMN decision_reason text CHECK (length(decision_reason) BETWEEN 3 AND 300),
  ADD COLUMN reviewed_by uuid REFERENCES iam.users(id),
  ADD COLUMN reviewed_at timestamptz,
  ADD CONSTRAINT verification_requests_status_check CHECK (status IN ('PENDING','APPROVED','REJECTED','SUSPENDED')),
  ADD CONSTRAINT verification_requests_review_check CHECK ((status='PENDING') = (reviewed_at IS NULL));
-- One partner application per account (matches the API: 409 "Application already exists").
CREATE UNIQUE INDEX ux_verification_requests_submitter ON organization.verification_requests(submitted_by);

ALTER TABLE venue.grounds
  ADD COLUMN location text CHECK (length(location) BETWEEN 2 AND 200),
  ADD COLUMN active boolean NOT NULL DEFAULT true,
  -- Listed side prices. venue.price_rules holds the full price that the booking engine reads;
  -- the engine derives team prices as halves, so these are informational until it supports sides.
  ADD COLUMN team_a_minor bigint CHECK (team_a_minor > 0),
  ADD COLUMN team_b_minor bigint CHECK (team_b_minor > 0),
  ADD COLUMN full_minor bigint CHECK (full_minor > 0),
  ADD COLUMN facility_labels text[] NOT NULL DEFAULT '{}' CHECK (cardinality(facility_labels) <= 20),
  ADD COLUMN image_labels text[] NOT NULL DEFAULT '{}' CHECK (cardinality(image_labels) <= 10),
  ADD COLUMN created_by uuid REFERENCES iam.users(id),
  ADD COLUMN updated_at timestamptz;

ALTER TABLE venue.playing_areas
  ADD COLUMN name text CHECK (length(name) BETWEEN 1 AND 80),
  ADD COLUMN sort_order smallint CHECK (sort_order >= 0),
  ADD COLUMN retired_at timestamptz;
CREATE UNIQUE INDEX ux_playing_areas_live_name ON venue.playing_areas(organization_id, ground_id, name)
  WHERE retired_at IS NULL AND name IS NOT NULL;

ALTER TABLE reservation.maintenance_blocks
  ADD COLUMN kind text NOT NULL DEFAULT 'MAINTENANCE' CHECK (kind IN ('MAINTENANCE','MANUAL')),
  ADD COLUMN created_by uuid REFERENCES iam.users(id);

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA organization, venue, reservation, operations, iam, master TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE ON organization.organizations TO pitchgo_partner_owner;  -- UPDATE: lock_inventory FOR UPDATE
GRANT SELECT, INSERT ON organization.settings, organization.contacts, organization.member_roles,
  organization.status_history TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE(status, decision_reason, reviewed_by, reviewed_at) ON organization.verification_requests TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE(status) ON organization.members TO pitchgo_partner_owner;
GRANT SELECT ON iam.users, iam.roles, iam.user_roles TO pitchgo_partner_owner;
GRANT SELECT ON master.match_formats TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE(name, location, active, team_a_minor, team_b_minor, full_minor, facility_labels,
  image_labels, updated_at) ON venue.grounds TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE(sort_order, retired_at) ON venue.playing_areas TO pitchgo_partner_owner;
GRANT SELECT, INSERT ON venue.inventory_resources, venue.area_resources, venue.resource_mapping_history TO pitchgo_partner_owner;
GRANT SELECT, INSERT, DELETE ON venue.operating_hours, venue.area_match_formats TO pitchgo_partner_owner;
GRANT SELECT, INSERT, UPDATE(amount_minor) ON venue.price_rules TO pitchgo_partner_owner;
GRANT SELECT, INSERT ON reservation.maintenance_blocks TO pitchgo_partner_owner;
GRANT SELECT ON reservation.resource_allocations, reservation.match_sessions TO pitchgo_partner_owner;
GRANT SELECT, INSERT ON operations.audit_logs TO pitchgo_partner_owner;
GRANT SELECT, INSERT, DELETE ON operations.idempotency_keys TO pitchgo_partner_owner;
GRANT EXECUTE ON FUNCTION reservation.tx_actor(), reservation.lock_inventory(uuid), reservation.resource_set(uuid,uuid)
  TO pitchgo_partner_owner;

-- Every table is FORCE RLS; the gateways authorise, so the owner role sees all rows.
DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['organization.organizations','organization.settings','organization.contacts',
   'organization.member_roles','organization.status_history','organization.verification_requests',
   'organization.members','iam.users','iam.roles','iam.user_roles','master.match_formats','venue.grounds',
   'venue.playing_areas','venue.inventory_resources','venue.area_resources','venue.resource_mapping_history',
   'venue.operating_hours','venue.area_match_formats','venue.price_rules','reservation.maintenance_blocks',
   'reservation.resource_allocations','reservation.match_sessions','operations.audit_logs',
   'operations.idempotency_keys'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY partner_owner_all ON %s FOR ALL TO pitchgo_partner_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
END $$;

-- 3. Internal helpers (not executable by the application role) ----------------------------
CREATE FUNCTION organization.partner_org(u uuid) RETURNS uuid
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT m.organization_id
 FROM organization.members m
 JOIN organization.member_roles mr ON mr.organization_id=m.organization_id AND mr.member_id=m.id
 JOIN iam.roles r ON r.id=mr.role_id AND r.code='OWNER'
 JOIN organization.verification_requests v ON v.organization_id=m.organization_id AND v.status='APPROVED'
 WHERE m.user_id=u AND m.status='ACTIVE'
 LIMIT 1
$$;

CREATE FUNCTION organization.partner_is_admin(u uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id
               WHERE ur.user_id=u AND r.code IN ('VERIFICATION_ADMIN','SUPER_ADMIN'))
$$;

CREATE FUNCTION organization.partner_roles(u uuid) RETURNS text[]
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT ARRAY['CUSTOMER']
   || CASE WHEN organization.partner_org(u) IS NOT NULL THEN ARRAY['OWNER'] ELSE ARRAY[]::text[] END
   || CASE WHEN organization.partner_is_admin(u) THEN ARRAY['ADMIN'] ELSE ARRAY[]::text[] END
$$;

CREATE FUNCTION organization.application_json(p_request uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_strip_nulls(jsonb_build_object(
   'id', v.id, 'status', v.status, 'business_name', o.name, 'contact_name', c.contact_name,
   'phone', c.phone, 'city', v.city, 'reason', v.decision_reason))
 FROM organization.verification_requests v
 JOIN organization.organizations o ON o.id=v.organization_id
 LEFT JOIN LATERAL (SELECT contact_name, phone FROM organization.contacts x
                    WHERE x.organization_id=v.organization_id ORDER BY x.id LIMIT 1) c ON true
 WHERE v.id=p_request
$$;

CREATE FUNCTION organization.ground_json(o uuid, g uuid) RETURNS jsonb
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
   'image_labels', to_jsonb(gr.image_labels))
 FROM venue.grounds gr WHERE gr.organization_id=o AND gr.id=g
$$;

CREATE FUNCTION organization.block_json(o uuid, b uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', m.id, 'ground_id', a.ground_id, 'area', a.name,
   'day', ((lower(m.period) AT TIME ZONE 'Asia/Kolkata')::date)::text,
   'start', extract(hour FROM lower(m.period) AT TIME ZONE 'Asia/Kolkata')::int,
   'end', CASE WHEN (upper(m.period) AT TIME ZONE 'Asia/Kolkata')::date > (lower(m.period) AT TIME ZONE 'Asia/Kolkata')::date
               THEN 24 ELSE extract(hour FROM upper(m.period) AT TIME ZONE 'Asia/Kolkata')::int END,
   'kind', m.kind, 'label', m.reason)
 FROM reservation.maintenance_blocks m
 JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
 JOIN venue.playing_areas a ON a.organization_id=x.organization_id AND a.id=x.area_id
 WHERE m.organization_id=o AND m.id=b
$$;

-- Idempotency: returns the stored response for a replay, NULL for a new request.
-- Serialises each actor's partner mutations so a concurrent replay can't run the action twice.
CREATE FUNCTION organization.partner_replay(u uuid, op text, k uuid, payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE r record;
BEGIN
 IF k IS NULL THEN RAISE EXCEPTION 'request id required' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('partner:' || u::text, 0));
 DELETE FROM operations.idempotency_keys WHERE user_id=u AND operation=op AND request_key=k::text AND expires_at<=clock_timestamp();
 SELECT payload_digest, response_body INTO r FROM operations.idempotency_keys
 WHERE user_id=u AND operation=op AND request_key=k::text;
 IF NOT FOUND THEN RETURN NULL; END IF;
 IF r.payload_digest <> encode(sha256(convert_to(payload::text, 'UTF8')), 'hex') THEN
   RAISE EXCEPTION 'Idempotency key reused' USING ERRCODE='22000';
 END IF;
 RETURN r.response_body;
END $$;

CREATE FUNCTION organization.partner_record(u uuid, op text, k uuid, payload jsonb, target_type text, target uuid, response jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO operations.idempotency_keys(id, user_id, operation, request_key, payload_digest, response_code, response_body, expires_at)
 VALUES (gen_random_uuid(), u, op, k::text, encode(sha256(convert_to(payload::text, 'UTF8')), 'hex'), 200, response,
         clock_timestamp() + interval '7 days');
 INSERT INTO operations.audit_logs(id, actor_id, action, target_type, target_id, occurred_at, details)
 VALUES (gen_random_uuid(), u, 'partner.' || split_part(op, ':', 1) || CASE WHEN op LIKE 'ground:%' THEN '.' || split_part(op, ':', 2) ELSE '' END,
         target_type, target, clock_timestamp(), jsonb_build_object('operation', op));
 RETURN response;
END $$;

CREATE FUNCTION organization.owner_ground(u uuid, g uuid) RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE o uuid:=organization.partner_org(u);
BEGIN
 IF o IS NULL THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
 IF g IS NOT NULL AND NOT EXISTS(SELECT 1 FROM venue.grounds WHERE organization_id=o AND id=g) THEN
   RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002';
 END IF;
 RETURN o;
END $$;

-- 4. Gateways ------------------------------------------------------------------------------
CREATE FUNCTION organization.tx_partner_me() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor(); req uuid; o uuid:=organization.partner_org(u);
BEGIN
 SELECT id INTO req FROM organization.verification_requests WHERE submitted_by=u;
 RETURN jsonb_build_object('roles', to_jsonb(organization.partner_roles(u)),
   'application', organization.application_json(req),
   'organizations', CASE WHEN o IS NULL THEN '[]'::jsonb ELSE jsonb_build_array(o) END);
END $$;

CREATE FUNCTION organization.tx_partner_apply(p_key uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor(); done jsonb; o uuid:=gen_random_uuid(); req uuid:=gen_random_uuid();
BEGIN
 done:=organization.partner_replay(u, 'apply', p_key, p_body);
 IF done IS NOT NULL THEN RETURN done; END IF;
 IF EXISTS(SELECT 1 FROM organization.verification_requests WHERE submitted_by=u) THEN
   RAISE EXCEPTION 'Application already exists' USING ERRCODE='23505';
 END IF;
 IF p_body->>'phone' IS NULL OR p_body->>'phone' !~ '^\+[1-9][0-9]{7,14}$'
    OR length(p_body->>'business_name') NOT BETWEEN 2 AND 100 OR length(p_body->>'contact_name') NOT BETWEEN 2 AND 80 THEN
   RAISE EXCEPTION 'Invalid application' USING ERRCODE='22023';
 END IF;
 INSERT INTO organization.organizations(id, name) VALUES (o, p_body->>'business_name');
 INSERT INTO organization.settings(id, organization_id, timezone, currency) VALUES (gen_random_uuid(), o, 'Asia/Kolkata', 'INR');
 INSERT INTO organization.contacts(id, organization_id, contact_name, phone) VALUES (gen_random_uuid(), o, p_body->>'contact_name', p_body->>'phone');
 INSERT INTO organization.verification_requests(id, organization_id, submitted_by, status, submitted_at, city)
 VALUES (req, o, u, 'PENDING', clock_timestamp(), p_body->>'city');
 INSERT INTO organization.status_history(id, organization_id, status, changed_by, changed_at)
 VALUES (gen_random_uuid(), o, 'PENDING', u, clock_timestamp());
 RETURN organization.partner_record(u, 'apply', p_key, p_body, 'verification_request', req, organization.application_json(req));
END $$;

CREATE FUNCTION organization.tx_admin_applications() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor();
BEGIN
 IF NOT organization.partner_is_admin(u) THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
 RETURN COALESCE((SELECT jsonb_agg(organization.application_json(id) ORDER BY submitted_at, id)
                  FROM organization.verification_requests), '[]'::jsonb);
END $$;

CREATE FUNCTION organization.tx_admin_review(p_request uuid, p_key uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor(); done jsonb; v record; decision text:=p_body->>'decision'; member uuid;
BEGIN
 IF NOT organization.partner_is_admin(u) THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
 done:=organization.partner_replay(u, 'review:' || p_request, p_key, p_body);
 IF done IS NOT NULL THEN RETURN done; END IF;
 SELECT * INTO v FROM organization.verification_requests WHERE id=p_request FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Application not found' USING ERRCODE='P0002'; END IF;
 IF v.submitted_by=u THEN RAISE EXCEPTION 'Self approval forbidden' USING ERRCODE='42501'; END IF;
 IF (v.status, decision) NOT IN (('PENDING','APPROVED'), ('PENDING','REJECTED'), ('APPROVED','SUSPENDED')) THEN
   RAISE EXCEPTION 'Invalid transition' USING ERRCODE='55000';
 END IF;
 UPDATE organization.verification_requests
 SET status=decision, decision_reason=p_body->>'reason', reviewed_by=u, reviewed_at=clock_timestamp()
 WHERE organization_id=v.organization_id AND id=v.id;
 INSERT INTO organization.status_history(id, organization_id, status, changed_by, changed_at)
 VALUES (gen_random_uuid(), v.organization_id, decision, u, clock_timestamp());
 IF decision='APPROVED' THEN
   member:=gen_random_uuid();
   INSERT INTO organization.members(id, organization_id, user_id, status) VALUES (member, v.organization_id, v.submitted_by, 'ACTIVE');
   INSERT INTO organization.member_roles(id, organization_id, member_id, role_id)
   SELECT gen_random_uuid(), v.organization_id, member, id FROM iam.roles WHERE code='OWNER';
 ELSIF decision='SUSPENDED' THEN
   UPDATE organization.members SET status='SUSPENDED'
   WHERE organization_id=v.organization_id AND user_id=v.submitted_by AND status='ACTIVE';
 END IF;
 RETURN organization.partner_record(u, 'review:' || p_request, p_key, p_body, 'verification_request', p_request,
                                    organization.application_json(p_request));
END $$;

CREATE FUNCTION organization.tx_admin_audit() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor();
BEGIN
 IF NOT organization.partner_is_admin(u) THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('actor', x.firebase_uid, 'operation', l.details->>'operation',
                                     'at', extract(epoch FROM l.occurred_at), 'target', l.target_id) ORDER BY l.occurred_at)
                  FROM (SELECT * FROM operations.audit_logs WHERE action LIKE 'partner.%'
                        ORDER BY occurred_at DESC LIMIT 500) l
                  LEFT JOIN iam.users x ON x.id=l.actor_id), '[]'::jsonb);
END $$;

CREATE FUNCTION organization.tx_owner_dashboard() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=reservation.tx_actor(); o uuid:=organization.owner_ground(u, NULL);
BEGIN
 RETURN jsonb_build_object('organization_id', o,
   'grounds', COALESCE((SELECT jsonb_agg(organization.ground_json(o, g.id) ORDER BY g.name, g.id)
                        FROM venue.grounds g WHERE g.organization_id=o), '[]'::jsonb),
   'reservations', COALESCE((SELECT jsonb_agg(organization.block_json(o, m.id) ORDER BY lower(m.period), m.id)
                             FROM reservation.maintenance_blocks m WHERE m.organization_id=o AND m.released_at IS NULL), '[]'::jsonb));
END $$;

CREATE FUNCTION organization.tx_owner_ground_save(p_ground uuid, p_key uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 u uuid:=reservation.tx_actor(); o uuid; done jsonb; g uuid:=COALESCE(p_ground, gen_random_uuid());
 op text:=CASE WHEN p_ground IS NULL THEN 'ground:create' ELSE 'ground:update:' || p_ground END;
 opens int:=(p_body->>'opens')::int; closes int:=(p_body->>'closes')::int; v_active boolean:=(p_body->>'active')::boolean;
 names text[]:=ARRAY(SELECT jsonb_array_elements_text(p_body->'areas'));
 formats text[]:=ARRAY(SELECT jsonb_array_elements_text(p_body->'formats'));
 format_ids uuid[]; a uuid; r uuid; i int; nm text;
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
 RETURN organization.partner_record(u, op, p_key, p_body, 'ground', g, organization.ground_json(o, g));
END $$;

CREATE FUNCTION organization.tx_owner_reserve(p_ground uuid, p_key uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 u uuid:=reservation.tx_actor(); o uuid; done jsonb; gr record; res uuid; b uuid:=gen_random_uuid();
 op text:='reserve:' || p_ground; day date:=(p_body->>'day')::date;
 s int:=(p_body->>'start')::int; e int:=(p_body->>'end')::int; hours record; p tstzrange;
BEGIN
 o:=organization.owner_ground(u, p_ground);
 done:=organization.partner_replay(u, op, p_key, p_body);
 IF done IS NOT NULL THEN RETURN done; END IF;
 SELECT * INTO gr FROM venue.grounds WHERE organization_id=o AND id=p_ground;
 SELECT x.resource_id, h.opens_at, h.closes_at INTO hours
 FROM venue.playing_areas pa
 JOIN venue.area_resources x ON x.organization_id=pa.organization_id AND x.area_id=pa.id
 JOIN venue.operating_hours h ON h.organization_id=pa.organization_id AND h.area_id=pa.id AND h.weekday=extract(dow FROM day)
 WHERE pa.organization_id=o AND pa.ground_id=p_ground AND pa.name=p_body->>'area' AND pa.retired_at IS NULL
 LIMIT 1;
 IF s IS NULL OR e IS NULL OR day IS NULL OR p_body->>'kind' NOT IN ('MAINTENANCE','MANUAL') THEN
   RAISE EXCEPTION 'Invalid reservation' USING ERRCODE='22023';
 END IF;
 p:=tstzrange((day + make_time(s, 0, 0)) AT TIME ZONE 'Asia/Kolkata',
              CASE WHEN e=24 THEN (day + 1) AT TIME ZONE 'Asia/Kolkata' ELSE (day + make_time(e, 0, 0)) AT TIME ZONE 'Asia/Kolkata' END, '[)');
 IF NOT gr.active OR hours.resource_id IS NULL OR lower(p)<=clock_timestamp() OR s>=e
    OR make_time(s, 0, 0)<hours.opens_at OR (CASE WHEN e=24 THEN '24:00'::time ELSE make_time(e, 0, 0) END)>hours.closes_at THEN
   RAISE EXCEPTION 'Invalid reservation' USING ERRCODE='22023';
 END IF;
 BEGIN
   INSERT INTO reservation.maintenance_blocks(id, organization_id, resource_id, period, reason, kind, created_by)
   VALUES (b, o, hours.resource_id, p, p_body->>'label', p_body->>'kind', u);
 EXCEPTION WHEN exclusion_violation THEN
   RAISE EXCEPTION 'Overlapping reservation' USING ERRCODE='23P01';
 END;
 RETURN organization.partner_record(u, op, p_key, p_body, 'maintenance_block', b, organization.block_json(o, b));
END $$;

-- 5. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
BEGIN
 FOREACH f IN ARRAY ARRAY['organization.partner_org(uuid)','organization.partner_is_admin(uuid)',
   'organization.partner_roles(uuid)','organization.application_json(uuid)','organization.ground_json(uuid,uuid)',
   'organization.block_json(uuid,uuid)','organization.partner_replay(uuid,text,uuid,jsonb)',
   'organization.partner_record(uuid,text,uuid,jsonb,text,uuid,jsonb)','organization.owner_ground(uuid,uuid)',
   'organization.tx_partner_me()','organization.tx_partner_apply(uuid,jsonb)','organization.tx_admin_applications()',
   'organization.tx_admin_review(uuid,uuid,jsonb)','organization.tx_admin_audit()','organization.tx_owner_dashboard()',
   'organization.tx_owner_ground_save(uuid,uuid,jsonb)','organization.tx_owner_reserve(uuid,uuid,jsonb)'] LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_partner_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   GRANT USAGE ON SCHEMA organization TO pitchgo_app;  -- functions only: no table privileges
   GRANT EXECUTE ON FUNCTION organization.tx_partner_me(), organization.tx_partner_apply(uuid,jsonb),
     organization.tx_admin_applications(), organization.tx_admin_review(uuid,uuid,jsonb), organization.tx_admin_audit(),
     organization.tx_owner_dashboard(), organization.tx_owner_ground_save(uuid,uuid,jsonb),
     organization.tx_owner_reserve(uuid,uuid,jsonb) TO pitchgo_app;
 END IF;
END $$;
