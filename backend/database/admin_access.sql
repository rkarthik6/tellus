-- Admin web data access (docs/roadmap-after-mobile-freeze.md, stage 5 slice 5.1).
--
-- Security model (same pattern as pitchgo_booking_owner in booking_r9.sql and
-- pitchgo_identity_owner in mobile_identity.sql):
--  * The API connects as pitchgo_app. For every admin data request it opens one transaction and
--    runs set_config('app.admin_session_digest', <sha256 of the bearer token>, true), after
--    app.admin_auth_api.current_admin has validated the session (expiry, revocation, idle time).
--  * pitchgo_app still cannot read customer, booking or finance rows. It may only EXECUTE the
--    operations.admin_* gateways below. They are SECURITY DEFINER and owned by
--    pitchgo_admin_owner: NOLOGIN, no superuser, no BYPASSRLS, no members, SELECT only plus
--    INSERT of 'admin.%' audit rows.
--  * Every gateway resolves the admin from the bound session digest (iam.admin_actor) and checks
--    the permission inside the database (iam.admin_require). An API bug cannot skip the check.
--  * Gateways that reveal personal data write their own audit row in the same transaction.
--  * Accepted risk, unchanged from admin_auth.sql: pitchgo_app can read ADMIN_WEB session
--    digests (it needs them to authenticate), so a compromised API process could bind any live
--    admin session. Moving digest lookup into a definer function is tracked for stage 11.
-- Read-only: this migration adds no tables or columns.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_admin_owner') THEN
   CREATE ROLE pitchgo_admin_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_admin_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_admin_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_admin_owner') THEN
   RAISE EXCEPTION 'pitchgo_admin_owner must have no members';
 END IF;
END $$;

-- 1. Read privileges for the gateway owner. Policies are row-unrestricted on purpose: the
--    permission check happens per gateway, and customer rows are what admins look after.
GRANT USAGE ON SCHEMA iam, operations, reservation, venue, organization, finance TO pitchgo_admin_owner;
GRANT SELECT ON iam.users, iam.roles, iam.user_roles, iam.role_permissions, iam.permissions, iam.sessions,
  reservation.bookings, reservation.match_sessions, venue.grounds, venue.playing_areas,
  organization.organizations, finance.payments, finance.refunds, finance.payment_orders,
  finance.payment_allocations TO pitchgo_admin_owner;
GRANT INSERT ON operations.audit_logs TO pitchgo_admin_owner;

CREATE POLICY admin_access_read ON iam.users FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.roles FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.user_roles FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.role_permissions FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.permissions FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON iam.sessions FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.bookings FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON reservation.match_sessions FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON venue.grounds FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON venue.playing_areas FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON organization.organizations FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.payments FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.refunds FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.payment_orders FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.payment_allocations FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_audit ON operations.audit_logs FOR INSERT TO pitchgo_admin_owner WITH CHECK (action LIKE 'admin.%');

-- 2. Actor and permission helpers. Owned by pitchgo_admin_owner, not executable by anyone else.
CREATE FUNCTION iam.admin_roles() RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT ARRAY['SUPER_ADMIN','OPERATIONS_ADMIN','VERIFICATION_ADMIN','FINANCE_ADMIN','SUPPORT_ADMIN','MARKETING_ADMIN','SECURITY_ADMIN','AUDITOR']
$$;

CREATE FUNCTION iam.admin_actor() RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d text := current_setting('app.admin_session_digest', true); a uuid;
BEGIN
 IF d IS NULL OR d !~ '^[0-9a-f]{64}$' THEN
   RAISE EXCEPTION 'admin session required' USING ERRCODE='42501';
 END IF;
 SELECT s.user_id INTO a FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
  WHERE s.token_digest=d AND s.kind='ADMIN_WEB' AND s.revoked_at IS NULL
    AND s.expires_at>clock_timestamp() AND u.status='ACTIVE';
 IF a IS NULL THEN
   RAISE EXCEPTION 'admin session required' USING ERRCODE='42501';
 END IF;
 RETURN a;
END $$;

CREATE FUNCTION iam.admin_can(p_actor uuid, p_permission text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(
  SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id
  JOIN iam.role_permissions rp ON rp.role_id=r.id JOIN iam.permissions p ON p.id=rp.permission_id
  WHERE ur.user_id=p_actor AND r.code=ANY(iam.admin_roles()) AND p.code=p_permission)
$$;

CREATE FUNCTION iam.admin_require(p_permission text) RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_actor();
BEGIN
 IF NOT iam.admin_can(a, p_permission) THEN
   RAISE EXCEPTION 'permission % required', p_permission USING ERRCODE='42501';
 END IF;
 RETURN a;
END $$;

CREATE FUNCTION operations.admin_audit(p_actor uuid, p_action text, p_target_type text, p_target uuid, p_details jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE raw text := current_setting('app.admin_client_ip', true); ip inet;
BEGIN
 BEGIN ip := NULLIF(raw, '')::inet; EXCEPTION WHEN others THEN ip := NULL; END;
 INSERT INTO operations.audit_logs(id,actor_id,action,target_type,target_id,occurred_at,details,ip_address)
 VALUES (gen_random_uuid(), p_actor, p_action, p_target_type, p_target, clock_timestamp(), COALESCE(p_details,'{}'::jsonb), ip);
END $$;

-- Customers are users who hold no admin role.
CREATE FUNCTION iam.is_admin_user(p_user uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=p_user AND r.code=ANY(iam.admin_roles()))
$$;

CREATE FUNCTION iam.mask_email(p text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p IS NULL OR position('@' IN p)=0 THEN NULL
   ELSE left(split_part(p,'@',1),2) || repeat('•', greatest(length(split_part(p,'@',1))-2,3)) || '@' || split_part(p,'@',2) END
$$;

CREATE FUNCTION iam.mask_phone(p text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p IS NULL THEN NULL ELSE left(p,3) || repeat('•', greatest(length(p)-7,3)) || right(p,4) END
$$;

-- 3. Gateways callable by pitchgo_app.

-- ADM-009. Money figures are null unless the admin also holds finance:view.
CREATE FUNCTION operations.admin_dashboard() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('dashboard:view');
 money boolean := iam.admin_can(a, 'finance:view');
 today date := (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date;
 result jsonb;
BEGIN
 WITH customers AS (
   SELECT u.* FROM iam.users u WHERE NOT iam.is_admin_user(u.id)
 ), days AS (
   SELECT generate_series(today - 13, today, interval '1 day')::date AS day
 )
 SELECT jsonb_build_object(
   'generatedAt', to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
   'customers', jsonb_build_object(
      'total', (SELECT count(*) FROM customers WHERE status<>'DELETED'),
      'active', (SELECT count(*) FROM customers WHERE status='ACTIVE'),
      'suspended', (SELECT count(*) FROM customers WHERE status='SUSPENDED'),
      'newLast7Days', (SELECT count(*) FROM customers WHERE created_at >= clock_timestamp() - interval '7 days')),
   'bookings', jsonb_build_object(
      'today', (SELECT count(*) FROM reservation.bookings WHERE (created_at AT TIME ZONE 'Asia/Kolkata')::date = today),
      'upcoming', (SELECT count(*) FROM reservation.bookings b JOIN reservation.match_sessions s ON s.id=b.session_id
                   WHERE b.status='CONFIRMED' AND lower(s.period) > clock_timestamp()),
      'byStatus', (SELECT jsonb_object_agg(st, (SELECT count(*) FROM reservation.bookings b WHERE b.status=st))
                   FROM unnest(ARRAY['PENDING_PAYMENT','CONFIRMED','COMPLETED','CANCELLED','EXPIRED']) st),
      'last14Days', (SELECT jsonb_agg(jsonb_build_object('date', d.day::text,
                       'count', (SELECT count(*) FROM reservation.bookings b WHERE (b.created_at AT TIME ZONE 'Asia/Kolkata')::date = d.day))
                     ORDER BY d.day) FROM days d)),
   'venues', jsonb_build_object(
      'grounds', (SELECT count(*) FROM venue.grounds),
      'organizations', (SELECT count(*) FROM organization.organizations)),
   'money', CASE WHEN money THEN jsonb_build_object(
      'currency', 'INR',
      'confirmedBookingMinor', (SELECT COALESCE(sum(total_minor),0) FROM reservation.bookings WHERE status IN ('CONFIRMED','COMPLETED')),
      'capturedMinor', (SELECT COALESCE(sum(captured_minor),0) FROM finance.payments),
      'refundedMinor', (SELECT COALESCE(sum(refunded_minor),0) FROM finance.payments)) END
 ) INTO result;
 RETURN result;
END $$;

-- ADM-013. Contact details are masked in the list. A non-empty search is audited.
CREATE FUNCTION operations.admin_customers(p_query text, p_status text, p_limit int, p_offset int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('users:view');
 q text := NULLIF(btrim(COALESCE(p_query,'')), '');
 pattern text;
 lim int := least(greatest(COALESCE(p_limit,25),1),100);
 off int := greatest(COALESCE(p_offset,0),0);
 result jsonb;
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('ACTIVE','INACTIVE','SUSPENDED','DELETED') THEN
   RAISE EXCEPTION 'invalid status filter' USING ERRCODE='22023';
 END IF;
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := '%' || replace(replace(replace(q,'\','\\'),'%','\%'),'_','\_') || '%';
   PERFORM operations.admin_audit(a, 'admin.customers_searched', 'iam.users', NULL,
     jsonb_build_object('query', q, 'status', p_status));
 END IF;
 WITH matches AS (
   SELECT u.* FROM iam.users u
   WHERE NOT iam.is_admin_user(u.id)
     AND (p_status IS NULL OR u.status=p_status)
     AND (pattern IS NULL OR u.display_name ILIKE pattern OR u.email ILIKE pattern OR u.phone LIKE pattern OR u.id::text = lower(q))
 ), page AS (
   SELECT * FROM matches ORDER BY created_at DESC, id LIMIT lim OFFSET off
 )
 SELECT jsonb_build_object(
   'total', (SELECT count(*) FROM matches),
   'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
       'id', p.id, 'displayName', p.display_name,
       'email', iam.mask_email(p.email), 'phone', iam.mask_phone(p.phone),
       'status', p.status,
       'createdAt', to_char(p.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
       'bookings', (SELECT count(*) FROM reservation.bookings b WHERE b.user_id=p.id),
       'lastBookingAt', (SELECT to_char(max(b.created_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') FROM reservation.bookings b WHERE b.user_id=p.id))
     ORDER BY p.created_at DESC, p.id) FROM page p), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- ADM-014. Full contact details; every view is audited. Null when the id is not a customer.
CREATE FUNCTION operations.admin_customer(p_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 a uuid := iam.admin_require('users:view');
 u record;
 result jsonb;
BEGIN
 SELECT * INTO u FROM iam.users WHERE id=p_id;
 IF NOT FOUND OR iam.is_admin_user(p_id) THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, 'admin.customer_viewed', 'iam.users', p_id, '{}'::jsonb);
 SELECT jsonb_build_object(
   'id', u.id, 'displayName', u.display_name, 'email', u.email, 'phone', u.phone, 'status', u.status,
   'createdAt', to_char(u.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
   'roles', COALESCE((SELECT jsonb_agg(r.code ORDER BY r.code) FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=u.id), '[]'::jsonb),
   'devices', jsonb_build_object(
      'active', (SELECT count(*) FROM iam.sessions s WHERE s.user_id=u.id AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()),
      'lastSeenAt', (SELECT to_char(max(s.last_active_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') FROM iam.sessions s WHERE s.user_id=u.id AND s.kind='MOBILE')),
   'bookingSummary', jsonb_build_object(
      'total', (SELECT count(*) FROM reservation.bookings b WHERE b.user_id=u.id),
      'byStatus', (SELECT COALESCE(jsonb_object_agg(status, n), '{}'::jsonb) FROM (SELECT status, count(*) n FROM reservation.bookings WHERE user_id=u.id GROUP BY status) x),
      'confirmedMinor', (SELECT COALESCE(sum(total_minor),0) FROM reservation.bookings b WHERE b.user_id=u.id AND b.status IN ('CONFIRMED','COMPLETED'))),
   'recentBookings', COALESCE((SELECT jsonb_agg(x ORDER BY x->>'createdAt' DESC) FROM (
       SELECT jsonb_build_object(
         'id', b.id, 'status', b.status, 'totalMinor', b.total_minor,
         'createdAt', to_char(b.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
         'startsAt', to_char(lower(s.period) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
         'endsAt', to_char(upper(s.period) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
         'groundName', g.name, 'format', s.match_format) AS x
       FROM reservation.bookings b
       JOIN reservation.match_sessions s ON s.id=b.session_id
       LEFT JOIN venue.playing_areas pa ON pa.id=s.area_id
       LEFT JOIN venue.grounds g ON g.id=pa.ground_id
       WHERE b.user_id=u.id ORDER BY b.created_at DESC LIMIT 10) t), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

-- 4. Ownership and execute rights.
ALTER FUNCTION iam.admin_roles() OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.admin_actor() OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.admin_can(uuid,text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.admin_require(text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.is_admin_user(uuid) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.mask_email(text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION iam.mask_phone(text) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_audit(uuid,text,text,uuid,jsonb) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_dashboard() OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_customers(text,text,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_customer(uuid) OWNER TO pitchgo_admin_owner;

REVOKE ALL ON FUNCTION iam.admin_roles(), iam.admin_actor(), iam.admin_can(uuid,text), iam.admin_require(text),
  iam.is_admin_user(uuid), iam.mask_email(text), iam.mask_phone(text),
  operations.admin_audit(uuid,text,text,uuid,jsonb),
  operations.admin_dashboard(), operations.admin_customers(text,text,int,int), operations.admin_customer(uuid)
FROM PUBLIC;

DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT EXECUTE ON FUNCTION operations.admin_dashboard(), operations.admin_customers(text,text,int,int),
    operations.admin_customer(uuid) TO pitchgo_app;
 END IF;
END $$;
