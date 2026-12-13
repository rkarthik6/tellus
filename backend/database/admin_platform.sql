-- Migration 0030: admin web, master data (ADM-066–074) and system settings (ADM-109–116).
--
-- Gateways operations.platform_* are SECURITY DEFINER, owned by the new NOLOGIN role pitchgo_platform_owner.
-- Each starts with iam.admin_require(permission) (0024) and audits writes through operations.admin_audit.
--
-- Master data: create and rename only. Codes are immutable because the booking engine and the app match
-- on them (TENNIS, LEATHER, T10, ...). Nothing is deleted. Cancellation policies (ADM-073) are a read-only
-- view of the per-ground refund tiers in venue.booking_policies / cancellation_rules: they move money and
-- are changed through owner policy versions, not here.
-- Settings: key/value settings with optimistic versioning, feature flags, notification templates with
-- versions, job/outbox/webhook health, and maintenance mode. operations.platform_maintenance_state() is the
-- only function the API calls without an admin session; it returns { enabled, message }.
--
-- Errors: 42501 forbidden, P0002 not found, 55000 stale version, 22023 invalid input, 23505 duplicate.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_platform_owner') THEN
   CREATE ROLE pitchgo_platform_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_platform_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_platform_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_platform_owner') THEN
   RAISE EXCEPTION 'pitchgo_platform_owner must have no members';
 END IF;
END $$;

-- 1. Tables and columns ----------------------------------------------------------------------
CREATE TABLE master.localities (
  id uuid NOT NULL,
  city_id uuid NOT NULL REFERENCES master.cities(id),
  name text NOT NULL CHECK (length(name) BETWEEN 2 AND 80),
  PRIMARY KEY (id),
  UNIQUE (city_id, name)
);
ALTER TABLE master.localities ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.localities FORCE ROW LEVEL SECURITY;

ALTER TABLE operations.feature_flags
  ADD COLUMN description text CHECK (length(description) <= 200),
  ADD COLUMN updated_at timestamptz,
  ADD COLUMN updated_by uuid REFERENCES iam.users(id);
ALTER TABLE operations.system_settings
  ADD COLUMN updated_at timestamptz,
  ADD COLUMN updated_by uuid REFERENCES iam.users(id);

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA master, operations, communication, finance, venue, iam, public TO pitchgo_platform_owner;
GRANT SELECT, INSERT, UPDATE(name) ON master.countries, master.states, master.cities, master.localities,
  master.ball_types, master.facility_types TO pitchgo_platform_owner;
GRANT SELECT, INSERT, UPDATE(name, overs) ON master.match_formats TO pitchgo_platform_owner;
GRANT SELECT, INSERT, UPDATE(name, rate_bps) ON master.tax_categories TO pitchgo_platform_owner;
GRANT SELECT ON venue.booking_policies, venue.cancellation_rules, venue.grounds TO pitchgo_platform_owner;
GRANT SELECT ON iam.users TO pitchgo_platform_owner;  -- display names of whoever changed a setting
GRANT SELECT, INSERT, UPDATE(value, version, updated_at, updated_by) ON operations.system_settings TO pitchgo_platform_owner;
GRANT SELECT, INSERT, UPDATE(enabled, description, updated_at, updated_by) ON operations.feature_flags TO pitchgo_platform_owner;
GRANT SELECT, INSERT ON communication.templates, communication.template_versions TO pitchgo_platform_owner;
GRANT SELECT ON operations.jobs, operations.job_attempts, operations.outbox_events, finance.provider_webhook_inbox,
  public.alembic_version TO pitchgo_platform_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['master.countries','master.states','master.cities','master.localities','master.ball_types',
   'master.facility_types','master.match_formats','master.tax_categories','venue.booking_policies','venue.cancellation_rules',
   'venue.grounds','iam.users','operations.system_settings','operations.feature_flags','communication.templates',
   'communication.template_versions','operations.jobs','operations.job_attempts','operations.outbox_events',
   'finance.provider_webhook_inbox'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY platform_owner_all ON %s FOR ALL TO pitchgo_platform_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
END $$;

GRANT EXECUTE ON FUNCTION iam.admin_require(text), iam.admin_can(uuid,text), operations.admin_audit(uuid,text,text,uuid,jsonb),
  operations.admin_ts(timestamptz) TO pitchgo_platform_owner;

-- 3. Helpers --------------------------------------------------------------------------------
CREATE FUNCTION operations.platform_text(v text, lo int, hi int, what text) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE t text := NULLIF(btrim(v), '');
BEGIN
 IF t IS NULL OR length(t) NOT BETWEEN lo AND hi THEN
   RAISE EXCEPTION '% must be % to % characters', what, lo, hi USING ERRCODE='22023';
 END IF;
 RETURN t;
END $$;

CREATE FUNCTION operations.platform_code(v text) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE t text := upper(btrim(v));
BEGIN
 IF t IS NULL OR t !~ '^[A-Z][A-Z0-9_]{1,29}$' THEN
   RAISE EXCEPTION 'Code must be 2 to 30 capital letters, digits or underscores, starting with a letter' USING ERRCODE='22023';
 END IF;
 RETURN t;
END $$;

-- Which permission guards each kind. Tax is finance configuration.
CREATE FUNCTION operations.platform_master_permission(p_kind text, p_write boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF p_kind NOT IN ('countries','states','cities','localities','ball_types','match_formats','facility_types','tax_categories') THEN
   RAISE EXCEPTION 'invalid master data kind' USING ERRCODE='22023';
 END IF;
 RETURN CASE WHEN p_kind='tax_categories' THEN 'finance:configure' WHEN p_write THEN 'masters:manage' ELSE 'masters:view' END;
END $$;

CREATE FUNCTION operations.platform_master_rows(p_kind text) RETURNS SETOF jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
BEGIN
 CASE p_kind
 WHEN 'countries' THEN RETURN QUERY SELECT jsonb_build_object('id', id, 'code', code, 'name', name,
     'children', (SELECT count(*) FROM master.states s WHERE s.country_id=c.id)) FROM master.countries c;
 WHEN 'states' THEN RETURN QUERY SELECT jsonb_build_object('id', s.id, 'code', s.code, 'name', s.name,
     'parent', jsonb_build_object('id', c.id, 'name', c.name),
     'children', (SELECT count(*) FROM master.cities x WHERE x.state_id=s.id))
   FROM master.states s JOIN master.countries c ON c.id=s.country_id;
 WHEN 'cities' THEN RETURN QUERY SELECT jsonb_build_object('id', ci.id, 'name', ci.name,
     'parent', jsonb_build_object('id', s.id, 'name', s.name),
     'children', (SELECT count(*) FROM master.localities l WHERE l.city_id=ci.id))
   FROM master.cities ci JOIN master.states s ON s.id=ci.state_id;
 WHEN 'localities' THEN RETURN QUERY SELECT jsonb_build_object('id', l.id, 'name', l.name,
     'parent', jsonb_build_object('id', ci.id, 'name', ci.name))
   FROM master.localities l JOIN master.cities ci ON ci.id=l.city_id;
 WHEN 'ball_types' THEN RETURN QUERY SELECT jsonb_build_object('id', id, 'code', code, 'name', name) FROM master.ball_types;
 WHEN 'facility_types' THEN RETURN QUERY SELECT jsonb_build_object('id', id, 'code', code, 'name', name) FROM master.facility_types;
 WHEN 'match_formats' THEN RETURN QUERY SELECT jsonb_build_object('id', id, 'code', code, 'name', name, 'overs', overs) FROM master.match_formats;
 WHEN 'tax_categories' THEN RETURN QUERY SELECT jsonb_build_object('id', id, 'code', code, 'name', name, 'rateBps', rate_bps) FROM master.tax_categories;
 END CASE;
END $$;

-- 4. Master data gateways (ADM-066–072, 074) ----------------------------------------------------
CREATE FUNCTION operations.platform_masters(p_kind text, p_q text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require(operations.platform_master_permission(p_kind, false));
        needle text := lower(NULLIF(btrim(p_q), ''));
BEGIN
 RETURN jsonb_build_object('kind', p_kind,
   'canManage', iam.admin_can(a, operations.platform_master_permission(p_kind, true)),
   'items', COALESCE((SELECT jsonb_agg(r ORDER BY r->'parent'->>'name' NULLS FIRST, r->>'name')
                      FROM operations.platform_master_rows(p_kind) r
                      WHERE needle IS NULL OR strpos(lower(r->>'name'), needle) > 0 OR strpos(lower(COALESCE(r->>'code', '')), needle) > 0
                         OR strpos(lower(COALESCE(r->'parent'->>'name', '')), needle) > 0), '[]'::jsonb));
END $$;

-- Create (p_id NULL) or rename (p_id given). p_body: {name, code?, parentId?, overs?, rateBps?}.
-- Codes and parents cannot change after creation.
CREATE FUNCTION operations.platform_master_save(p_kind text, p_id uuid, p_body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require(operations.platform_master_permission(p_kind, true));
        v_id uuid := COALESCE(p_id, gen_random_uuid());
        nm text := operations.platform_text(p_body->>'name', 2, 80, 'Name');
        parent uuid; v_overs int; v_rate int; n int;
BEGIN
 IF p_kind IN ('states','cities','localities') AND p_id IS NULL THEN
   BEGIN parent := (p_body->>'parentId')::uuid; EXCEPTION WHEN others THEN parent := NULL; END;
   IF parent IS NULL THEN RAISE EXCEPTION 'Choose where this belongs' USING ERRCODE='22023'; END IF;
 END IF;
 IF p_kind='match_formats' THEN
   v_overs := (p_body->>'overs')::int;
   IF v_overs IS NOT NULL AND v_overs NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Overs must be 1 to 100, or empty for unlimited' USING ERRCODE='22023'; END IF;
 END IF;
 IF p_kind='tax_categories' THEN
   v_rate := (p_body->>'rateBps')::int;
   IF v_rate IS NULL OR v_rate NOT BETWEEN 0 AND 10000 THEN RAISE EXCEPTION 'Rate must be 0 to 100%%' USING ERRCODE='22023'; END IF;
 END IF;
 BEGIN
   IF p_id IS NULL THEN
     CASE p_kind
     WHEN 'countries' THEN INSERT INTO master.countries(id, code, name) VALUES (v_id, operations.platform_code(p_body->>'code'), nm);
     WHEN 'states' THEN
       IF NOT EXISTS (SELECT 1 FROM master.countries WHERE countries.id=parent) THEN RAISE EXCEPTION 'Country not found' USING ERRCODE='P0002'; END IF;
       INSERT INTO master.states(id, country_id, code, name) VALUES (v_id, parent, operations.platform_code(p_body->>'code'), nm);
     WHEN 'cities' THEN
       IF NOT EXISTS (SELECT 1 FROM master.states WHERE states.id=parent) THEN RAISE EXCEPTION 'State not found' USING ERRCODE='P0002'; END IF;
       INSERT INTO master.cities(id, state_id, name) VALUES (v_id, parent, nm);
     WHEN 'localities' THEN
       IF NOT EXISTS (SELECT 1 FROM master.cities WHERE cities.id=parent) THEN RAISE EXCEPTION 'City not found' USING ERRCODE='P0002'; END IF;
       INSERT INTO master.localities(id, city_id, name) VALUES (v_id, parent, nm);
     WHEN 'ball_types' THEN INSERT INTO master.ball_types(id, code, name) VALUES (v_id, operations.platform_code(p_body->>'code'), nm);
     WHEN 'facility_types' THEN INSERT INTO master.facility_types(id, code, name) VALUES (v_id, operations.platform_code(p_body->>'code'), nm);
     WHEN 'match_formats' THEN INSERT INTO master.match_formats(id, code, name, overs) VALUES (v_id, operations.platform_code(p_body->>'code'), nm, v_overs);
     WHEN 'tax_categories' THEN INSERT INTO master.tax_categories(id, code, name, rate_bps) VALUES (v_id, operations.platform_code(p_body->>'code'), nm, v_rate);
     END CASE;
   ELSE
     CASE p_kind
     WHEN 'countries' THEN UPDATE master.countries SET name=nm WHERE countries.id=p_id;
     WHEN 'states' THEN UPDATE master.states SET name=nm WHERE states.id=p_id;
     WHEN 'cities' THEN UPDATE master.cities SET name=nm WHERE cities.id=p_id;
     WHEN 'localities' THEN UPDATE master.localities SET name=nm WHERE localities.id=p_id;
     WHEN 'ball_types' THEN UPDATE master.ball_types SET name=nm WHERE ball_types.id=p_id;
     WHEN 'facility_types' THEN UPDATE master.facility_types SET name=nm WHERE facility_types.id=p_id;
     WHEN 'match_formats' THEN UPDATE master.match_formats SET name=nm, overs=v_overs WHERE match_formats.id=p_id;
     WHEN 'tax_categories' THEN UPDATE master.tax_categories SET name=nm, rate_bps=v_rate WHERE tax_categories.id=p_id;
     END CASE;
     GET DIAGNOSTICS n = ROW_COUNT;
     IF n = 0 THEN RAISE EXCEPTION 'Entry not found' USING ERRCODE='P0002'; END IF;
   END IF;
 EXCEPTION WHEN unique_violation THEN
   RAISE EXCEPTION 'An entry with this code or name already exists' USING ERRCODE='23505';
 END;
 PERFORM operations.admin_audit(a, CASE WHEN p_id IS NULL THEN 'admin.master_created' ELSE 'admin.master_renamed' END,
   'master.' || p_kind, v_id, p_body - 'parentId' || jsonb_build_object('kind', p_kind, 'parentId', parent));
 RETURN (SELECT r FROM operations.platform_master_rows(p_kind) r WHERE r->>'id' = v_id::text);
END $$;

-- ADM-073. Distinct refund tiers in use, with how many grounds use each (current policy version per ground).
CREATE FUNCTION operations.platform_cancellation_policies() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('masters:view');
BEGIN
 RETURN COALESCE((
   WITH cur AS (
     SELECT DISTINCT ON (p.organization_id, p.ground_id) p.organization_id, p.id, p.ground_id, p.hold_seconds
     FROM venue.booking_policies p WHERE p.effective_at <= clock_timestamp()
     ORDER BY p.organization_id, p.ground_id, p.version DESC
   ), tiers AS (
     SELECT cur.ground_id, cur.hold_seconds,
            COALESCE((SELECT jsonb_agg(jsonb_build_object('noticeMinutes', r.notice_minutes, 'refundBps', r.refund_bps) ORDER BY r.notice_minutes DESC)
                      FROM venue.cancellation_rules r WHERE r.organization_id=cur.organization_id AND r.policy_id=cur.id), '[]'::jsonb) AS rules
     FROM cur
   )
   SELECT jsonb_agg(jsonb_build_object('rules', rules, 'holdSeconds', hold_seconds, 'grounds', n) ORDER BY n DESC)
   FROM (SELECT rules, hold_seconds, count(*) AS n FROM tiers GROUP BY rules, hold_seconds) g), '[]'::jsonb);
END $$;

-- 5. Settings gateways (ADM-109–116) ------------------------------------------------------------
CREATE FUNCTION operations.platform_settings() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'settings:manage'),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('key', s.key, 'value', s.value, 'version', s.version,
        'updatedAt', operations.admin_ts(s.updated_at), 'updatedBy', u.display_name) ORDER BY s.key)
      FROM operations.system_settings s LEFT JOIN iam.users u ON u.id=s.updated_by WHERE s.key <> 'maintenance_mode'), '[]'::jsonb));
END $$;

-- Create (p_version NULL, key must not exist) or update (p_version = current version). maintenance_mode has
-- its own gateway.
CREATE FUNCTION operations.platform_setting_save(p_key text, p_value jsonb, p_version int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); cur record; k text := lower(btrim(p_key));
BEGIN
 IF k IS NULL OR k !~ '^[a-z][a-z0-9_.]{2,60}$' OR k = 'maintenance_mode' THEN
   RAISE EXCEPTION 'Key must be 3 to 61 lowercase letters, digits, dots or underscores' USING ERRCODE='22023';
 END IF;
 IF p_value IS NULL OR length(p_value::text) > 4000 THEN RAISE EXCEPTION 'Value must be JSON up to 4000 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO cur FROM operations.system_settings WHERE key=k FOR UPDATE;
 IF p_version IS NULL THEN
   IF FOUND THEN RAISE EXCEPTION 'This setting already exists' USING ERRCODE='23505'; END IF;
   INSERT INTO operations.system_settings(id, key, value, version, updated_at, updated_by)
   VALUES (gen_random_uuid(), k, p_value, 1, clock_timestamp(), a);
 ELSE
   IF NOT FOUND THEN RAISE EXCEPTION 'Setting not found' USING ERRCODE='P0002'; END IF;
   IF cur.version <> p_version THEN RAISE EXCEPTION 'Someone else changed this setting. Reload and try again' USING ERRCODE='55000'; END IF;
   UPDATE operations.system_settings SET value=p_value, version=version+1, updated_at=clock_timestamp(), updated_by=a WHERE id=cur.id;
 END IF;
 PERFORM operations.admin_audit(a, 'admin.setting_changed', 'operations.system_settings', NULL,
   jsonb_build_object('key', k, 'from', cur.value, 'to', p_value));
 RETURN (SELECT jsonb_build_object('key', key, 'value', value, 'version', version, 'updatedAt', operations.admin_ts(updated_at))
         FROM operations.system_settings WHERE key=k);
END $$;

CREATE FUNCTION operations.platform_flags() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'settings:manage'),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'code', f.code, 'enabled', f.enabled, 'description', f.description,
        'updatedAt', operations.admin_ts(f.updated_at), 'updatedBy', u.display_name) ORDER BY f.code)
      FROM operations.feature_flags f LEFT JOIN iam.users u ON u.id=f.updated_by), '[]'::jsonb));
END $$;

-- Create a flag (unknown code) or change it. Description is kept when NULL.
CREATE FUNCTION operations.platform_flag_save(p_code text, p_enabled boolean, p_description text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); c text := operations.platform_code(p_code); old record;
        d text := NULLIF(btrim(p_description), '');
BEGIN
 IF p_enabled IS NULL OR length(d) > 200 THEN RAISE EXCEPTION 'invalid flag' USING ERRCODE='22023'; END IF;
 SELECT * INTO old FROM operations.feature_flags WHERE code=c FOR UPDATE;
 IF FOUND THEN
   UPDATE operations.feature_flags SET enabled=p_enabled, description=COALESCE(d, description), updated_at=clock_timestamp(), updated_by=a WHERE id=old.id;
 ELSE
   INSERT INTO operations.feature_flags(id, code, enabled, description, updated_at, updated_by) VALUES (gen_random_uuid(), c, p_enabled, d, clock_timestamp(), a);
 END IF;
 PERFORM operations.admin_audit(a, 'admin.feature_flag_changed', 'operations.feature_flags', NULL,
   jsonb_build_object('code', c, 'from', old.enabled, 'to', p_enabled));
 RETURN (SELECT jsonb_build_object('id', id, 'code', code, 'enabled', enabled, 'description', description,
                                   'updatedAt', operations.admin_ts(updated_at)) FROM operations.feature_flags WHERE code=c);
END $$;

CREATE FUNCTION operations.platform_templates() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage');
BEGIN
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'code', t.code, 'channel', t.channel,
     'versions', COALESCE((SELECT jsonb_agg(jsonb_build_object('version', v.version, 'subject', v.subject, 'body', v.body) ORDER BY v.version DESC)
                           FROM communication.template_versions v WHERE v.template_id=t.id), '[]'::jsonb)) ORDER BY t.code)
   FROM communication.templates t), '[]'::jsonb);
END $$;

-- Create a template (p_id NULL; needs code and channel) or add a new version to one.
CREATE FUNCTION operations.platform_template_save(p_id uuid, p_code text, p_channel text, p_subject text, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); t uuid := p_id; ch text; v int;
        v_body text := operations.platform_text(p_body, 1, 2000, 'Message');
        subj text := NULLIF(btrim(p_subject), '');
BEGIN
 IF t IS NULL THEN
   ch := upper(btrim(p_channel));
   IF ch NOT IN ('EMAIL','SMS','PUSH') THEN RAISE EXCEPTION 'Channel must be email, SMS or push' USING ERRCODE='22023'; END IF;
   t := gen_random_uuid();
   BEGIN
     INSERT INTO communication.templates(id, code, channel) VALUES (t, operations.platform_code(p_code), ch);
   EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'A template with this code already exists' USING ERRCODE='23505';
   END;
 ELSE
   SELECT channel INTO ch FROM communication.templates WHERE id=t;
   IF NOT FOUND THEN RAISE EXCEPTION 'Template not found' USING ERRCODE='P0002'; END IF;
 END IF;
 IF ch='EMAIL' AND (subj IS NULL OR length(subj) > 150) THEN RAISE EXCEPTION 'Email templates need a subject of up to 150 characters' USING ERRCODE='22023'; END IF;
 IF ch='SMS' AND length(v_body) > 480 THEN RAISE EXCEPTION 'SMS messages are limited to 480 characters' USING ERRCODE='22023'; END IF;
 -- Serialise version numbers per template (row locks would need UPDATE on templates).
 PERFORM pg_advisory_xact_lock(hashtextextended('template:' || t::text, 0));
 SELECT COALESCE(max(version), 0) + 1 INTO v FROM communication.template_versions WHERE template_id=t;
 INSERT INTO communication.template_versions(id, template_id, version, subject, body)
 VALUES (gen_random_uuid(), t, v, CASE WHEN ch='EMAIL' THEN subj END, v_body);
 PERFORM operations.admin_audit(a, 'admin.template_saved', 'communication.templates', t, jsonb_build_object('version', v));
 RETURN (SELECT r FROM jsonb_array_elements(operations.platform_templates()) r WHERE r->>'id' = t::text);
END $$;

-- ADM-115. Job, outbox and webhook counts; most recent jobs.
CREATE FUNCTION operations.platform_jobs() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN jsonb_build_object(
   'jobs', COALESCE((SELECT jsonb_agg(jsonb_build_object('type', job_type, 'status', status, 'count', n) ORDER BY job_type, status)
                     FROM (SELECT job_type, status, count(*) AS n FROM operations.jobs GROUP BY 1, 2) j), '[]'::jsonb),
   'recentJobs', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'type', j.job_type, 'status', j.status,
        'scheduledAt', operations.admin_ts(j.scheduled_at),
        'attempts', (SELECT count(*) FROM operations.job_attempts x WHERE x.job_id=j.id)) ORDER BY j.scheduled_at DESC)
      FROM (SELECT * FROM operations.jobs ORDER BY scheduled_at DESC LIMIT 50) j), '[]'::jsonb),
   'outbox', jsonb_build_object(
      'published', (SELECT count(*) FROM operations.outbox_events WHERE published_at IS NOT NULL),
      'pending', (SELECT count(*) FROM operations.outbox_events WHERE published_at IS NULL),
      'oldestPendingAt', (SELECT operations.admin_ts(min(created_at)) FROM operations.outbox_events WHERE published_at IS NULL),
      'byType', COALESCE((SELECT jsonb_agg(jsonb_build_object('type', event_type, 'pending', p, 'published', d) ORDER BY event_type)
                          FROM (SELECT event_type, count(*) FILTER (WHERE published_at IS NULL) AS p, count(*) FILTER (WHERE published_at IS NOT NULL) AS d
                                FROM operations.outbox_events GROUP BY 1) o), '[]'::jsonb)),
   'webhooks', operations.platform_webhook_counts());
END $$;

CREATE FUNCTION operations.platform_webhook_counts() RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'byStatus', COALESCE((SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) AS n FROM finance.provider_webhook_inbox GROUP BY 1) w), '{}'::jsonb),
   'lastReceivedAt', (SELECT operations.admin_ts(max(received_at)) FROM finance.provider_webhook_inbox))
$$;

-- ADM-110 / 114. Database facts for the status pages; API facts are added in Python.
CREATE FUNCTION operations.platform_status() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN jsonb_build_object('databaseTime', operations.admin_ts(clock_timestamp()),
   'migration', (SELECT string_agg(version_num, ', ') FROM public.alembic_version),
   'postgres', current_setting('server_version'),
   'webhooks', operations.platform_webhook_counts());
END $$;

-- ADM-116.
CREATE FUNCTION operations.platform_maintenance_state() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE((SELECT jsonb_build_object('enabled', COALESCE((value->>'enabled')::boolean, false), 'message', value->>'message')
                  FROM operations.system_settings WHERE key='maintenance_mode'),
                 jsonb_build_object('enabled', false, 'message', NULL))
$$;

CREATE FUNCTION operations.platform_maintenance() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN operations.platform_maintenance_state() || jsonb_build_object('canManage', iam.admin_can(a, 'settings:manage'),
   'updatedAt', (SELECT operations.admin_ts(updated_at) FROM operations.system_settings WHERE key='maintenance_mode'),
   'updatedBy', (SELECT u.display_name FROM operations.system_settings s JOIN iam.users u ON u.id=s.updated_by WHERE s.key='maintenance_mode'));
END $$;

CREATE FUNCTION operations.platform_maintenance_set(p_enabled boolean, p_message text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); msg text := NULLIF(btrim(p_message), ''); v jsonb;
BEGIN
 IF p_enabled IS NULL OR (p_enabled AND (msg IS NULL OR length(msg) NOT BETWEEN 5 AND 200)) OR length(msg) > 200 THEN
   RAISE EXCEPTION 'Turning maintenance on needs a message of 5 to 200 characters for customers' USING ERRCODE='22023';
 END IF;
 v := jsonb_build_object('enabled', p_enabled, 'message', msg);
 INSERT INTO operations.system_settings(id, key, value, version, updated_at, updated_by)
 VALUES (gen_random_uuid(), 'maintenance_mode', v, 1, clock_timestamp(), a)
 ON CONFLICT (key) DO UPDATE SET value=EXCLUDED.value, version=operations.system_settings.version+1,
   updated_at=EXCLUDED.updated_at, updated_by=EXCLUDED.updated_by;
 PERFORM operations.admin_audit(a, CASE WHEN p_enabled THEN 'admin.maintenance_on' ELSE 'admin.maintenance_off' END,
   'operations.system_settings', NULL, v);
 RETURN operations.platform_maintenance();
END $$;

-- 6. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['operations.platform_text(text,int,int,text)','operations.platform_code(text)',
   'operations.platform_master_permission(text,boolean)','operations.platform_master_rows(text)',
   'operations.platform_webhook_counts()'];
 gateways text[] := ARRAY['operations.platform_masters(text,text)','operations.platform_master_save(text,uuid,jsonb)',
   'operations.platform_cancellation_policies()','operations.platform_settings()','operations.platform_setting_save(text,jsonb,int)',
   'operations.platform_flags()','operations.platform_flag_save(text,boolean,text)','operations.platform_templates()',
   'operations.platform_template_save(uuid,text,text,text,text)','operations.platform_jobs()','operations.platform_status()',
   'operations.platform_maintenance_state()','operations.platform_maintenance()','operations.platform_maintenance_set(boolean,text)'];
BEGIN
 FOREACH f IN ARRAY helpers || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_platform_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
