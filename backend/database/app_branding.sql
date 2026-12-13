-- Migration 0048_app_branding (CR-030). User request 2026-12-08: the
-- "pitchGo" title is editable in the admin web and shown by the admin web and the mobile app.
-- Stored as the system setting 'branding.app_name' (a JSON string). It has its own validated gateway; the generic
-- settings screen does not list or edit it.

-- Public read: any caller, including signed-out screens. Default 'pitchGo' until an admin saves a name.
CREATE FUNCTION operations.public_branding() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('appName', COALESCE((SELECT value #>> '{}' FROM operations.system_settings WHERE key='branding.app_name'), 'pitchGo'))
$$;

-- Admin read (settings:view): the name, its version (0 = never saved) and who changed it last.
CREATE FUNCTION operations.platform_branding() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view'); s record;
BEGIN
 SELECT x.*, u.display_name AS by_name INTO s FROM operations.system_settings x LEFT JOIN iam.users u ON u.id=x.updated_by
 WHERE x.key='branding.app_name';
 RETURN operations.public_branding() || jsonb_build_object(
   'version', COALESCE(s.version, 0), 'updatedAt', operations.admin_ts(s.updated_at), 'updatedBy', s.by_name,
   'canManage', iam.admin_can(a, 'settings:manage'));
END $$;

-- Save (settings:manage). p_version is the version the admin saw (0 when never saved): a concurrent change is refused.
CREATE FUNCTION operations.platform_branding_save(p_name text, p_version int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); cur record; v text := btrim(regexp_replace(COALESCE(p_name, ''), '\s+', ' ', 'g'));
BEGIN
 IF length(v) NOT BETWEEN 2 AND 40 OR v ~ '[[:cntrl:]<>]' THEN
   RAISE EXCEPTION 'App name must be 2 to 40 characters, without < or >' USING ERRCODE='22023';
 END IF;
 SELECT * INTO cur FROM operations.system_settings WHERE key='branding.app_name' FOR UPDATE;
 IF COALESCE(cur.version, 0) <> COALESCE(p_version, -1) THEN
   RAISE EXCEPTION 'Someone else changed the app name. Reload and try again' USING ERRCODE='55000';
 END IF;
 IF cur.id IS NULL THEN
   INSERT INTO operations.system_settings(id, key, value, version, updated_at, updated_by)
   VALUES (gen_random_uuid(), 'branding.app_name', to_jsonb(v), 1, clock_timestamp(), a);
 ELSE
   UPDATE operations.system_settings SET value=to_jsonb(v), version=version+1, updated_at=clock_timestamp(), updated_by=a
   WHERE id=cur.id;
 END IF;
 PERFORM operations.admin_audit(a, 'admin.branding_changed', 'operations.system_settings', NULL,
   jsonb_build_object('key', 'branding.app_name', 'from', cur.value, 'to', to_jsonb(v)));
 RETURN operations.platform_branding();
END $$;

-- The generic settings screen leaves branding.app_name to its own gateway.
CREATE OR REPLACE FUNCTION operations.platform_settings() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:view');
BEGIN
 RETURN jsonb_build_object('canManage', iam.admin_can(a, 'settings:manage'),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('key', s.key, 'value', s.value, 'version', s.version,
        'updatedAt', operations.admin_ts(s.updated_at), 'updatedBy', u.display_name) ORDER BY s.key)
      FROM operations.system_settings s LEFT JOIN iam.users u ON u.id=s.updated_by
      WHERE s.key NOT IN ('maintenance_mode', 'branding.app_name')), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION operations.platform_setting_save(p_key text, p_value jsonb, p_version int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('settings:manage'); cur record; k text := lower(btrim(p_key));
BEGIN
 IF k IS NULL OR k !~ '^[a-z][a-z0-9_.]{2,60}$' OR k = 'maintenance_mode' THEN
   RAISE EXCEPTION 'Key must be 3 to 61 lowercase letters, digits, dots or underscores' USING ERRCODE='22023';
 END IF;
 IF k = 'branding.app_name' THEN
   RAISE EXCEPTION 'Change the app name in the App name section' USING ERRCODE='22023';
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

DO $$
DECLARE f text;
BEGIN
 FOREACH f IN ARRAY ARRAY['operations.public_branding()','operations.platform_branding()',
                          'operations.platform_branding_save(text,int)'] LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_platform_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
   IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END IF;
 END LOOP;
END $$;
