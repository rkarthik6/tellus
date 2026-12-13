-- Migration 0037: admin web phase 9, marketing and content (ADM-075–082).
--
-- Gateways operations.mkt_* (and operations.admin_notifications) are SECURITY DEFINER, owned by the new
-- NOLOGIN role pitchgo_engagement_owner. Each starts with iam.admin_require(permission) (0024): reads need
-- marketing:view, writes need marketing:manage, and every write is audited through operations.admin_audit.
--
-- Nothing here reaches customers. The mobile app and the booking engine read none of these tables:
--   * promotions (engagement.promotions) and banners (promotions of kind BANNER): create, schedule, end;
--   * coupons (engagement.coupons): created but NOT redeemable. No code path reads coupons and this role has
--     no write privilege on engagement.coupon_redemptions; redemption waits for the payments release gate;
--   * announcements (communication.announcements): create, schedule, end; a scheduled one not yet started
--     is withdrawn (deleted, with its content kept in the audit log);
--   * featured grounds, campaigns and FAQs: new admin-owned tables (additive). Campaigns are drafts only:
--     their status can only be DRAFT or ARCHIVED, so nothing is ever sent;
--   * terms and privacy (compliance.legal_documents): read-only. A version needs its stored document file
--     (file_id NOT NULL) and uploads are not available yet, so no version is added here;
--   * push notifications (communication.notifications / deliveries, columns of 0034): read-only, with the
--     rules agreed with project-5f (masked phone, UNKNOWN shown as needs review, estimated cost labelled
--     estimated, booking reference 'DEMO-' || booking_id). No retry or send.
--
-- Errors: 42501 forbidden, P0002 not found, 55000 stale version or wrong state, 22023 invalid input,
-- 23505 duplicate, 23P01 overlapping featured window.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_engagement_owner') THEN
   CREATE ROLE pitchgo_engagement_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_engagement_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_engagement_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_engagement_owner') THEN
   RAISE EXCEPTION 'pitchgo_engagement_owner must have no members';
 END IF;
END $$;

-- 1. New tables (admin-owned; the app does not read them) ------------------------------------
CREATE TABLE engagement.featured_grounds (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  position integer NOT NULL CHECK (position BETWEEN 1 AND 100),
  headline text CHECK (length(headline) BETWEEN 2 AND 120),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz,
  created_by uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES iam.users(id),
  updated_at timestamptz NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  PRIMARY KEY (id),
  FOREIGN KEY (organization_id, ground_id) REFERENCES venue.grounds (organization_id, id),
  CHECK (ends_at >= starts_at),
  -- A ground is featured at most once at any time. An entry ended before it started has an empty window.
  EXCLUDE USING gist (organization_id WITH =, ground_id WITH =, tstzrange(starts_at, ends_at) WITH &&)
);
CREATE INDEX ix_featured_grounds_fk1 ON engagement.featured_grounds (created_by);
CREATE INDEX ix_featured_grounds_fk2 ON engagement.featured_grounds (updated_by);

CREATE TABLE engagement.campaigns (
  id uuid NOT NULL,
  name text NOT NULL CHECK (length(name) BETWEEN 3 AND 80),
  channel text NOT NULL CHECK (channel IN ('PUSH','EMAIL','SMS','WHATSAPP')),
  audience text NOT NULL CHECK (audience IN ('ALL_CUSTOMERS','RECENT_BOOKERS','LAPSED_CUSTOMERS','CITY')),
  city_id uuid REFERENCES master.cities(id),
  title text NOT NULL CHECK (length(title) BETWEEN 3 AND 80),
  body text NOT NULL CHECK (length(body) BETWEEN 5 AND 1000),
  planned_for timestamptz,
  -- Drafts only: there is deliberately no SCHEDULED or SENT status.
  status text NOT NULL CHECK (status IN ('DRAFT','ARCHIVED')),
  created_by uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES iam.users(id),
  updated_at timestamptz NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  PRIMARY KEY (id),
  CHECK ((audience = 'CITY') = (city_id IS NOT NULL))
);
CREATE INDEX ix_campaigns_fk1 ON engagement.campaigns (city_id);
CREATE INDEX ix_campaigns_fk2 ON engagement.campaigns (created_by);
CREATE INDEX ix_campaigns_fk3 ON engagement.campaigns (updated_by);

CREATE TABLE engagement.faqs (
  id uuid NOT NULL,
  audience text NOT NULL CHECK (audience IN ('CUSTOMER','OWNER')),
  category text NOT NULL CHECK (length(category) BETWEEN 2 AND 40),
  question text NOT NULL CHECK (length(question) BETWEEN 5 AND 200),
  answer text NOT NULL CHECK (length(answer) BETWEEN 5 AND 2000),
  position integer NOT NULL CHECK (position BETWEEN 1 AND 1000),
  status text NOT NULL CHECK (status IN ('DRAFT','PUBLISHED','ARCHIVED')),
  created_by uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES iam.users(id),
  updated_at timestamptz NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  PRIMARY KEY (id),
  UNIQUE (audience, question)
);
CREATE INDEX ix_faqs_fk1 ON engagement.faqs (created_by);
CREATE INDEX ix_faqs_fk2 ON engagement.faqs (updated_by);

ALTER TABLE engagement.featured_grounds ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.featured_grounds FORCE ROW LEVEL SECURITY;
ALTER TABLE engagement.campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.campaigns FORCE ROW LEVEL SECURITY;
ALTER TABLE engagement.faqs ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.faqs FORCE ROW LEVEL SECURITY;

-- 2. Privileges of the gateway owner --------------------------------------------------------
GRANT USAGE ON SCHEMA operations, engagement, communication, compliance, organization, venue, iam, master TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(position, headline, ends_at, updated_by, updated_at, version) ON engagement.featured_grounds TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(name, channel, audience, city_id, title, body, planned_for, status, updated_by, updated_at, version)
  ON engagement.campaigns TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(audience, category, question, answer, position, status, updated_by, updated_at, version)
  ON engagement.faqs TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(status, ends_at) ON engagement.promotions TO pitchgo_engagement_owner;
GRANT SELECT, INSERT ON engagement.coupons TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(ends_at), DELETE ON communication.announcements TO pitchgo_engagement_owner;
GRANT SELECT ON engagement.coupon_redemptions, communication.notifications, communication.deliveries,
  compliance.legal_documents, compliance.terms_acceptances, operations.files, organization.organizations,
  venue.grounds, iam.users, master.cities TO pitchgo_engagement_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['engagement.featured_grounds','engagement.campaigns','engagement.faqs','engagement.promotions',
   'engagement.coupons','communication.announcements'] LOOP
   EXECUTE format('CREATE POLICY engagement_owner_all ON %s FOR ALL TO pitchgo_engagement_owner USING (true) WITH CHECK (true)', t);
 END LOOP;
 FOREACH t IN ARRAY ARRAY['engagement.coupon_redemptions','communication.notifications','communication.deliveries',
   'compliance.legal_documents','compliance.terms_acceptances','operations.files','organization.organizations',
   'venue.grounds','iam.users','master.cities'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY engagement_owner_read ON %s FOR SELECT TO pitchgo_engagement_owner USING (true)', t);
   END IF;
 END LOOP;
END $$;

GRANT EXECUTE ON FUNCTION iam.admin_require(text), iam.admin_can(uuid,text), operations.admin_audit(uuid,text,text,uuid,jsonb),
  operations.admin_ts(timestamptz), iam.mask_phone(text) TO pitchgo_engagement_owner;

-- 3. Helpers ---------------------------------------------------------------------------------
CREATE FUNCTION operations.mkt_text(v text, lo int, hi int, what text) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE t text := NULLIF(btrim(v), '');
BEGIN
 IF t IS NULL OR length(t) NOT BETWEEN lo AND hi THEN
   RAISE EXCEPTION '% must be % to % characters', what, lo, hi USING ERRCODE='22023';
 END IF;
 RETURN t;
END $$;

-- Display state from the window: SCHEDULED, LIVE or ENDED.
CREATE FUNCTION operations.mkt_state(p_starts timestamptz, p_ends timestamptz, p_now timestamptz) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_ends IS NOT NULL AND (p_ends <= p_now OR p_ends <= p_starts) THEN 'ENDED' WHEN p_starts > p_now THEN 'SCHEDULED' ELSE 'LIVE' END
$$;

CREATE FUNCTION operations.mkt_page_limit(p_limit int) RETURNS int LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT least(greatest(COALESCE(p_limit, 25), 1), 100)
$$;

CREATE FUNCTION operations.mkt_promotion_json(p engagement.promotions, p_now timestamptz) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', p.id, 'owner', jsonb_build_object('id', o.id, 'name', o.name),
   'title', p.title, 'kind', p.kind, 'status', p.status,
   'state', CASE WHEN p.status IN ('ENDED','CANCELLED') THEN p.status ELSE operations.mkt_state(p.starts_at, p.ends_at, p_now) END,
   'startsAt', operations.admin_ts(p.starts_at), 'endsAt', operations.admin_ts(p.ends_at),
   'hasBanner', p.banner_file_id IS NOT NULL,
   'coupons', (SELECT count(*) FROM engagement.coupons c WHERE c.organization_id=p.organization_id AND c.promotion_id=p.id))
 FROM organization.organizations o WHERE o.id = p.organization_id
$$;

-- 4. Owners, promotions and banners (ADM-075, 078) -------------------------------------------

-- Owner picker for a new promotion: organizations with at least one ground, by owner or ground name.
CREATE FUNCTION operations.mkt_owners(p_q text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); needle text := lower(NULLIF(btrim(p_q), ''));
BEGIN
 IF length(needle) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'grounds', n) ORDER BY name, id)
   FROM (SELECT o.id, o.name, count(g.id) AS n FROM organization.organizations o
         JOIN venue.grounds g ON g.organization_id = o.id
         WHERE needle IS NULL OR strpos(lower(o.name), needle) > 0
            OR EXISTS (SELECT 1 FROM venue.grounds x WHERE x.organization_id = o.id AND strpos(lower(x.name), needle) > 0)
         GROUP BY o.id, o.name ORDER BY o.name, o.id LIMIT 20) x), '[]'::jsonb);
END $$;

-- p_kind: OFFER (ADM-078) or BANNER (ADM-075); NULL for both. p_state: SCHEDULED, LIVE, ENDED (incl. cancelled).
CREATE FUNCTION operations.mkt_promotions(p_kind text, p_state text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view'); now_ts timestamptz := clock_timestamp();
        lim int := operations.mkt_page_limit(p_limit); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_kind IS NOT NULL AND p_kind NOT IN ('OFFER','BANNER') THEN RAISE EXCEPTION 'invalid kind' USING ERRCODE='22023'; END IF;
 IF p_state IS NOT NULL AND p_state NOT IN ('SCHEDULED','LIVE','ENDED') THEN RAISE EXCEPTION 'invalid state' USING ERRCODE='22023'; END IF;
 RETURN (WITH rows AS (
   SELECT operations.mkt_promotion_json(p, now_ts) AS j, p.starts_at, p.id FROM engagement.promotions p
   WHERE p_kind IS NULL OR p.kind = p_kind
 ), filtered AS (
   SELECT * FROM rows WHERE p_state IS NULL OR (CASE WHEN j->>'state' IN ('ENDED','CANCELLED') THEN 'ENDED' ELSE j->>'state' END) = p_state
 )
 SELECT jsonb_build_object('total', (SELECT count(*) FROM filtered), 'limit', lim, 'offset', off,
   'canManage', iam.admin_can(a, 'marketing:manage'),
   'items', COALESCE((SELECT jsonb_agg(j ORDER BY starts_at DESC, id)
                      FROM (SELECT * FROM filtered ORDER BY starts_at DESC, id LIMIT lim OFFSET off) pg), '[]'::jsonb)));
END $$;

CREATE FUNCTION operations.mkt_promotion_create(p_org uuid, p_title text, p_kind text, p_starts timestamptz, p_ends timestamptz) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); t text := operations.mkt_text(p_title, 3, 80, 'Title');
        v_id uuid := gen_random_uuid(); now_ts timestamptz := clock_timestamp(); p engagement.promotions;
BEGIN
 IF p_kind IS NULL OR p_kind NOT IN ('OFFER','BANNER') THEN RAISE EXCEPTION 'Kind must be an offer or a banner' USING ERRCODE='22023'; END IF;
 IF p_starts IS NULL OR p_ends IS NULL OR p_ends <= p_starts THEN RAISE EXCEPTION 'The end must be after the start' USING ERRCODE='22023'; END IF;
 IF p_ends <= now_ts THEN RAISE EXCEPTION 'The end must be in the future' USING ERRCODE='22023'; END IF;
 IF p_ends - p_starts > interval '366 days' THEN RAISE EXCEPTION 'A promotion can run for at most a year' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS (SELECT 1 FROM organization.organizations WHERE id = p_org) THEN RAISE EXCEPTION 'Owner not found' USING ERRCODE='P0002'; END IF;
 INSERT INTO engagement.promotions(id, organization_id, title, kind, starts_at, ends_at, status)
 VALUES (v_id, p_org, t, p_kind, p_starts, p_ends, 'SCHEDULED') RETURNING * INTO p;
 PERFORM operations.admin_audit(a, 'admin.promotion_created', 'engagement.promotions', v_id,
   jsonb_build_object('organizationId', p_org, 'title', t, 'kind', p_kind, 'startsAt', p_starts, 'endsAt', p_ends));
 RETURN operations.mkt_promotion_json(p, now_ts);
END $$;

-- End a live promotion now, or cancel one that has not started. Ended or cancelled ones are final.
CREATE FUNCTION operations.mkt_promotion_end(p_id uuid, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp(); p engagement.promotions;
        r text := NULLIF(btrim(p_reason), ''); next text;
BEGIN
 IF length(r) > 300 THEN RAISE EXCEPTION 'Reason must be up to 300 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO p FROM engagement.promotions WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Promotion not found' USING ERRCODE='P0002'; END IF;
 IF p.status IN ('ENDED','CANCELLED') OR p.ends_at <= now_ts THEN RAISE EXCEPTION 'This promotion has already ended' USING ERRCODE='55000'; END IF;
 IF p.starts_at >= now_ts THEN
   next := 'CANCELLED';
   UPDATE engagement.promotions SET status = next WHERE organization_id = p.organization_id AND id = p.id RETURNING * INTO p;
 ELSE
   next := 'ENDED';
   UPDATE engagement.promotions SET status = next, ends_at = now_ts WHERE organization_id = p.organization_id AND id = p.id RETURNING * INTO p;
 END IF;
 PERFORM operations.admin_audit(a, 'admin.promotion_' || lower(next), 'engagement.promotions', p.id, jsonb_build_object('reason', r));
 RETURN operations.mkt_promotion_json(p, now_ts);
END $$;

-- 5. Coupons (ADM-077). Created, never redeemable here. -------------------------------------
CREATE FUNCTION operations.mkt_coupons(p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view'); now_ts timestamptz := clock_timestamp();
        lim int := operations.mkt_page_limit(p_limit); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 RETURN jsonb_build_object('total', (SELECT count(*) FROM engagement.coupons), 'limit', lim, 'offset', off,
   'canManage', iam.admin_can(a, 'marketing:manage'),
   'redeemable', false,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'discountBps', c.discount_bps,
        'usageLimit', c.usage_limit, 'redeemable', false,
        'redemptions', (SELECT count(*) FROM engagement.coupon_redemptions r WHERE r.organization_id=c.organization_id AND r.coupon_id=c.id),
        'promotion', operations.mkt_promotion_json(p, now_ts)) ORDER BY c.code)
      FROM (SELECT * FROM engagement.coupons c ORDER BY c.code LIMIT lim OFFSET off) c
      JOIN engagement.promotions p ON p.organization_id=c.organization_id AND p.id=c.promotion_id), '[]'::jsonb));
END $$;

CREATE FUNCTION operations.mkt_coupon_create(p_promotion uuid, p_code text, p_discount_bps int, p_usage_limit int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp(); p engagement.promotions;
        code text := upper(btrim(p_code)); v_id uuid := gen_random_uuid();
BEGIN
 IF code IS NULL OR code !~ '^[A-Z0-9]{4,20}$' THEN RAISE EXCEPTION 'Code must be 4 to 20 capital letters or digits' USING ERRCODE='22023'; END IF;
 IF p_discount_bps IS NULL OR p_discount_bps NOT BETWEEN 100 AND 5000 THEN RAISE EXCEPTION 'Discount must be 1%% to 50%%' USING ERRCODE='22023'; END IF;
 IF p_usage_limit IS NULL OR p_usage_limit NOT BETWEEN 1 AND 100000 THEN RAISE EXCEPTION 'Usage limit must be 1 to 100000' USING ERRCODE='22023'; END IF;
 SELECT * INTO p FROM engagement.promotions WHERE id = p_promotion;
 IF NOT FOUND THEN RAISE EXCEPTION 'Promotion not found' USING ERRCODE='P0002'; END IF;
 IF p.kind <> 'OFFER' THEN RAISE EXCEPTION 'Coupons belong to an offer, not a banner' USING ERRCODE='22023'; END IF;
 IF p.status IN ('ENDED','CANCELLED') OR p.ends_at <= now_ts THEN RAISE EXCEPTION 'This promotion has ended' USING ERRCODE='55000'; END IF;
 BEGIN
   INSERT INTO engagement.coupons(id, organization_id, promotion_id, code, discount_bps, usage_limit)
   VALUES (v_id, p.organization_id, p.id, code, p_discount_bps, p_usage_limit);
 EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'This owner already has a coupon with this code' USING ERRCODE='23505';
 END;
 PERFORM operations.admin_audit(a, 'admin.coupon_created', 'engagement.coupons', v_id,
   jsonb_build_object('promotionId', p.id, 'code', code, 'discountBps', p_discount_bps, 'usageLimit', p_usage_limit, 'redeemable', false));
 RETURN jsonb_build_object('id', v_id, 'code', code, 'discountBps', p_discount_bps, 'usageLimit', p_usage_limit,
   'redeemable', false, 'redemptions', 0, 'promotion', operations.mkt_promotion_json(p, now_ts));
END $$;

-- 6. Announcements (shown with banners, ADM-075) --------------------------------------------
CREATE FUNCTION operations.mkt_announcement_json(x communication.announcements, p_now timestamptz) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', x.id, 'title', x.title, 'body', x.body, 'startsAt', operations.admin_ts(x.starts_at),
   'endsAt', operations.admin_ts(x.ends_at), 'state', operations.mkt_state(x.starts_at, x.ends_at, p_now))
$$;

CREATE FUNCTION operations.mkt_announcements() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view'); now_ts timestamptz := clock_timestamp();
BEGIN
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'marketing:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.mkt_announcement_json(x, now_ts) ORDER BY x.starts_at DESC, x.id)
                      FROM (SELECT * FROM communication.announcements ORDER BY starts_at DESC, id LIMIT 200) x), '[]'::jsonb));
END $$;

CREATE FUNCTION operations.mkt_announcement_create(p_title text, p_body text, p_starts timestamptz, p_ends timestamptz) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp();
        t text := operations.mkt_text(p_title, 3, 80, 'Title'); b text := operations.mkt_text(p_body, 5, 500, 'Message');
        x communication.announcements;
BEGIN
 IF p_starts IS NULL OR p_ends IS NULL OR p_ends <= p_starts THEN RAISE EXCEPTION 'The end must be after the start' USING ERRCODE='22023'; END IF;
 IF p_ends <= now_ts THEN RAISE EXCEPTION 'The end must be in the future' USING ERRCODE='22023'; END IF;
 INSERT INTO communication.announcements(id, title, body, starts_at, ends_at)
 VALUES (gen_random_uuid(), t, b, p_starts, p_ends) RETURNING * INTO x;
 PERFORM operations.admin_audit(a, 'admin.announcement_created', 'communication.announcements', x.id,
   jsonb_build_object('title', t, 'startsAt', p_starts, 'endsAt', p_ends));
 RETURN operations.mkt_announcement_json(x, now_ts);
END $$;

-- End a live announcement now; withdraw (delete) one that has not started. The audit keeps the content.
CREATE FUNCTION operations.mkt_announcement_end(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp(); x communication.announcements;
BEGIN
 SELECT * INTO x FROM communication.announcements WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Announcement not found' USING ERRCODE='P0002'; END IF;
 IF x.ends_at <= now_ts THEN RAISE EXCEPTION 'This announcement has already ended' USING ERRCODE='55000'; END IF;
 IF x.starts_at >= now_ts THEN
   DELETE FROM communication.announcements WHERE id = x.id;
   PERFORM operations.admin_audit(a, 'admin.announcement_withdrawn', 'communication.announcements', x.id,
     jsonb_build_object('title', x.title, 'body', x.body, 'startsAt', x.starts_at, 'endsAt', x.ends_at));
   RETURN operations.mkt_announcement_json(x, now_ts) || jsonb_build_object('state', 'WITHDRAWN');
 END IF;
 UPDATE communication.announcements SET ends_at = now_ts WHERE id = x.id RETURNING * INTO x;
 PERFORM operations.admin_audit(a, 'admin.announcement_ended', 'communication.announcements', x.id, '{}'::jsonb);
 RETURN operations.mkt_announcement_json(x, now_ts);
END $$;

-- 7. Featured grounds (ADM-076) -------------------------------------------------------------
CREATE FUNCTION operations.mkt_featured_json(f engagement.featured_grounds, p_now timestamptz) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', f.id, 'version', f.version, 'position', f.position, 'headline', f.headline,
   'ground', jsonb_build_object('id', g.id, 'name', g.name, 'active', g.active),
   'owner', jsonb_build_object('id', o.id, 'name', o.name),
   'startsAt', operations.admin_ts(f.starts_at), 'endsAt', operations.admin_ts(f.ends_at),
   'state', operations.mkt_state(f.starts_at, f.ends_at, p_now),
   'updatedAt', operations.admin_ts(f.updated_at), 'updatedBy', u.display_name)
 FROM venue.grounds g JOIN organization.organizations o ON o.id = g.organization_id
 LEFT JOIN iam.users u ON u.id = f.updated_by
 WHERE g.organization_id = f.organization_id AND g.id = f.ground_id
$$;

-- p_current: true = scheduled and live entries; false = ended ones.
CREATE FUNCTION operations.mkt_featured(p_current boolean) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view'); now_ts timestamptz := clock_timestamp();
BEGIN
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'marketing:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.mkt_featured_json(f, now_ts) ORDER BY f.position, f.starts_at, f.id)
      FROM (SELECT * FROM engagement.featured_grounds f
            WHERE (operations.mkt_state(f.starts_at, f.ends_at, now_ts) <> 'ENDED') = COALESCE(p_current, true)
            ORDER BY f.position, f.starts_at, f.id LIMIT 200) f), '[]'::jsonb));
END $$;

-- Create (p_id NULL: ground, position, headline, window) or change position, headline and end (p_version required).
CREATE FUNCTION operations.mkt_featured_save(p_id uuid, p_version int, p_ground uuid, p_position int, p_headline text,
                                             p_starts timestamptz, p_ends timestamptz) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp();
        h text := NULLIF(btrim(p_headline), ''); f engagement.featured_grounds; org uuid; n int;
BEGIN
 IF p_position IS NULL OR p_position NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Position must be 1 to 100' USING ERRCODE='22023'; END IF;
 IF h IS NOT NULL AND length(h) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION 'Headline must be 2 to 120 characters' USING ERRCODE='22023'; END IF;
 IF p_id IS NULL THEN
   IF p_starts IS NULL THEN RAISE EXCEPTION 'Choose when the ground is featured from' USING ERRCODE='22023'; END IF;
   IF p_ends IS NOT NULL AND (p_ends <= p_starts OR p_ends <= now_ts) THEN RAISE EXCEPTION 'The end must be after the start and in the future' USING ERRCODE='22023'; END IF;
   SELECT count(*), min(g.organization_id::text)::uuid INTO n, org FROM venue.grounds g WHERE g.id = p_ground;
   IF n = 0 THEN RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002'; END IF;
   IF n > 1 THEN RAISE EXCEPTION 'invalid ground' USING ERRCODE='22023'; END IF;
   BEGIN
     INSERT INTO engagement.featured_grounds(id, organization_id, ground_id, position, headline, starts_at, ends_at,
       created_by, created_at, updated_by, updated_at, version)
     VALUES (gen_random_uuid(), org, p_ground, p_position, h, p_starts, p_ends, a, now_ts, a, now_ts, 1) RETURNING * INTO f;
   EXCEPTION WHEN exclusion_violation THEN
     RAISE EXCEPTION 'This ground is already featured for part of that time' USING ERRCODE='23P01';
   END;
   PERFORM operations.admin_audit(a, 'admin.featured_ground_added', 'engagement.featured_grounds', f.id,
     jsonb_build_object('groundId', p_ground, 'position', p_position, 'startsAt', p_starts, 'endsAt', p_ends));
 ELSE
   SELECT * INTO f FROM engagement.featured_grounds WHERE id = p_id FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Featured entry not found' USING ERRCODE='P0002'; END IF;
   IF f.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this entry. Reload and try again' USING ERRCODE='55000'; END IF;
   IF operations.mkt_state(f.starts_at, f.ends_at, now_ts) = 'ENDED' THEN RAISE EXCEPTION 'This entry has ended' USING ERRCODE='55000'; END IF;
   IF p_ends IS NOT NULL AND (p_ends <= f.starts_at OR p_ends <= now_ts) THEN RAISE EXCEPTION 'The end must be after the start and in the future' USING ERRCODE='22023'; END IF;
   BEGIN
     UPDATE engagement.featured_grounds SET position = p_position, headline = h, ends_at = p_ends,
       updated_by = a, updated_at = now_ts, version = version + 1 WHERE id = f.id RETURNING * INTO f;
   EXCEPTION WHEN exclusion_violation THEN
     RAISE EXCEPTION 'This ground is already featured for part of that time' USING ERRCODE='23P01';
   END;
   PERFORM operations.admin_audit(a, 'admin.featured_ground_changed', 'engagement.featured_grounds', f.id,
     jsonb_build_object('position', p_position, 'headline', h, 'endsAt', p_ends));
 END IF;
 RETURN operations.mkt_featured_json(f, now_ts);
END $$;

-- Stop featuring now. An entry that has not started ends at its start (an empty window).
CREATE FUNCTION operations.mkt_featured_end(p_id uuid, p_version int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp(); f engagement.featured_grounds;
BEGIN
 SELECT * INTO f FROM engagement.featured_grounds WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Featured entry not found' USING ERRCODE='P0002'; END IF;
 IF f.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this entry. Reload and try again' USING ERRCODE='55000'; END IF;
 IF operations.mkt_state(f.starts_at, f.ends_at, now_ts) = 'ENDED' THEN RAISE EXCEPTION 'This entry has already ended' USING ERRCODE='55000'; END IF;
 UPDATE engagement.featured_grounds SET ends_at = greatest(f.starts_at, now_ts), updated_by = a, updated_at = now_ts, version = version + 1
 WHERE id = f.id RETURNING * INTO f;
 PERFORM operations.admin_audit(a, 'admin.featured_ground_ended', 'engagement.featured_grounds', f.id, '{}'::jsonb);
 RETURN operations.mkt_featured_json(f, now_ts);
END $$;

-- 8. Campaigns (ADM-079). Drafts only. ------------------------------------------------------
CREATE FUNCTION operations.mkt_campaign_json(c engagement.campaigns) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', c.id, 'version', c.version, 'name', c.name, 'channel', c.channel, 'audience', c.audience,
   'city', CASE WHEN c.city_id IS NULL THEN NULL ELSE (SELECT jsonb_build_object('id', ci.id, 'name', ci.name) FROM master.cities ci WHERE ci.id = c.city_id) END,
   'title', c.title, 'body', c.body, 'plannedFor', operations.admin_ts(c.planned_for), 'status', c.status,
   'createdAt', operations.admin_ts(c.created_at), 'updatedAt', operations.admin_ts(c.updated_at),
   'updatedBy', (SELECT display_name FROM iam.users WHERE id = c.updated_by))
$$;

CREATE FUNCTION operations.mkt_campaigns(p_status text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view');
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('DRAFT','ARCHIVED') THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'marketing:manage'), 'sendingEnabled', false,
   'cities', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM master.cities), '[]'::jsonb),
   'items', COALESCE((SELECT jsonb_agg(operations.mkt_campaign_json(c) ORDER BY c.updated_at DESC, c.id)
      FROM (SELECT * FROM engagement.campaigns WHERE p_status IS NULL OR status = p_status ORDER BY updated_at DESC, id LIMIT 200) c), '[]'::jsonb));
END $$;

-- Create (p_id NULL) or edit a draft (p_version = current). p_status: DRAFT, or ARCHIVED to archive.
CREATE FUNCTION operations.mkt_campaign_save(p_id uuid, p_version int, p_name text, p_channel text, p_audience text, p_city uuid,
                                             p_title text, p_body text, p_planned timestamptz, p_status text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp();
        nm text := operations.mkt_text(p_name, 3, 80, 'Name'); t text := operations.mkt_text(p_title, 3, 80, 'Title');
        b text := operations.mkt_text(p_body, 5, 1000, 'Message'); st text := COALESCE(p_status, 'DRAFT');
        c engagement.campaigns; city uuid := CASE WHEN p_audience = 'CITY' THEN p_city END;
BEGIN
 IF p_channel IS NULL OR p_channel NOT IN ('PUSH','EMAIL','SMS','WHATSAPP') THEN RAISE EXCEPTION 'Choose a channel' USING ERRCODE='22023'; END IF;
 IF p_audience IS NULL OR p_audience NOT IN ('ALL_CUSTOMERS','RECENT_BOOKERS','LAPSED_CUSTOMERS','CITY') THEN RAISE EXCEPTION 'Choose an audience' USING ERRCODE='22023'; END IF;
 IF st NOT IN ('DRAFT','ARCHIVED') THEN RAISE EXCEPTION 'Campaigns are drafts only; nothing is sent' USING ERRCODE='22023'; END IF;
 IF p_audience = 'CITY' AND NOT EXISTS (SELECT 1 FROM master.cities WHERE id = city) THEN RAISE EXCEPTION 'Choose a city' USING ERRCODE='22023'; END IF;
 IF p_id IS NULL THEN
   IF st <> 'DRAFT' THEN RAISE EXCEPTION 'New campaigns start as drafts' USING ERRCODE='22023'; END IF;
   INSERT INTO engagement.campaigns(id, name, channel, audience, city_id, title, body, planned_for, status, created_by, created_at, updated_by, updated_at, version)
   VALUES (gen_random_uuid(), nm, p_channel, p_audience, city, t, b, p_planned, 'DRAFT', a, now_ts, a, now_ts, 1) RETURNING * INTO c;
   PERFORM operations.admin_audit(a, 'admin.campaign_created', 'engagement.campaigns', c.id, jsonb_build_object('name', nm, 'channel', p_channel, 'audience', p_audience));
 ELSE
   SELECT * INTO c FROM engagement.campaigns WHERE id = p_id FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found' USING ERRCODE='P0002'; END IF;
   IF c.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this campaign. Reload and try again' USING ERRCODE='55000'; END IF;
   IF c.status = 'ARCHIVED' THEN RAISE EXCEPTION 'Archived campaigns cannot be changed' USING ERRCODE='55000'; END IF;
   UPDATE engagement.campaigns SET name = nm, channel = p_channel, audience = p_audience, city_id = city, title = t, body = b,
     planned_for = p_planned, status = st, updated_by = a, updated_at = now_ts, version = version + 1 WHERE id = c.id RETURNING * INTO c;
   PERFORM operations.admin_audit(a, CASE WHEN st = 'ARCHIVED' THEN 'admin.campaign_archived' ELSE 'admin.campaign_changed' END,
     'engagement.campaigns', c.id, jsonb_build_object('name', nm, 'channel', p_channel, 'audience', p_audience));
 END IF;
 RETURN operations.mkt_campaign_json(c);
END $$;

-- 9. FAQs (ADM-081) -------------------------------------------------------------------------
CREATE FUNCTION operations.mkt_faq_json(f engagement.faqs) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', f.id, 'version', f.version, 'audience', f.audience, 'category', f.category,
   'question', f.question, 'answer', f.answer, 'position', f.position, 'status', f.status,
   'updatedAt', operations.admin_ts(f.updated_at), 'updatedBy', (SELECT display_name FROM iam.users WHERE id = f.updated_by))
$$;

CREATE FUNCTION operations.mkt_faqs(p_audience text, p_status text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view');
BEGIN
 IF p_audience IS NOT NULL AND p_audience NOT IN ('CUSTOMER','OWNER') THEN RAISE EXCEPTION 'invalid audience' USING ERRCODE='22023'; END IF;
 IF p_status IS NOT NULL AND p_status NOT IN ('DRAFT','PUBLISHED','ARCHIVED') THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'marketing:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.mkt_faq_json(f) ORDER BY f.audience, f.position, f.question)
      FROM engagement.faqs f WHERE (p_audience IS NULL OR f.audience = p_audience)
        AND (CASE WHEN p_status IS NULL THEN f.status <> 'ARCHIVED' ELSE f.status = p_status END)), '[]'::jsonb));
END $$;

-- Create (p_id NULL) or edit (p_version = current). Archiving is status ARCHIVED; archived FAQs can be restored to a draft.
CREATE FUNCTION operations.mkt_faq_save(p_id uuid, p_version int, p_audience text, p_category text, p_question text,
                                        p_answer text, p_position int, p_status text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:manage'); now_ts timestamptz := clock_timestamp();
        cat text := operations.mkt_text(p_category, 2, 40, 'Category'); q text := operations.mkt_text(p_question, 5, 200, 'Question');
        ans text := operations.mkt_text(p_answer, 5, 2000, 'Answer'); st text := COALESCE(p_status, 'DRAFT'); f engagement.faqs;
BEGIN
 IF p_audience IS NULL OR p_audience NOT IN ('CUSTOMER','OWNER') THEN RAISE EXCEPTION 'Choose customers or ground owners' USING ERRCODE='22023'; END IF;
 IF st NOT IN ('DRAFT','PUBLISHED','ARCHIVED') THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 IF p_position IS NULL OR p_position NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Position must be 1 to 1000' USING ERRCODE='22023'; END IF;
 BEGIN
   IF p_id IS NULL THEN
     INSERT INTO engagement.faqs(id, audience, category, question, answer, position, status, created_by, created_at, updated_by, updated_at, version)
     VALUES (gen_random_uuid(), p_audience, cat, q, ans, p_position, st, a, now_ts, a, now_ts, 1) RETURNING * INTO f;
   ELSE
     SELECT * INTO f FROM engagement.faqs WHERE id = p_id FOR UPDATE;
     IF NOT FOUND THEN RAISE EXCEPTION 'FAQ not found' USING ERRCODE='P0002'; END IF;
     IF f.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this FAQ. Reload and try again' USING ERRCODE='55000'; END IF;
     UPDATE engagement.faqs SET audience = p_audience, category = cat, question = q, answer = ans, position = p_position, status = st,
       updated_by = a, updated_at = now_ts, version = version + 1 WHERE id = f.id RETURNING * INTO f;
   END IF;
 EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'This question already exists for that audience' USING ERRCODE='23505';
 END;
 PERFORM operations.admin_audit(a, CASE WHEN p_id IS NULL THEN 'admin.faq_created' WHEN st = 'ARCHIVED' THEN 'admin.faq_archived' ELSE 'admin.faq_changed' END,
   'engagement.faqs', f.id, jsonb_build_object('audience', p_audience, 'question', q, 'status', st));
 RETURN operations.mkt_faq_json(f);
END $$;

-- 10. Terms and privacy (ADM-082). Read-only. -------------------------------------------------
CREATE FUNCTION operations.mkt_legal_documents() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view'); now_ts timestamptz := clock_timestamp();
BEGIN
 RETURN COALESCE((
   WITH cur AS (
     SELECT DISTINCT ON (kind) id FROM compliance.legal_documents WHERE effective_at <= now_ts ORDER BY kind, effective_at DESC, id
   )
   SELECT jsonb_agg(jsonb_build_object('id', d.id, 'kind', d.kind, 'version', d.version,
       'effectiveAt', operations.admin_ts(d.effective_at),
       'state', CASE WHEN d.id IN (SELECT id FROM cur) THEN 'CURRENT' WHEN d.effective_at > now_ts THEN 'UPCOMING' ELSE 'SUPERSEDED' END,
       'acceptances', (SELECT count(*) FROM compliance.terms_acceptances t WHERE t.document_id = d.id),
       'file', jsonb_build_object('mimeType', f.mime_type, 'sizeBytes', f.size_bytes, 'scanStatus', f.scan_status))
     ORDER BY d.kind, d.effective_at DESC)
   FROM compliance.legal_documents d LEFT JOIN operations.files f ON f.id = d.file_id), '[]'::jsonb);
END $$;

-- 11. Push notifications (ADM-080). Read-only, rules agreed with project-5f. ---------------------
CREATE FUNCTION operations.admin_notifications(p_status text, p_channel text, p_query text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('marketing:view');
        q text := NULLIF(btrim(COALESCE(p_query, '')), ''); pattern text;
        lim int := operations.mkt_page_limit(p_limit); off int := greatest(COALESCE(p_offset, 0), 0);
        statuses text[] := ARRAY['PENDING','SENDING','UNKNOWN','ACCEPTED','SENT','DELIVERED','READ','FAILED','SKIPPED'];
BEGIN
 IF p_status IS NOT NULL AND NOT p_status = ANY (statuses) THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 IF p_channel IS NOT NULL AND p_channel !~ '^[A-Z_]{2,20}$' THEN RAISE EXCEPTION 'invalid channel' USING ERRCODE='22023'; END IF;
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
   PERFORM operations.admin_audit(a, 'admin.notifications_searched', 'communication.deliveries', NULL, jsonb_build_object('query', q));
 END IF;
 RETURN (WITH rows AS (
   SELECT d.*, n.event_type, n.title, n.body AS message, n.created_at AS notified_at, n.booking_id, n.user_id, u.display_name
   FROM communication.deliveries d
   JOIN communication.notifications n ON n.id = d.notification_id
   LEFT JOIN iam.users u ON u.id = n.user_id
   WHERE (p_channel IS NULL OR d.channel = p_channel)
     AND (pattern IS NULL OR n.title ILIKE pattern OR n.event_type ILIKE pattern OR u.display_name ILIKE pattern
          OR upper('DEMO-' || n.booking_id::text) = upper(q) OR n.booking_id::text = lower(q))
 ), filtered AS (SELECT * FROM rows WHERE p_status IS NULL OR status = p_status)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM filtered), 'limit', lim, 'offset', off,
   'counts', (SELECT jsonb_object_agg(s, (SELECT count(*) FROM rows r WHERE r.status = s)) FROM unnest(statuses) s),
   'estimatedCostMicros', (SELECT COALESCE(sum(estimated_cost_micros), 0) FROM filtered),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
       'id', p.id, 'channel', p.channel, 'status', p.status, 'needsReview', p.status = 'UNKNOWN',
       'attempts', p.attempts, 'errorCode', p.error_code, 'estimatedCostMicros', p.estimated_cost_micros,
       'recipient', iam.mask_phone(p.recipient_phone),
       'createdAt', operations.admin_ts(p.created_at), 'updatedAt', operations.admin_ts(p.updated_at),
       'sentAt', operations.admin_ts(p.sent_at), 'deliveredAt', operations.admin_ts(p.delivered_at), 'readAt', operations.admin_ts(p.read_at),
       'nextAttemptAt', operations.admin_ts(p.next_attempt_at),
       'notification', jsonb_build_object('id', p.notification_id, 'eventType', p.event_type, 'title', p.title, 'body', p.message,
          'createdAt', operations.admin_ts(p.notified_at),
          'bookingRef', CASE WHEN p.booking_id IS NULL THEN NULL ELSE 'DEMO-' || p.booking_id::text END,
          'customer', jsonb_build_object('id', p.user_id, 'displayName', COALESCE(p.display_name, 'Customer'))))
     ORDER BY p.created_at DESC, p.id)
     FROM (SELECT * FROM filtered ORDER BY created_at DESC, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

-- 12. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['operations.mkt_text(text,int,int,text)','operations.mkt_state(timestamptz,timestamptz,timestamptz)',
   'operations.mkt_page_limit(int)','operations.mkt_promotion_json(engagement.promotions,timestamptz)',
   'operations.mkt_announcement_json(communication.announcements,timestamptz)',
   'operations.mkt_featured_json(engagement.featured_grounds,timestamptz)','operations.mkt_campaign_json(engagement.campaigns)',
   'operations.mkt_faq_json(engagement.faqs)'];
 gateways text[] := ARRAY['operations.mkt_owners(text)','operations.mkt_promotions(text,text,int,int)',
   'operations.mkt_promotion_create(uuid,text,text,timestamptz,timestamptz)','operations.mkt_promotion_end(uuid,text)',
   'operations.mkt_coupons(int,int)','operations.mkt_coupon_create(uuid,text,int,int)',
   'operations.mkt_announcements()','operations.mkt_announcement_create(text,text,timestamptz,timestamptz)',
   'operations.mkt_announcement_end(uuid)','operations.mkt_featured(boolean)',
   'operations.mkt_featured_save(uuid,int,uuid,int,text,timestamptz,timestamptz)','operations.mkt_featured_end(uuid,int)',
   'operations.mkt_campaigns(text)','operations.mkt_campaign_save(uuid,int,text,text,text,uuid,text,text,timestamptz,text)',
   'operations.mkt_faqs(text,text)','operations.mkt_faq_save(uuid,int,text,text,text,text,int,text)',
   'operations.mkt_legal_documents()','operations.admin_notifications(text,text,text,int,int)'];
BEGIN
 FOREACH f IN ARRAY helpers || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_engagement_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
