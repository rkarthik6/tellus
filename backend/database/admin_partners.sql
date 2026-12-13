-- Migration 0028: admin web, ground owners (ADM-020–028) and grounds (ADM-029–040).
--
-- Gateways organization.admin_* are SECURITY DEFINER, owned by NOLOGIN pitchgo_partner_owner (0023),
-- which already reads and writes organization.* / venue.*. Each starts with iam.admin_require(permission)
-- (0024): the admin is resolved from app.admin_session_digest, and the permission is checked here, not in
-- Python. Writes are audited through operations.admin_audit (action 'admin.<...>').
--
-- Owner = organization (ownerId is the organization id). Application = organization.verification_requests.
-- Organizations without an application (seeded catalogue grounds) are listed with status UNVERIFIED.
-- Ground verification = venue.ground_verifications (latest row wins). Owner-created grounds with no row are
-- PENDING; seeded catalogue grounds with no row are UNREVIEWED. Verification does not gate bookings;
-- a rejection deactivates the ground.
--
-- Errors: 42501 forbidden, P0002 not found, 55000 invalid state, 22023 invalid input, 23P01 overlap,
--         23505 duplicate.

-- 1. Columns -------------------------------------------------------------------------------
ALTER TABLE venue.ground_verifications
  ADD COLUMN reason text CHECK (length(reason) BETWEEN 3 AND 300),
  ADD CONSTRAINT ground_verifications_status_check CHECK (status IN ('APPROVED','REJECTED')),
  ADD CONSTRAINT ground_verifications_rejection_reason CHECK (status <> 'REJECTED' OR reason IS NOT NULL);
CREATE INDEX ix_ground_verifications_ground ON venue.ground_verifications(organization_id, ground_id, reviewed_at DESC);

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA finance TO pitchgo_partner_owner;
GRANT SELECT ON organization.addresses, organization.verification_documents, master.document_types,
  master.cities, master.states, venue.ground_addresses, finance.payout_accounts, reservation.bookings
  TO pitchgo_partner_owner;
GRANT SELECT, INSERT ON venue.ground_verifications TO pitchgo_partner_owner;
GRANT UPDATE(name) ON venue.playing_areas TO pitchgo_partner_owner;
GRANT UPDATE(released_at) ON reservation.maintenance_blocks TO pitchgo_partner_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['organization.addresses','organization.verification_documents','master.document_types',
   'master.cities','master.states','venue.ground_addresses','finance.payout_accounts','reservation.bookings',
   'venue.ground_verifications'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity)
      AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname||'.'||tablename=t AND policyname='partner_owner_all') THEN
     EXECUTE format('CREATE POLICY partner_owner_all ON %s FOR ALL TO pitchgo_partner_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
END $$;

-- The admin permission helpers (0024) are owned by pitchgo_admin_owner and revoked from PUBLIC.
GRANT EXECUTE ON FUNCTION iam.admin_require(text), iam.admin_can(uuid,text), iam.mask_email(text), iam.mask_phone(text),
  operations.admin_audit(uuid,text,text,uuid,jsonb), operations.admin_ts(timestamptz) TO pitchgo_partner_owner;

-- 3. Helpers (not executable by the application role) --------------------------------------
CREATE FUNCTION organization.adm_page(total bigint, lim int, off int, items jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('total', total, 'limit', lim, 'offset', off, 'items', COALESCE(items, '[]'::jsonb))
$$;

CREATE FUNCTION organization.adm_limits(lim int, off int) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF lim IS NULL OR lim NOT BETWEEN 1 AND 100 OR off IS NULL OR off < 0 THEN
   RAISE EXCEPTION 'invalid page' USING ERRCODE='22023';
 END IF;
END $$;

-- Literal (not pattern) search: escape LIKE metacharacters.
CREATE FUNCTION organization.adm_like(q text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN NULLIF(btrim(q), '') IS NULL THEN NULL
   ELSE '%' || replace(replace(replace(lower(btrim(q)), '\', '\\'), '%', '\%'), '_', '\_') || '%' END
$$;

CREATE FUNCTION organization.adm_owner_status(o uuid) RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE((SELECT status FROM organization.verification_requests WHERE organization_id=o
                  ORDER BY submitted_at DESC LIMIT 1), 'UNVERIFIED')
$$;

CREATE FUNCTION organization.adm_owner_json(o uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', org.id, 'name', org.name, 'status', organization.adm_owner_status(org.id),
   'contactName', c.contact_name, 'phone', iam.mask_phone(c.phone),
   'city', v.city, 'applicationId', v.id,
   'submittedAt', operations.admin_ts(v.submitted_at), 'reviewedAt', operations.admin_ts(v.reviewed_at),
   'grounds', (SELECT count(*) FROM venue.grounds g WHERE g.organization_id=org.id),
   'activeGrounds', (SELECT count(*) FROM venue.grounds g WHERE g.organization_id=org.id AND g.active))
 FROM organization.organizations org
 LEFT JOIN LATERAL (SELECT contact_name, phone FROM organization.contacts x WHERE x.organization_id=org.id ORDER BY x.id LIMIT 1) c ON true
 LEFT JOIN LATERAL (SELECT * FROM organization.verification_requests x WHERE x.organization_id=org.id ORDER BY submitted_at DESC LIMIT 1) v ON true
 WHERE org.id=o
$$;

CREATE FUNCTION organization.adm_application_json(r uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', v.id, 'ownerId', v.organization_id, 'businessName', o.name, 'status', v.status,
   'contactName', c.contact_name, 'phone', iam.mask_phone(c.phone), 'city', v.city,
   'submittedAt', operations.admin_ts(v.submitted_at), 'reviewedAt', operations.admin_ts(v.reviewed_at),
   'reason', v.decision_reason,
   'submittedBy', jsonb_build_object('id', u.id, 'displayName', u.display_name),
   'reviewedBy', CASE WHEN rv.id IS NULL THEN NULL ELSE jsonb_build_object('id', rv.id, 'displayName', rv.display_name) END,
   'documents', (SELECT count(*) FROM organization.verification_documents d WHERE d.organization_id=v.organization_id AND d.request_id=v.id))
 FROM organization.verification_requests v
 JOIN organization.organizations o ON o.id=v.organization_id
 LEFT JOIN iam.users u ON u.id=v.submitted_by
 LEFT JOIN iam.users rv ON rv.id=v.reviewed_by
 LEFT JOIN LATERAL (SELECT contact_name, phone FROM organization.contacts x WHERE x.organization_id=v.organization_id ORDER BY x.id LIMIT 1) c ON true
 WHERE v.id=r
$$;

-- Ground verification: latest decision, else PENDING (owner-created) or UNREVIEWED (seeded catalogue).
CREATE FUNCTION organization.adm_ground_verification(o uuid, g uuid) RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE(
   (SELECT status FROM venue.ground_verifications WHERE organization_id=o AND ground_id=g ORDER BY reviewed_at DESC NULLS LAST, id LIMIT 1),
   (SELECT CASE WHEN created_by IS NULL THEN 'UNREVIEWED' ELSE 'PENDING' END FROM venue.grounds WHERE organization_id=o AND id=g))
$$;

-- The full-ground price the booking engine reads: the current highest-priority rule of the first live area.
CREATE FUNCTION organization.adm_ground_price(o uuid, g uuid) RETURNS bigint
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT pr.amount_minor FROM venue.playing_areas a
 JOIN venue.price_rules pr ON pr.organization_id=a.organization_id AND pr.area_id=a.id
   AND pr.starts_at <= clock_timestamp() AND (pr.ends_at IS NULL OR pr.ends_at > clock_timestamp())
 WHERE a.organization_id=o AND a.ground_id=g AND a.retired_at IS NULL
 ORDER BY a.sort_order NULLS LAST, a.name, pr.priority DESC, pr.starts_at DESC LIMIT 1
$$;

CREATE FUNCTION organization.adm_ground_city(o uuid, g uuid) RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT ci.name FROM venue.ground_addresses ga JOIN master.cities ci ON ci.id=ga.city_id
 WHERE ga.organization_id=o AND ga.ground_id=g LIMIT 1
$$;

CREATE FUNCTION organization.adm_ground_json(o uuid, g uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', gr.id, 'name', gr.name, 'owner', jsonb_build_object('id', org.id, 'name', org.name),
   'city', organization.adm_ground_city(o, g), 'location', gr.location, 'active', gr.active,
   'verification', organization.adm_ground_verification(o, g),
   'source', CASE WHEN gr.created_by IS NULL THEN 'CATALOGUE' ELSE 'OWNER' END,
   'areas', (SELECT count(*) FROM venue.playing_areas a WHERE a.organization_id=o AND a.ground_id=g AND a.retired_at IS NULL),
   'fullMinor', organization.adm_ground_price(o, g),
   'facilities', to_jsonb(gr.facility_labels), 'imageLabels', to_jsonb(gr.image_labels),
   'updatedAt', operations.admin_ts(gr.updated_at))
 FROM venue.grounds gr JOIN organization.organizations org ON org.id=gr.organization_id
 WHERE gr.organization_id=o AND gr.id=g
$$;

-- Ground ids are UUIDs and unique in practice; the primary key is (organization_id, id).
CREATE FUNCTION organization.adm_ground_org(g uuid) RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE o uuid;
BEGIN
 SELECT organization_id INTO o FROM venue.grounds WHERE id=g LIMIT 1;
 IF o IS NULL THEN RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002'; END IF;
 RETURN o;
END $$;

CREATE FUNCTION organization.adm_block_json(o uuid, b uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'id', m.id, 'ground', jsonb_build_object('id', g.id, 'name', g.name), 'area', jsonb_build_object('id', a.id, 'name', a.name),
   'startsAt', operations.admin_ts(lower(m.period)), 'endsAt', operations.admin_ts(upper(m.period)),
   'kind', m.kind, 'reason', m.reason, 'releasedAt', operations.admin_ts(m.released_at),
   'createdBy', CASE WHEN u.id IS NULL THEN NULL ELSE jsonb_build_object('id', u.id, 'displayName', u.display_name) END)
 FROM reservation.maintenance_blocks m
 JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
 JOIN venue.playing_areas a ON a.organization_id=x.organization_id AND a.id=x.area_id
 JOIN venue.grounds g ON g.organization_id=a.organization_id AND g.id=a.ground_id
 LEFT JOIN iam.users u ON u.id=m.created_by
 WHERE m.organization_id=o AND m.id=b
$$;

CREATE FUNCTION organization.adm_reason(r text, required boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE v text := NULLIF(btrim(r), '');
BEGIN
 IF (required AND v IS NULL) OR length(v) NOT BETWEEN 3 AND 300 THEN
   RAISE EXCEPTION 'A reason of 3 to 300 characters is required' USING ERRCODE='22023';
 END IF;
 RETURN v;
END $$;

-- 4. Owner gateways (ADM-020–028) ----------------------------------------------------------

-- ADM-020 / ADM-028. p_status: APPROVED, SUSPENDED, UNVERIFIED, or NULL for all three.
CREATE FUNCTION organization.admin_owners(p_status text, p_q text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:view'); pat text := organization.adm_like(p_q); total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 IF p_status IS NOT NULL AND p_status NOT IN ('APPROVED','SUSPENDED','UNVERIFIED') THEN
   RAISE EXCEPTION 'invalid status' USING ERRCODE='22023';
 END IF;
 WITH o AS (
   SELECT org.id, org.name, organization.adm_owner_status(org.id) AS status
   FROM organization.organizations org
   WHERE pat IS NULL OR lower(org.name) LIKE pat OR org.id::text = lower(btrim(p_q))
      OR EXISTS (SELECT 1 FROM organization.contacts c WHERE c.organization_id=org.id
                 AND (lower(c.contact_name) LIKE pat OR c.phone LIKE pat))
 ), f AS (
   SELECT * FROM o WHERE CASE WHEN p_status IS NULL THEN status IN ('APPROVED','SUSPENDED','UNVERIFIED') ELSE status=p_status END
 )
 SELECT (SELECT count(*) FROM f),
        (SELECT jsonb_agg(organization.adm_owner_json(id) ORDER BY lower(name), id)
         FROM (SELECT * FROM f ORDER BY lower(name), id LIMIT p_limit OFFSET p_offset) p)
 INTO total, items;
 RETURN organization.adm_page(total, p_limit, p_offset, items);
END $$;

-- ADM-025 / ADM-026. Full contact details; the view is audited.
CREATE FUNCTION organization.admin_owner(p_owner uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:view'); r jsonb;
BEGIN
 IF NOT EXISTS (SELECT 1 FROM organization.organizations WHERE id=p_owner) THEN RETURN NULL; END IF;
 SELECT organization.adm_owner_json(p_owner) || jsonb_build_object(
   'contacts', COALESCE((SELECT jsonb_agg(jsonb_build_object('name', c.contact_name, 'phone', c.phone) ORDER BY c.id)
                         FROM organization.contacts c WHERE c.organization_id=p_owner), '[]'::jsonb),
   'settings', (SELECT jsonb_build_object('timezone', s.timezone, 'currency', s.currency)
                FROM organization.settings s WHERE s.organization_id=p_owner ORDER BY s.id LIMIT 1),
   'addresses', COALESCE((SELECT jsonb_agg(to_jsonb(ad) - 'organization_id' - 'id') FROM organization.addresses ad
                          WHERE ad.organization_id=p_owner), '[]'::jsonb),
   'members', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                  'id', m.id, 'userId', u.id, 'displayName', u.display_name, 'status', m.status,
                  'roles', COALESCE((SELECT jsonb_agg(r.code ORDER BY r.code) FROM organization.member_roles mr
                                     JOIN iam.roles r ON r.id=mr.role_id
                                     WHERE mr.organization_id=m.organization_id AND mr.member_id=m.id), '[]'::jsonb))
                  ORDER BY u.display_name, m.id)
                FROM organization.members m JOIN iam.users u ON u.id=m.user_id WHERE m.organization_id=p_owner), '[]'::jsonb),
   'groundList', COALESCE((SELECT jsonb_agg(organization.adm_ground_json(p_owner, g.id) ORDER BY g.name, g.id)
                           FROM venue.grounds g WHERE g.organization_id=p_owner), '[]'::jsonb),
   'history', COALESCE((SELECT jsonb_agg(jsonb_build_object('status', h.status, 'at', operations.admin_ts(h.changed_at),
                                 'by', u.display_name) ORDER BY h.changed_at DESC, h.id)
                        FROM organization.status_history h LEFT JOIN iam.users u ON u.id=h.changed_by
                        WHERE h.organization_id=p_owner), '[]'::jsonb),
   'payoutAccounts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'maskedAccount', p.masked_account, 'status', p.status))
                               FROM finance.payout_accounts p WHERE p.organization_id=p_owner), '[]'::jsonb))
 INTO r;
 r := jsonb_set(r, '{phone}', COALESCE(to_jsonb((SELECT c.phone FROM organization.contacts c WHERE c.organization_id=p_owner ORDER BY c.id LIMIT 1)), 'null'::jsonb));
 PERFORM operations.admin_audit(a, 'admin.owner_viewed', 'organization.organizations', p_owner, '{}'::jsonb);
 RETURN r;
END $$;

-- ADM-021. p_status: PENDING (default view), APPROVED, REJECTED, SUSPENDED, or NULL for all.
CREATE FUNCTION organization.admin_applications(p_status text, p_q text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:view'); pat text := organization.adm_like(p_q); total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 IF p_status IS NOT NULL AND p_status NOT IN ('PENDING','APPROVED','REJECTED','SUSPENDED') THEN
   RAISE EXCEPTION 'invalid status' USING ERRCODE='22023';
 END IF;
 WITH f AS (
   SELECT v.id, v.submitted_at FROM organization.verification_requests v
   JOIN organization.organizations o ON o.id=v.organization_id
   WHERE (p_status IS NULL OR v.status=p_status)
     AND (pat IS NULL OR lower(o.name) LIKE pat OR lower(COALESCE(v.city, '')) LIKE pat OR v.id::text = lower(btrim(p_q))
          OR EXISTS (SELECT 1 FROM organization.contacts c WHERE c.organization_id=v.organization_id
                     AND (lower(c.contact_name) LIKE pat OR c.phone LIKE pat)))
 )
 SELECT (SELECT count(*) FROM f),
        (SELECT jsonb_agg(organization.adm_application_json(id) ORDER BY submitted_at, id)
         FROM (SELECT * FROM f ORDER BY submitted_at, id LIMIT p_limit OFFSET p_offset) p)
 INTO total, items;
 RETURN organization.adm_page(total, p_limit, p_offset, items);
END $$;

-- ADM-022 / ADM-023. Full phone, history and KYC documents; the view is audited.
CREATE FUNCTION organization.admin_application(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:view'); v record; r jsonb;
BEGIN
 SELECT * INTO v FROM organization.verification_requests WHERE id=p_id;
 IF NOT FOUND THEN RETURN NULL; END IF;
 r := organization.adm_application_json(p_id) || jsonb_build_object(
   'phone', (SELECT c.phone FROM organization.contacts c WHERE c.organization_id=v.organization_id ORDER BY c.id LIMIT 1),
   'selfSubmitted', v.submitted_by = a,
   'canDecide', iam.admin_can(a, 'owners:verify') AND v.submitted_by <> a,
   'history', COALESCE((SELECT jsonb_agg(jsonb_build_object('status', h.status, 'at', operations.admin_ts(h.changed_at),
                                 'by', u.display_name) ORDER BY h.changed_at DESC, h.id)
                        FROM organization.status_history h LEFT JOIN iam.users u ON u.id=h.changed_by
                        WHERE h.organization_id=v.organization_id), '[]'::jsonb),
   'documentList', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'type', dt.code, 'typeName', dt.name, 'fileId', d.file_id) ORDER BY dt.name, d.id)
                             FROM organization.verification_documents d JOIN master.document_types dt ON dt.id=d.document_type_id
                             WHERE d.organization_id=v.organization_id AND d.request_id=v.id), '[]'::jsonb));
 PERFORM operations.admin_audit(a, 'admin.owner_application_viewed', 'organization.verification_requests', p_id, '{}'::jsonb);
 RETURN r;
END $$;

-- ADM-024. Transitions: PENDING→APPROVED|REJECTED, APPROVED→SUSPENDED, SUSPENDED→APPROVED (reinstate).
-- Reject and suspend need a reason. Nobody decides their own application.
CREATE FUNCTION organization.admin_application_decide(p_id uuid, p_decision text, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:verify'); v record; member uuid; reason text;
BEGIN
 SELECT * INTO v FROM organization.verification_requests WHERE id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Application not found' USING ERRCODE='P0002'; END IF;
 IF v.submitted_by = a THEN RAISE EXCEPTION 'You cannot decide your own application' USING ERRCODE='42501'; END IF;
 IF (v.status, p_decision) NOT IN (('PENDING','APPROVED'), ('PENDING','REJECTED'), ('APPROVED','SUSPENDED'), ('SUSPENDED','APPROVED')) THEN
   RAISE EXCEPTION 'This application is % and cannot be changed to %', v.status, p_decision USING ERRCODE='55000';
 END IF;
 reason := organization.adm_reason(p_reason, p_decision IN ('REJECTED','SUSPENDED'));
 UPDATE organization.verification_requests
 SET status=p_decision, decision_reason=reason, reviewed_by=a, reviewed_at=clock_timestamp()
 WHERE organization_id=v.organization_id AND id=v.id;
 INSERT INTO organization.status_history(id, organization_id, status, changed_by, changed_at)
 VALUES (gen_random_uuid(), v.organization_id, p_decision, a, clock_timestamp());
 IF p_decision='APPROVED' THEN
   UPDATE organization.members SET status='ACTIVE'
   WHERE organization_id=v.organization_id AND user_id=v.submitted_by AND status='SUSPENDED';
   IF NOT EXISTS (SELECT 1 FROM organization.members WHERE organization_id=v.organization_id AND user_id=v.submitted_by) THEN
     member := gen_random_uuid();
     INSERT INTO organization.members(id, organization_id, user_id, status) VALUES (member, v.organization_id, v.submitted_by, 'ACTIVE');
     INSERT INTO organization.member_roles(id, organization_id, member_id, role_id)
     SELECT gen_random_uuid(), v.organization_id, member, id FROM iam.roles WHERE code='OWNER';
   END IF;
 ELSIF p_decision='SUSPENDED' THEN
   UPDATE organization.members SET status='SUSPENDED'
   WHERE organization_id=v.organization_id AND user_id=v.submitted_by AND status='ACTIVE';
 END IF;
 PERFORM operations.admin_audit(a, 'admin.owner_application_decided', 'organization.verification_requests', p_id,
   jsonb_build_object('from', v.status, 'to', p_decision, 'reason', reason));
 RETURN organization.adm_application_json(p_id);
END $$;

-- ADM-027. Read-only: payouts and settlements stay disabled.
CREATE FUNCTION organization.admin_payout_accounts(p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('owners:verify'); total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 SELECT count(*) INTO total FROM finance.payout_accounts WHERE p_status IS NULL OR status=p_status;
 SELECT jsonb_agg(x ORDER BY x->>'ownerName', x->>'id') INTO items FROM (
   SELECT jsonb_build_object('id', p.id, 'owner', jsonb_build_object('id', o.id, 'name', o.name),
                             'maskedAccount', p.masked_account, 'status', p.status) AS x
   FROM finance.payout_accounts p JOIN organization.organizations o ON o.id=p.organization_id
   WHERE p_status IS NULL OR p.status=p_status
   ORDER BY o.name, p.id LIMIT p_limit OFFSET p_offset) s;
 RETURN organization.adm_page(total, p_limit, p_offset, items);
END $$;

-- 5. Ground gateways (ADM-029–040) ---------------------------------------------------------

-- ADM-029 / 030 / 033 / 040. p_view: ALL, PENDING (awaiting verification), INACTIVE, IMAGES (has image labels).
-- p_verification narrows by verification status.
CREATE FUNCTION organization.admin_grounds(p_view text, p_q text, p_verification text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:view'); pat text := organization.adm_like(p_q); total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 IF p_view NOT IN ('ALL','PENDING','INACTIVE','IMAGES')
    OR (p_verification IS NOT NULL AND p_verification NOT IN ('PENDING','APPROVED','REJECTED','UNREVIEWED')) THEN
   RAISE EXCEPTION 'invalid filter' USING ERRCODE='22023';
 END IF;
 WITH g AS (
   SELECT gr.organization_id AS o, gr.id, gr.name, gr.updated_at, gr.created_by,
          organization.adm_ground_verification(gr.organization_id, gr.id) AS ver
   FROM venue.grounds gr JOIN organization.organizations org ON org.id=gr.organization_id
   WHERE (pat IS NULL OR lower(gr.name) LIKE pat OR lower(COALESCE(gr.location, '')) LIKE pat OR lower(org.name) LIKE pat
          OR gr.id::text = lower(btrim(p_q)))
     AND (p_view <> 'INACTIVE' OR NOT gr.active)
     AND (p_view <> 'IMAGES' OR cardinality(gr.image_labels) > 0)
 ), f AS (
   SELECT * FROM g WHERE (p_view <> 'PENDING' OR ver='PENDING') AND (p_verification IS NULL OR ver=p_verification)
 )
 SELECT (SELECT count(*) FROM f),
        (SELECT jsonb_agg(organization.adm_ground_json(o, id) ORDER BY ord)
         FROM (SELECT o, id, row_number() OVER (ORDER BY
                 CASE WHEN p_view='PENDING' THEN COALESCE(updated_at, '-infinity') END ASC,
                 lower(name), id) AS ord
               FROM f ORDER BY ord LIMIT p_limit OFFSET p_offset) p)
 INTO total, items;
 RETURN organization.adm_page(total, p_limit, p_offset, items);
END $$;

-- ADM-031 (and the data for 032, 034, 035, 037).
CREATE FUNCTION organization.admin_ground(p_ground uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:view'); o uuid;
BEGIN
 SELECT organization_id INTO o FROM venue.grounds WHERE id=p_ground LIMIT 1;
 IF o IS NULL THEN RETURN NULL; END IF;
 RETURN organization.adm_ground_json(o, p_ground) || jsonb_build_object(
   'areaList', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'id', pa.id, 'name', COALESCE(pa.name, 'Playing area'), 'sortOrder', pa.sort_order,
        'retired', pa.retired_at IS NOT NULL,
        'resources', (SELECT count(*) FROM venue.area_resources x WHERE x.organization_id=o AND x.area_id=pa.id),
        'priceMinor', (SELECT pr.amount_minor FROM venue.price_rules pr WHERE pr.organization_id=o AND pr.area_id=pa.id
                         AND pr.starts_at <= clock_timestamp() AND (pr.ends_at IS NULL OR pr.ends_at > clock_timestamp())
                       ORDER BY pr.priority DESC, pr.starts_at DESC LIMIT 1),
        'formats', COALESCE((SELECT jsonb_agg(f.code ORDER BY f.code) FROM venue.area_match_formats x
                             JOIN master.match_formats f ON f.id=x.format_id WHERE x.organization_id=o AND x.area_id=pa.id), '[]'::jsonb),
        'upcomingBookings', (SELECT count(*) FROM reservation.bookings b JOIN reservation.match_sessions s
                               ON s.organization_id=b.organization_id AND s.id=b.session_id
                             WHERE b.organization_id=o AND s.area_id=pa.id AND upper(s.period) > clock_timestamp()
                               AND b.status IN ('PENDING_PAYMENT','CONFIRMED')))
        ORDER BY pa.sort_order NULLS LAST, pa.name, pa.id)
      FROM venue.playing_areas pa WHERE pa.organization_id=o AND pa.ground_id=p_ground), '[]'::jsonb),
   'hours', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'weekday', d.wd,
        'opens', (SELECT extract(hour FROM min(h.opens_at))::int FROM venue.operating_hours h JOIN venue.playing_areas pa
                    ON pa.organization_id=h.organization_id AND pa.id=h.area_id
                  WHERE h.organization_id=o AND pa.ground_id=p_ground AND pa.retired_at IS NULL AND h.weekday=d.wd),
        'closes', (SELECT CASE WHEN max(h.closes_at)='24:00'::time THEN 24 ELSE extract(hour FROM max(h.closes_at))::int END
                   FROM venue.operating_hours h JOIN venue.playing_areas pa ON pa.organization_id=h.organization_id AND pa.id=h.area_id
                   WHERE h.organization_id=o AND pa.ground_id=p_ground AND pa.retired_at IS NULL AND h.weekday=d.wd))
        ORDER BY d.wd) FROM generate_series(0, 6) AS d(wd)), '[]'::jsonb),
   'verifications', COALESCE((SELECT jsonb_agg(jsonb_build_object('status', v.status, 'reason', v.reason,
          'at', operations.admin_ts(v.reviewed_at), 'by', u.display_name) ORDER BY v.reviewed_at DESC, v.id)
        FROM venue.ground_verifications v LEFT JOIN iam.users u ON u.id=v.reviewer_id
        WHERE v.organization_id=o AND v.ground_id=p_ground), '[]'::jsonb),
   'closures', COALESCE((SELECT jsonb_agg(organization.adm_block_json(o, m.id) ORDER BY lower(m.period), m.id)
        FROM reservation.maintenance_blocks m JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
        JOIN venue.playing_areas pa ON pa.organization_id=x.organization_id AND pa.id=x.area_id
        WHERE m.organization_id=o AND pa.ground_id=p_ground AND m.released_at IS NULL AND upper(m.period) > clock_timestamp()), '[]'::jsonb),
   'canVerify', iam.admin_can(a, 'grounds:verify'), 'canManage', iam.admin_can(a, 'grounds:manage'));
END $$;

-- ADM-032. A decision must change the status. Rejecting deactivates the ground.
CREATE FUNCTION organization.admin_ground_verify(p_ground uuid, p_decision text, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:verify'); o uuid := organization.adm_ground_org(p_ground); cur text; reason text; gr record;
BEGIN
 SELECT * INTO gr FROM venue.grounds WHERE organization_id=o AND id=p_ground FOR UPDATE;
 IF p_decision NOT IN ('APPROVED','REJECTED') THEN RAISE EXCEPTION 'invalid decision' USING ERRCODE='22023'; END IF;
 IF gr.created_by = a THEN RAISE EXCEPTION 'You cannot verify your own ground' USING ERRCODE='42501'; END IF;
 cur := organization.adm_ground_verification(o, p_ground);
 IF cur = p_decision THEN RAISE EXCEPTION 'This ground is already %', p_decision USING ERRCODE='55000'; END IF;
 reason := organization.adm_reason(p_reason, p_decision='REJECTED');
 INSERT INTO venue.ground_verifications(id, organization_id, ground_id, reviewer_id, status, reviewed_at, reason)
 VALUES (gen_random_uuid(), o, p_ground, a, p_decision, clock_timestamp(), reason);
 IF p_decision='REJECTED' AND gr.active THEN
   UPDATE venue.grounds SET active=false, updated_at=clock_timestamp() WHERE organization_id=o AND id=p_ground;
 END IF;
 PERFORM operations.admin_audit(a, 'admin.ground_verified', 'venue.grounds', p_ground,
   jsonb_build_object('from', cur, 'to', p_decision, 'reason', reason, 'deactivated', p_decision='REJECTED' AND gr.active));
 RETURN organization.adm_ground_json(o, p_ground);
END $$;

-- ADM-040. Activate or deactivate a ground. Deactivating hides it from customers; existing bookings stay.
CREATE FUNCTION organization.admin_ground_active(p_ground uuid, p_active boolean, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); o uuid := organization.adm_ground_org(p_ground); gr record; reason text;
BEGIN
 SELECT * INTO gr FROM venue.grounds WHERE organization_id=o AND id=p_ground FOR UPDATE;
 IF p_active IS NULL OR gr.active = p_active THEN
   RAISE EXCEPTION 'This ground is already %', CASE WHEN gr.active THEN 'active' ELSE 'inactive' END USING ERRCODE='55000';
 END IF;
 IF p_active AND organization.adm_ground_verification(o, p_ground) = 'REJECTED' THEN
   RAISE EXCEPTION 'A rejected ground must be approved before it is activated' USING ERRCODE='55000';
 END IF;
 reason := organization.adm_reason(p_reason, NOT p_active);
 UPDATE venue.grounds SET active=p_active, updated_at=clock_timestamp() WHERE organization_id=o AND id=p_ground;
 PERFORM operations.admin_audit(a, CASE WHEN p_active THEN 'admin.ground_activated' ELSE 'admin.ground_deactivated' END,
   'venue.grounds', p_ground, jsonb_build_object('reason', reason));
 RETURN organization.adm_ground_json(o, p_ground);
END $$;

-- ADM-033. Remove an image label (real images are not stored yet).
CREATE FUNCTION organization.admin_ground_image_remove(p_ground uuid, p_label text, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:verify'); o uuid := organization.adm_ground_org(p_ground); reason text;
BEGIN
 reason := organization.adm_reason(p_reason, true);
 UPDATE venue.grounds SET image_labels=array_remove(image_labels, p_label), updated_at=clock_timestamp()
 WHERE organization_id=o AND id=p_ground AND p_label = ANY(image_labels);
 IF NOT FOUND THEN RAISE EXCEPTION 'Image not found' USING ERRCODE='P0002'; END IF;
 PERFORM operations.admin_audit(a, 'admin.ground_image_removed', 'venue.grounds', p_ground,
   jsonb_build_object('label', p_label, 'reason', reason));
 RETURN organization.adm_ground_json(o, p_ground);
END $$;

-- ADM-035. Replace the facility labels (1–40 characters each, at most 20, no duplicates).
CREATE FUNCTION organization.admin_ground_facilities(p_ground uuid, p_labels text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); o uuid := organization.adm_ground_org(p_ground); clean text[]; old text[];
BEGIN
 SELECT COALESCE(array_agg(DISTINCT btrim(l) ORDER BY btrim(l)), '{}') INTO clean FROM unnest(COALESCE(p_labels, '{}')) l WHERE btrim(l) <> '';
 IF cardinality(clean) > 20 OR EXISTS (SELECT 1 FROM unnest(clean) l WHERE length(l) > 40) THEN
   RAISE EXCEPTION 'At most 20 facilities of up to 40 characters' USING ERRCODE='22023';
 END IF;
 SELECT facility_labels INTO old FROM venue.grounds WHERE organization_id=o AND id=p_ground FOR UPDATE;
 UPDATE venue.grounds SET facility_labels=clean, updated_at=clock_timestamp() WHERE organization_id=o AND id=p_ground;
 PERFORM operations.admin_audit(a, 'admin.ground_facilities_changed', 'venue.grounds', p_ground,
   jsonb_build_object('from', to_jsonb(old), 'to', to_jsonb(clean)));
 RETURN organization.adm_ground_json(o, p_ground);
END $$;

-- ADM-034. Rename a playing area (unique among the ground's live areas).
CREATE FUNCTION organization.admin_area_rename(p_ground uuid, p_area uuid, p_name text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); o uuid := organization.adm_ground_org(p_ground); n text := btrim(p_name); old text;
BEGIN
 IF n IS NULL OR length(n) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Name must be 1 to 80 characters' USING ERRCODE='22023'; END IF;
 SELECT name INTO old FROM venue.playing_areas WHERE organization_id=o AND ground_id=p_ground AND id=p_area FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Playing area not found' USING ERRCODE='P0002'; END IF;
 IF EXISTS (SELECT 1 FROM venue.playing_areas WHERE organization_id=o AND ground_id=p_ground AND id<>p_area
            AND retired_at IS NULL AND lower(name)=lower(n)) THEN
   RAISE EXCEPTION 'Another playing area already has this name' USING ERRCODE='23505';
 END IF;
 UPDATE venue.playing_areas SET name=n WHERE organization_id=o AND id=p_area;
 PERFORM operations.admin_audit(a, 'admin.ground_area_renamed', 'venue.playing_areas', p_area,
   jsonb_build_object('groundId', p_ground, 'from', old, 'to', n));
 RETURN organization.admin_ground(p_ground);
END $$;

-- ADM-037. p_hours: [{weekday 0–6 (0 = Sunday), opens 0–23, closes 1–24} | {weekday, closed: true}].
-- Applies to every live playing area of the ground. Existing bookings are not moved.
CREATE FUNCTION organization.admin_ground_hours(p_ground uuid, p_hours jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); o uuid := organization.adm_ground_org(p_ground); h jsonb; wd int; op int; cl int;
BEGIN
 IF jsonb_typeof(p_hours) <> 'array' OR jsonb_array_length(p_hours) NOT BETWEEN 1 AND 7 THEN
   RAISE EXCEPTION 'invalid hours' USING ERRCODE='22023';
 END IF;
 PERFORM reservation.lock_inventory(o);
 FOR h IN SELECT * FROM jsonb_array_elements(p_hours) LOOP
   wd := (h->>'weekday')::int;
   IF wd IS NULL OR wd NOT BETWEEN 0 AND 6 THEN RAISE EXCEPTION 'invalid weekday' USING ERRCODE='22023'; END IF;
   DELETE FROM venue.operating_hours x USING venue.playing_areas pa
   WHERE x.organization_id=o AND pa.organization_id=o AND pa.id=x.area_id AND pa.ground_id=p_ground
     AND pa.retired_at IS NULL AND x.weekday=wd;
   IF COALESCE((h->>'closed')::boolean, false) THEN CONTINUE; END IF;
   op := (h->>'opens')::int; cl := (h->>'closes')::int;
   IF op IS NULL OR cl IS NULL OR op NOT BETWEEN 0 AND 23 OR cl NOT BETWEEN 1 AND 24 OR op >= cl THEN
     RAISE EXCEPTION 'Opening hour must be before closing hour' USING ERRCODE='22023';
   END IF;
   INSERT INTO venue.operating_hours(id, organization_id, area_id, weekday, opens_at, closes_at)
   SELECT gen_random_uuid(), o, pa.id, wd, make_time(op, 0, 0), CASE WHEN cl=24 THEN '24:00'::time ELSE make_time(cl, 0, 0) END
   FROM venue.playing_areas pa WHERE pa.organization_id=o AND pa.ground_id=p_ground AND pa.retired_at IS NULL;
 END LOOP;
 UPDATE venue.grounds SET updated_at=clock_timestamp() WHERE organization_id=o AND id=p_ground;
 PERFORM operations.admin_audit(a, 'admin.ground_hours_changed', 'venue.grounds', p_ground, jsonb_build_object('hours', p_hours));
 RETURN organization.admin_ground(p_ground);
END $$;

-- ADM-038. p_view: UPCOMING (not released, not ended), PAST, RELEASED, ALL. p_ground narrows to one ground.
CREATE FUNCTION organization.admin_closures(p_view text, p_ground uuid, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 IF p_view NOT IN ('UPCOMING','PAST','RELEASED','ALL') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 WITH f AS (
   SELECT m.organization_id AS o, m.id, m.period FROM reservation.maintenance_blocks m
   JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
   JOIN venue.playing_areas pa ON pa.organization_id=x.organization_id AND pa.id=x.area_id
   WHERE (p_ground IS NULL OR pa.ground_id=p_ground)
     AND CASE p_view WHEN 'UPCOMING' THEN m.released_at IS NULL AND upper(m.period) > clock_timestamp()
                     WHEN 'PAST' THEN m.released_at IS NULL AND upper(m.period) <= clock_timestamp()
                     WHEN 'RELEASED' THEN m.released_at IS NOT NULL
                     ELSE true END
 )
 SELECT (SELECT count(*) FROM f),
        (SELECT jsonb_agg(organization.adm_block_json(o, id) ORDER BY ord)
         FROM (SELECT o, id, row_number() OVER (ORDER BY
                 CASE WHEN p_view='UPCOMING' THEN lower(period) END ASC, lower(period) DESC, id) AS ord
               FROM f ORDER BY ord LIMIT p_limit OFFSET p_offset) p)
 INTO total, items;
 RETURN organization.adm_page(total, p_limit, p_offset, items);
END $$;

-- ADM-038. Close every live playing area of a ground for a period. Refused (23P01) when a booking or
-- another closure overlaps; reservation.guard_maintenance enforces it.
CREATE FUNCTION organization.admin_closure_create(p_ground uuid, p_from timestamptz, p_to timestamptz, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); o uuid := organization.adm_ground_org(p_ground); reason text;
        p tstzrange; ids uuid[] := '{}'; r record; b uuid;
BEGIN
 reason := organization.adm_reason(p_reason, true);
 IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_from <= clock_timestamp() OR p_to - p_from > interval '90 days' THEN
   RAISE EXCEPTION 'A closure must start in the future and last up to 90 days' USING ERRCODE='22023';
 END IF;
 p := tstzrange(p_from, p_to, '[)');
 FOR r IN SELECT x.resource_id FROM venue.playing_areas pa
          JOIN venue.area_resources x ON x.organization_id=pa.organization_id AND x.area_id=pa.id
          WHERE pa.organization_id=o AND pa.ground_id=p_ground AND pa.retired_at IS NULL ORDER BY x.resource_id LOOP
   b := gen_random_uuid();
   BEGIN
     INSERT INTO reservation.maintenance_blocks(id, organization_id, resource_id, period, reason, kind, created_by)
     VALUES (b, o, r.resource_id, p, reason, 'MAINTENANCE', a);
   EXCEPTION WHEN exclusion_violation THEN
     RAISE EXCEPTION 'A booking or another closure overlaps this period' USING ERRCODE='23P01';
   END;
   ids := ids || b;
 END LOOP;
 IF cardinality(ids) = 0 THEN RAISE EXCEPTION 'This ground has no playing areas to close' USING ERRCODE='55000'; END IF;
 PERFORM operations.admin_audit(a, 'admin.ground_closure_created', 'venue.grounds', p_ground,
   jsonb_build_object('from', operations.admin_ts(p_from), 'to', operations.admin_ts(p_to), 'reason', reason, 'blocks', to_jsonb(ids)));
 RETURN COALESCE((SELECT jsonb_agg(organization.adm_block_json(o, id)) FROM unnest(ids) id), '[]'::jsonb);
END $$;

CREATE FUNCTION organization.admin_closure_release(p_block uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:manage'); m record;
BEGIN
 SELECT * INTO m FROM reservation.maintenance_blocks WHERE id=p_block LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'Closure not found' USING ERRCODE='P0002'; END IF;
 IF m.released_at IS NOT NULL THEN RAISE EXCEPTION 'This closure is already released' USING ERRCODE='55000'; END IF;
 UPDATE reservation.maintenance_blocks SET released_at=clock_timestamp() WHERE organization_id=m.organization_id AND id=p_block;
 PERFORM operations.admin_audit(a, 'admin.ground_closure_released', 'reservation.maintenance_blocks', p_block,
   jsonb_build_object('kind', m.kind, 'reason', m.reason));
 RETURN organization.adm_block_json(m.organization_id, p_block);
END $$;

-- ADM-039. One ground, one day (Asia/Kolkata): opening hours, bookings and closures per playing area.
CREATE FUNCTION organization.admin_ground_calendar(p_ground uuid, p_day date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:view'); o uuid := organization.adm_ground_org(p_ground);
        w tstzrange := tstzrange(p_day::timestamp AT TIME ZONE 'Asia/Kolkata', (p_day + 1)::timestamp AT TIME ZONE 'Asia/Kolkata', '[)');
BEGIN
 IF p_day IS NULL THEN RAISE EXCEPTION 'invalid day' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('ground', jsonb_build_object('id', p_ground, 'name', (SELECT name FROM venue.grounds WHERE organization_id=o AND id=p_ground)),
   'day', p_day::text,
   'areas', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'id', pa.id, 'name', COALESCE(pa.name, 'Playing area'),
      'opens', (SELECT extract(hour FROM h.opens_at)::int FROM venue.operating_hours h WHERE h.organization_id=o AND h.area_id=pa.id AND h.weekday=extract(dow FROM p_day) LIMIT 1),
      'closes', (SELECT CASE WHEN h.closes_at='24:00'::time THEN 24 ELSE extract(hour FROM h.closes_at)::int END FROM venue.operating_hours h WHERE h.organization_id=o AND h.area_id=pa.id AND h.weekday=extract(dow FROM p_day) LIMIT 1),
      'entries', COALESCE((SELECT jsonb_agg(e ORDER BY e->>'startsAt') FROM (
         SELECT jsonb_build_object('kind', 'BOOKING', 'id', b.id, 'status', b.status,
                  'startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)),
                  'label', u.display_name) AS e
         FROM reservation.bookings b JOIN reservation.match_sessions s ON s.organization_id=b.organization_id AND s.id=b.session_id
         JOIN iam.users u ON u.id=b.user_id
         WHERE b.organization_id=o AND s.area_id=pa.id AND s.period && w AND b.status IN ('PENDING_PAYMENT','CONFIRMED','COMPLETED')
         UNION ALL
         SELECT DISTINCT ON (m.id) jsonb_build_object('kind', 'CLOSURE', 'id', m.id, 'status', m.kind,
                  'startsAt', operations.admin_ts(lower(m.period)), 'endsAt', operations.admin_ts(upper(m.period)), 'label', m.reason)
         FROM reservation.maintenance_blocks m JOIN venue.area_resources x ON x.organization_id=m.organization_id AND x.resource_id=m.resource_id
         WHERE m.organization_id=o AND x.area_id=pa.id AND m.released_at IS NULL AND m.period && w) q), '[]'::jsonb))
      ORDER BY pa.sort_order NULLS LAST, pa.name, pa.id)
     FROM venue.playing_areas pa WHERE pa.organization_id=o AND pa.ground_id=p_ground AND pa.retired_at IS NULL), '[]'::jsonb));
END $$;

-- ADM-036. Active grounds with their full-ground price against the platform median.
-- Outlier: more than 50% above or below the median. p_flag: ALL or OUTLIERS.
CREATE FUNCTION organization.admin_pricing(p_flag text, p_q text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('grounds:verify'); pat text := organization.adm_like(p_q); med numeric; total bigint; items jsonb;
BEGIN
 PERFORM organization.adm_limits(p_limit, p_offset);
 IF p_flag NOT IN ('ALL','OUTLIERS') THEN RAISE EXCEPTION 'invalid filter' USING ERRCODE='22023'; END IF;
 SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY organization.adm_ground_price(g.organization_id, g.id)) INTO med
 FROM venue.grounds g WHERE g.active;
 WITH p AS (
   SELECT g.id, g.name, org.name AS owner, organization.adm_ground_price(g.organization_id, g.id) AS price
   FROM venue.grounds g JOIN organization.organizations org ON org.id=g.organization_id
   WHERE g.active AND (pat IS NULL OR lower(g.name) LIKE pat OR lower(org.name) LIKE pat)
 ), f AS (
   SELECT *, CASE WHEN med IS NULL OR med = 0 OR price IS NULL THEN NULL ELSE round((price - med) * 100 / med)::int END AS dev FROM p
 ), g AS (
   SELECT *, price IS NULL OR abs(dev) > 50 AS outlier FROM f
 ), h AS (SELECT * FROM g WHERE p_flag='ALL' OR outlier)
 SELECT (SELECT count(*) FROM h),
        (SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'owner', owner, 'fullMinor', price,
                  'deviationPercent', dev, 'outlier', outlier) ORDER BY ord)
         FROM (SELECT *, row_number() OVER (ORDER BY abs(COALESCE(dev, 100000)) DESC, lower(name), id) AS ord
               FROM h ORDER BY ord LIMIT p_limit OFFSET p_offset) q)
 INTO total, items;
 RETURN organization.adm_page(total, p_limit, p_offset, items) || jsonb_build_object('medianMinor', round(med)::bigint);
END $$;

-- 6. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['organization.adm_page(bigint,int,int,jsonb)','organization.adm_limits(int,int)','organization.adm_like(text)',
   'organization.adm_owner_status(uuid)','organization.adm_owner_json(uuid)','organization.adm_application_json(uuid)',
   'organization.adm_ground_verification(uuid,uuid)','organization.adm_ground_price(uuid,uuid)','organization.adm_ground_city(uuid,uuid)',
   'organization.adm_ground_json(uuid,uuid)','organization.adm_ground_org(uuid)','organization.adm_block_json(uuid,uuid)',
   'organization.adm_reason(text,boolean)'];
 gateways text[] := ARRAY['organization.admin_owners(text,text,int,int)','organization.admin_owner(uuid)',
   'organization.admin_applications(text,text,int,int)','organization.admin_application(uuid)',
   'organization.admin_application_decide(uuid,text,text)','organization.admin_payout_accounts(text,int,int)',
   'organization.admin_grounds(text,text,text,int,int)','organization.admin_ground(uuid)',
   'organization.admin_ground_verify(uuid,text,text)','organization.admin_ground_active(uuid,boolean,text)',
   'organization.admin_ground_image_remove(uuid,text,text)','organization.admin_ground_facilities(uuid,text[])',
   'organization.admin_area_rename(uuid,uuid,text)','organization.admin_ground_hours(uuid,jsonb)',
   'organization.admin_closures(text,uuid,int,int)','organization.admin_closure_create(uuid,timestamptz,timestamptz,text)',
   'organization.admin_closure_release(uuid)','organization.admin_ground_calendar(uuid,date)',
   'organization.admin_pricing(text,text,int,int)'];
BEGIN
 FOREACH f IN ARRAY helpers || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_partner_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
