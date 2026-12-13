-- Admin web phase 12, security and administration (ADM-099 to ADM-108).
--
-- Reads are SECURITY DEFINER gateways owned by pitchgo_admin_owner (SELECT only, as before).
-- Writes are owned by the new NOLOGIN role pitchgo_security_owner:
--   suspend / reactivate an admin and revoke admin web sessions   security:manage
--   change an admin's roles, invite and revoke invitations          admins:manage (SUPER_ADMIN)
-- Rules: nobody changes their own account here; only a SUPER_ADMIN changes a SUPER_ADMIN; the last
-- active SUPER_ADMIN cannot be suspended or lose the role. Every write is audited.
-- Invitations are records only: no email is sent (no provider yet) and the account is still created with
-- python -m app.admin_cli create-admin, which enrols TOTP. An invitation shows ACCEPTED once an admin
-- with that email exists.
-- Incidents, retention policies and legal holds are read-only here; approval workflows describe the
-- finance maker-checker rules, and their decisions stay disabled (finance is read-only).
--
-- Errors: 42501 forbidden, P0002 not found, 22023 invalid input, 23505 duplicate, 55000 not allowed now.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_security_owner') THEN
   CREATE ROLE pitchgo_security_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_security_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_security_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_security_owner') THEN
   RAISE EXCEPTION 'pitchgo_security_owner must have no members';
 END IF;
END $$;

-- 1. Invitations ------------------------------------------------------------------------------
CREATE TABLE iam.admin_invitations (
  id uuid PRIMARY KEY,
  email text NOT NULL CHECK (email = lower(btrim(email)) AND email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(email) <= 254),
  display_name text NOT NULL CHECK (length(btrim(display_name)) BETWEEN 2 AND 80),
  roles text[] NOT NULL CHECK (cardinality(roles) BETWEEN 1 AND 8),
  invited_by uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  revoked_by uuid REFERENCES iam.users(id),
  CHECK (expires_at > created_at),
  CHECK ((revoked_at IS NULL) = (revoked_by IS NULL))
);
CREATE INDEX ix_admin_invitations_email ON iam.admin_invitations (email);
ALTER TABLE iam.admin_invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.admin_invitations FORCE ROW LEVEL SECURITY;

-- 2. Privileges -------------------------------------------------------------------------------
-- Reader (pitchgo_admin_owner): SELECT only. The TOTP secret column is never granted.
GRANT SELECT ON iam.admin_invitations, compliance.security_incidents, compliance.retention_policies,
  compliance.legal_holds, iam.account_status_history TO pitchgo_admin_owner;
GRANT SELECT (id, user_id, created_at, disabled_at) ON iam.mfa_factors TO pitchgo_admin_owner;

-- Writer (pitchgo_security_owner).
GRANT USAGE ON SCHEMA iam, operations TO pitchgo_security_owner;
GRANT SELECT ON iam.users, iam.roles, iam.user_roles, iam.sessions, iam.admin_invitations TO pitchgo_security_owner;
GRANT UPDATE (status) ON iam.users TO pitchgo_security_owner;
GRANT INSERT, DELETE ON iam.user_roles TO pitchgo_security_owner;
GRANT UPDATE (revoked_at) ON iam.sessions TO pitchgo_security_owner;
GRANT INSERT, UPDATE (revoked_at, revoked_by) ON iam.admin_invitations TO pitchgo_security_owner;
GRANT INSERT ON iam.account_status_history, operations.security_events TO pitchgo_security_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['iam.admin_invitations','compliance.security_incidents','compliance.retention_policies',
   'compliance.legal_holds','iam.account_status_history','iam.mfa_factors'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity)
      AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname||'.'||tablename=t AND policyname='admin_security_read') THEN
     EXECUTE format('CREATE POLICY admin_security_read ON %s FOR SELECT TO pitchgo_admin_owner USING (true)', t);
   END IF;
 END LOOP;
 -- The writer sees and changes admin accounts only, never customers.
 FOREACH t IN ARRAY ARRAY['iam.users','iam.user_roles','iam.sessions'] LOOP
   EXECUTE format('CREATE POLICY security_owner_admins ON %s FOR ALL TO pitchgo_security_owner USING (%s) WITH CHECK (%s)', t,
     CASE t WHEN 'iam.users' THEN 'iam.is_admin_user(id)' ELSE 'iam.is_admin_user(user_id)' END,
     CASE t WHEN 'iam.users' THEN 'iam.is_admin_user(id)' ELSE 'iam.is_admin_user(user_id)' END);
 END LOOP;
 CREATE POLICY security_owner_all ON iam.admin_invitations FOR ALL TO pitchgo_security_owner USING (true) WITH CHECK (true);
 IF EXISTS (SELECT 1 FROM pg_class WHERE oid='iam.roles'::regclass AND relrowsecurity) THEN
   CREATE POLICY security_owner_read ON iam.roles FOR SELECT TO pitchgo_security_owner USING (true);
 END IF;
 IF EXISTS (SELECT 1 FROM pg_class WHERE oid='iam.account_status_history'::regclass AND relrowsecurity) THEN
   CREATE POLICY security_owner_insert ON iam.account_status_history FOR INSERT TO pitchgo_security_owner WITH CHECK (iam.is_admin_user(user_id));
 END IF;
 IF EXISTS (SELECT 1 FROM pg_class WHERE oid='operations.security_events'::regclass AND relrowsecurity) THEN
   CREATE POLICY security_owner_insert ON operations.security_events FOR INSERT TO pitchgo_security_owner WITH CHECK (event_type LIKE 'ADMIN\_%');
 END IF;
END $$;

GRANT EXECUTE ON FUNCTION iam.admin_require(text), iam.admin_can(uuid,text), iam.admin_roles(), iam.is_admin_user(uuid),
  operations.admin_audit(uuid,text,text,uuid,jsonb), operations.admin_ts(timestamptz) TO pitchgo_security_owner;

-- 3. Helpers ----------------------------------------------------------------------------------
-- An admin as {id, displayName, email, status, roles[], mfaEnrolled}.
CREATE FUNCTION operations.admin_sec_person(p_user uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', u.id, 'displayName', u.display_name, 'email', u.email, 'status', u.status,
   'roles', COALESCE((SELECT jsonb_agg(r.code ORDER BY r.code) FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id
                      WHERE ur.user_id=u.id AND r.code=ANY(iam.admin_roles())), '[]'::jsonb),
   'mfaEnrolled', EXISTS(SELECT 1 FROM iam.mfa_factors f WHERE f.user_id=u.id AND f.disabled_at IS NULL))
 FROM iam.users u WHERE u.id=p_user
$$;

CREATE FUNCTION operations.admin_sec_name(p_user uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_user IS NULL THEN NULL ELSE
   (SELECT jsonb_build_object('id', u.id, 'displayName', u.display_name) FROM iam.users u WHERE u.id=p_user) END
$$;

CREATE FUNCTION operations.admin_sec_invite_status(i iam.admin_invitations) RETURNS text LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT CASE
   WHEN i.revoked_at IS NOT NULL THEN 'REVOKED'
   WHEN EXISTS (SELECT 1 FROM iam.users u WHERE lower(u.email)=i.email AND iam.is_admin_user(u.id)) THEN 'ACCEPTED'
   WHEN i.expires_at <= clock_timestamp() THEN 'EXPIRED'
   ELSE 'PENDING' END
$$;

CREATE FUNCTION operations.admin_sec_invite_json(i iam.admin_invitations) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', i.id, 'email', i.email, 'displayName', i.display_name, 'roles', to_jsonb(i.roles),
   'status', operations.admin_sec_invite_status(i), 'invitedBy', operations.admin_sec_name(i.invited_by),
   'createdAt', operations.admin_ts(i.created_at), 'expiresAt', operations.admin_ts(i.expires_at),
   'revokedAt', operations.admin_ts(i.revoked_at), 'revokedBy', operations.admin_sec_name(i.revoked_by))
$$;

-- 4. Read gateways (pitchgo_admin_owner) ------------------------------------------------------
-- ADM-099. Admin accounts with roles, MFA, last sign-in and live admin web sessions.
CREATE FUNCTION operations.admin_sec_admins(p_q text, p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view'); lim int := operations.admin_page_limit(p_limit);
  off int := greatest(COALESCE(p_offset, 0), 0); pat text := operations.admin_search_pattern(NULLIF(btrim(p_q), ''));
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('ACTIVE','INACTIVE','SUSPENDED','DELETED') THEN
   RAISE EXCEPTION 'Unknown status' USING ERRCODE='22023';
 END IF;
 RETURN (
  WITH x AS (
   SELECT u.* FROM iam.users u
   WHERE iam.is_admin_user(u.id) AND (p_status IS NULL OR u.status=p_status)
     AND (pat IS NULL OR u.display_name ILIKE pat OR u.email ILIKE pat))
  SELECT jsonb_build_object('total', (SELECT count(*) FROM x), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.admin_sec_person(p.id) || jsonb_build_object(
       'createdAt', operations.admin_ts(p.created_at),
       'lastSignInAt', operations.admin_ts((SELECT max(e.occurred_at) FROM iam.login_events e
                         WHERE e.user_id=p.id AND e.channel='ADMIN_WEB' AND e.outcome='SUCCESS')),
       'activeSessions', (SELECT count(*) FROM iam.sessions s WHERE s.user_id=p.id AND s.kind='ADMIN_WEB'
                            AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()),
       'you', p.id=a) ORDER BY p.display_name, p.id)
     FROM (SELECT * FROM x ORDER BY display_name, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

-- ADM-099 detail.
CREATE FUNCTION operations.admin_sec_admin(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view'); u iam.users;
BEGIN
 SELECT * INTO u FROM iam.users WHERE id=p_id;
 IF NOT FOUND OR NOT iam.is_admin_user(p_id) THEN RAISE EXCEPTION 'Admin not found' USING ERRCODE='P0002'; END IF;
 RETURN operations.admin_sec_person(u.id) || jsonb_build_object(
  'createdAt', operations.admin_ts(u.created_at), 'you', u.id=a,
  'canManage', iam.admin_can(a, 'security:manage') AND u.id<>a,
  'canChangeRoles', iam.admin_can(a, 'admins:manage') AND u.id<>a,
  'sessions', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'createdAt', operations.admin_ts(s.created_at),
       'lastActiveAt', operations.admin_ts(s.last_active_at), 'expiresAt', operations.admin_ts(s.expires_at),
       'userAgent', s.user_agent, 'ipAddress', host(s.ip_address)) ORDER BY s.last_active_at DESC)
     FROM iam.sessions s WHERE s.user_id=u.id AND s.kind='ADMIN_WEB' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()), '[]'::jsonb),
  'signIns', COALESCE((SELECT jsonb_agg(jsonb_build_object('outcome', e.outcome, 'at', operations.admin_ts(e.occurred_at), 'reason', e.reason)
       ORDER BY e.occurred_at DESC)
     FROM (SELECT * FROM iam.login_events WHERE user_id=u.id AND channel='ADMIN_WEB' ORDER BY occurred_at DESC LIMIT 10) e), '[]'::jsonb),
  'statusHistory', COALESCE((SELECT jsonb_agg(jsonb_build_object('from', h.previous_status, 'to', h.new_status, 'at', operations.admin_ts(h.changed_at))
       ORDER BY h.changed_at DESC)
     FROM (SELECT * FROM iam.account_status_history WHERE user_id=u.id ORDER BY changed_at DESC LIMIT 10) h), '[]'::jsonb));
END $$;

-- ADM-100 and ADM-101. Admin roles with their permissions, and permissions with their roles.
CREATE FUNCTION operations.admin_sec_roles() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view');
BEGIN
 RETURN jsonb_build_object(
  'roles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', r.code, 'name', r.name,
      'permissions', COALESCE((SELECT jsonb_agg(p.code ORDER BY p.code) FROM iam.role_permissions rp
                               JOIN iam.permissions p ON p.id=rp.permission_id WHERE rp.role_id=r.id), '[]'::jsonb),
      'members', (SELECT count(*) FROM iam.user_roles ur JOIN iam.users u ON u.id=ur.user_id WHERE ur.role_id=r.id AND u.status='ACTIVE'),
      'suspendedMembers', (SELECT count(*) FROM iam.user_roles ur JOIN iam.users u ON u.id=ur.user_id WHERE ur.role_id=r.id AND u.status<>'ACTIVE'))
     ORDER BY array_position(iam.admin_roles(), r.code)), '[]'::jsonb)
    FROM iam.roles r WHERE r.code=ANY(iam.admin_roles())),
  'permissions', (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', p.code, 'description', p.description,
      'roles', COALESCE((SELECT jsonb_agg(r.code ORDER BY array_position(iam.admin_roles(), r.code)) FROM iam.role_permissions rp
                         JOIN iam.roles r ON r.id=rp.role_id WHERE rp.permission_id=p.id AND r.code=ANY(iam.admin_roles())), '[]'::jsonb))
     ORDER BY p.code), '[]'::jsonb) FROM iam.permissions p),
  'editable', false);
END $$;

-- ADM-102.
CREATE FUNCTION operations.admin_sec_invitations(p_status text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('admins:manage'); lim int := operations.admin_page_limit(p_limit);
  off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_status IS NOT NULL AND p_status NOT IN ('PENDING','ACCEPTED','EXPIRED','REVOKED') THEN
   RAISE EXCEPTION 'Unknown status' USING ERRCODE='22023';
 END IF;
 RETURN (
  WITH x AS (SELECT i FROM iam.admin_invitations i WHERE p_status IS NULL OR operations.admin_sec_invite_status(i)=p_status)
  SELECT jsonb_build_object('total', (SELECT count(*) FROM x), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.admin_sec_invite_json(p.i) ORDER BY (p.i).created_at DESC, (p.i).id)
     FROM (SELECT i FROM x ORDER BY (i).created_at DESC, (i).id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

-- ADM-103. Audit log, newest first. q matches action or target type.
CREATE FUNCTION operations.admin_sec_audit(p_q text, p_actor uuid, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('audit:view'); r daterange := operations.admin_range(p_from, p_to, 30, 366);
  lim int := operations.admin_page_limit(p_limit); off int := greatest(COALESCE(p_offset, 0), 0);
  pat text := operations.admin_search_pattern(NULLIF(btrim(p_q), ''));
  t0 timestamptz := (lower(r)::timestamp AT TIME ZONE 'Asia/Kolkata'); t1 timestamptz := (upper(r)::timestamp AT TIME ZONE 'Asia/Kolkata');
BEGIN
 IF length(p_q) > 100 THEN RAISE EXCEPTION 'Search is too long' USING ERRCODE='22023'; END IF;
 RETURN (
  WITH x AS (SELECT * FROM operations.audit_logs l
   WHERE l.occurred_at >= t0 AND l.occurred_at < t1 AND (p_actor IS NULL OR l.actor_id=p_actor)
     AND (pat IS NULL OR l.action ILIKE pat OR l.target_type ILIKE pat))
  SELECT jsonb_build_object('from', lower(r), 'to', upper(r) - 1, 'total', (SELECT count(*) FROM x), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'at', operations.admin_ts(l.occurred_at), 'action', l.action,
       'actor', operations.admin_sec_name(l.actor_id), 'targetType', l.target_type, 'targetId', l.target_id,
       'details', l.details, 'ipAddress', host(l.ip_address)) ORDER BY l.occurred_at DESC, l.id)
     FROM (SELECT * FROM x ORDER BY occurred_at DESC, id LIMIT lim OFFSET off) l), '[]'::jsonb)));
END $$;

-- ADM-104. Admin web sign-in attempts. Unknown emails are stored as digests only, so they show no account.
CREATE FUNCTION operations.admin_sec_logins(p_outcome text, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view'); r daterange := operations.admin_range(p_from, p_to, 7, 92);
  lim int := operations.admin_page_limit(p_limit); off int := greatest(COALESCE(p_offset, 0), 0);
  t0 timestamptz := (lower(r)::timestamp AT TIME ZONE 'Asia/Kolkata'); t1 timestamptz := (upper(r)::timestamp AT TIME ZONE 'Asia/Kolkata');
BEGIN
 IF p_outcome IS NOT NULL AND p_outcome NOT IN ('PASSWORD_OK','PASSWORD_FAILED','LOCKED','MFA_FAILED','SUCCESS','NOT_ADMIN') THEN
   RAISE EXCEPTION 'Unknown outcome' USING ERRCODE='22023';
 END IF;
 RETURN (
  WITH w AS (SELECT * FROM iam.login_events e WHERE e.channel='ADMIN_WEB' AND e.occurred_at >= t0 AND e.occurred_at < t1),
  x AS (SELECT * FROM w WHERE p_outcome IS NULL OR w.outcome=p_outcome)
  SELECT jsonb_build_object('from', lower(r), 'to', upper(r) - 1, 'total', (SELECT count(*) FROM x), 'limit', lim, 'offset', off,
   'byOutcome', COALESCE((SELECT jsonb_object_agg(outcome, n) FROM (SELECT outcome, count(*) n FROM w GROUP BY outcome) s), '{}'::jsonb),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'at', operations.admin_ts(e.occurred_at), 'outcome', e.outcome,
       'reason', e.reason, 'account', operations.admin_sec_name(e.user_id),
       'source', CASE WHEN e.ip_digest IS NULL THEN NULL ELSE left(e.ip_digest, 10) END) ORDER BY e.occurred_at DESC, e.id)
     FROM (SELECT * FROM x ORDER BY occurred_at DESC, id LIMIT lim OFFSET off) e), '[]'::jsonb)));
END $$;

-- ADM-105. Recorded incidents (read-only) and admin security events of the last 30 days.
CREATE FUNCTION operations.admin_sec_incidents(p_status text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view');
BEGIN
 RETURN jsonb_build_object(
  'incidents', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'severity', i.severity, 'summary', i.summary,
       'status', i.status, 'openedAt', operations.admin_ts(i.opened_at)) ORDER BY i.opened_at DESC)
     FROM (SELECT * FROM compliance.security_incidents WHERE p_status IS NULL OR status=p_status ORDER BY opened_at DESC LIMIT 200) i), '[]'::jsonb),
  'events', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'type', e.event_type, 'severity', e.severity,
       'at', operations.admin_ts(e.occurred_at), 'account', operations.admin_sec_name(e.user_id), 'details', e.details)
       ORDER BY e.occurred_at DESC)
     FROM (SELECT * FROM operations.security_events WHERE occurred_at > clock_timestamp() - interval '30 days'
           ORDER BY occurred_at DESC LIMIT 100) e), '[]'::jsonb),
  'editable', false);
END $$;

-- ADM-106. Live admin web sessions of every admin.
CREATE FUNCTION operations.admin_sec_sessions(p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view'); lim int := operations.admin_page_limit(p_limit);
  off int := greatest(COALESCE(p_offset, 0), 0); d text := current_setting('app.admin_session_digest', true);
  canRevoke boolean := iam.admin_can(a, 'security:manage');
BEGIN
 RETURN (
  WITH x AS (SELECT * FROM iam.sessions s WHERE s.kind='ADMIN_WEB' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp())
  SELECT jsonb_build_object('total', (SELECT count(*) FROM x), 'limit', lim, 'offset', off, 'canRevoke', canRevoke,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'admin', operations.admin_sec_name(s.user_id),
       'createdAt', operations.admin_ts(s.created_at), 'lastActiveAt', operations.admin_ts(s.last_active_at),
       'expiresAt', operations.admin_ts(s.expires_at), 'userAgent', s.user_agent, 'ipAddress', host(s.ip_address),
       'current', s.token_digest=d) ORDER BY s.last_active_at DESC, s.id)
     FROM (SELECT * FROM x ORDER BY last_active_at DESC, id LIMIT lim OFFSET off) s), '[]'::jsonb)));
END $$;

-- ADM-107. Maker-checker workflows. Definitions are fixed by the schema; decisions are recorded by the
-- finance services, never from the admin web. No amounts are shown here.
CREATE FUNCTION operations.admin_sec_workflows() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view');
BEGIN
 RETURN jsonb_build_object(
  'workflows', (SELECT jsonb_agg(jsonb_build_object('kind', w.kind, 'name', w.name, 'makerPermission', 'finance:initiate',
       'checkerPermission', 'finance:approve', 'rule', 'The checker must be a different admin from the maker.',
       'decisions', (SELECT count(*) FROM finance.approvals ap WHERE CASE w.kind WHEN 'REFUND' THEN ap.refund_request_id IS NOT NULL
                       WHEN 'SETTLEMENT' THEN ap.settlement_id IS NOT NULL ELSE ap.payout_change_id IS NOT NULL END),
       'lastDecisionAt', operations.admin_ts((SELECT max(ap.decided_at) FROM finance.approvals ap WHERE CASE w.kind
                       WHEN 'REFUND' THEN ap.refund_request_id IS NOT NULL WHEN 'SETTLEMENT' THEN ap.settlement_id IS NOT NULL
                       ELSE ap.payout_change_id IS NOT NULL END))) ORDER BY w.n)
    FROM (VALUES (1,'REFUND','Refund approval'),(2,'SETTLEMENT','Owner settlement approval'),(3,'PAYOUT_CHANGE','Payout account change')) w(n, kind, name)),
  'recent', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', ap.id,
       'kind', CASE WHEN ap.refund_request_id IS NOT NULL THEN 'REFUND' WHEN ap.settlement_id IS NOT NULL THEN 'SETTLEMENT' ELSE 'PAYOUT_CHANGE' END,
       'decision', ap.decision, 'decidedAt', operations.admin_ts(ap.decided_at),
       'maker', operations.admin_sec_name(ap.maker_id), 'checker', operations.admin_sec_name(ap.checker_id)) ORDER BY ap.decided_at DESC)
     FROM (SELECT * FROM finance.approvals ORDER BY decided_at DESC LIMIT 20) ap), '[]'::jsonb),
  'decisionsEnabled', false);
END $$;

-- ADM-108. Retention policies (latest version per category), active legal holds and privacy request counts.
CREATE FUNCTION operations.admin_sec_privacy() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:view');
BEGIN
 RETURN jsonb_build_object(
  'retention', COALESCE((SELECT jsonb_agg(jsonb_build_object('category', p.record_category, 'version', p.version,
       'retentionDays', p.retention_days, 'effectiveAt', operations.admin_ts(p.effective_at),
       'versions', (SELECT count(*) FROM compliance.retention_policies q WHERE q.record_category=p.record_category)) ORDER BY p.record_category)
     FROM (SELECT DISTINCT ON (record_category) * FROM compliance.retention_policies
           WHERE effective_at <= clock_timestamp() ORDER BY record_category, version DESC) p), '[]'::jsonb),
  'legalHolds', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'user', operations.admin_sec_name(h.user_id),
       'reason', h.reason, 'placedAt', operations.admin_ts(h.placed_at)) ORDER BY h.placed_at DESC)
     FROM (SELECT * FROM compliance.legal_holds WHERE released_at IS NULL ORDER BY placed_at DESC LIMIT 100) h), '[]'::jsonb),
  'releasedHolds', (SELECT count(*) FROM compliance.legal_holds WHERE released_at IS NOT NULL),
  'requests', COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', kind, 'status', status, 'count', n) ORDER BY kind, status)
     FROM (SELECT kind, status, count(*) n FROM compliance.privacy_requests GROUP BY kind, status) s), '[]'::jsonb),
  'editable', false);
END $$;

-- 5. Write gateways (pitchgo_security_owner) -------------------------------------------------
-- iam.guard_user_status (identity) records the status history and revokes every session of a user who
-- stops being ACTIVE, so the gateways below only change the status.

-- Raises unless the target is another admin that the actor may change.
CREATE FUNCTION operations.security_target(p_actor uuid, p_user uuid) RETURNS iam.users
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE u iam.users;
BEGIN
 SELECT * INTO u FROM iam.users WHERE id=p_user FOR UPDATE;
 IF NOT FOUND OR NOT iam.is_admin_user(p_user) THEN RAISE EXCEPTION 'Admin not found' USING ERRCODE='P0002'; END IF;
 IF p_user=p_actor THEN RAISE EXCEPTION 'You cannot change your own account here' USING ERRCODE='42501'; END IF;
 IF EXISTS (SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=p_user AND r.code='SUPER_ADMIN')
    AND NOT EXISTS (SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id WHERE ur.user_id=p_actor AND r.code='SUPER_ADMIN') THEN
   RAISE EXCEPTION 'Only a super admin can change a super admin' USING ERRCODE='42501';
 END IF;
 RETURN u;
END $$;

-- True when p_user is the only ACTIVE super admin.
CREATE FUNCTION operations.security_last_super(p_user uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id JOIN iam.users u ON u.id=ur.user_id
                WHERE ur.user_id=p_user AND r.code='SUPER_ADMIN' AND u.status='ACTIVE')
    AND NOT EXISTS (SELECT 1 FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id JOIN iam.users u ON u.id=ur.user_id
                    WHERE ur.user_id<>p_user AND r.code='SUPER_ADMIN' AND u.status='ACTIVE')
$$;

CREATE FUNCTION operations.security_admin_status(p_user uuid, p_status text, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:manage'); u iam.users; n int := 0;
  reason text := NULLIF(btrim(p_reason), '');
BEGIN
 -- One change at a time, so two admins can't each suspend the other last super admin.
 PERFORM pg_advisory_xact_lock(hashtext('pitchgo.admin_accounts'));
 IF p_status NOT IN ('ACTIVE','SUSPENDED') THEN RAISE EXCEPTION 'Status must be ACTIVE or SUSPENDED' USING ERRCODE='22023'; END IF;
 IF reason IS NULL OR length(reason) NOT BETWEEN 3 AND 300 THEN
   RAISE EXCEPTION 'Give a reason of 3 to 300 characters' USING ERRCODE='22023';
 END IF;
 u := operations.security_target(a, p_user);
 IF u.status = p_status THEN RAISE EXCEPTION 'The account is already %', lower(p_status) USING ERRCODE='55000'; END IF;
 IF u.status NOT IN ('ACTIVE','SUSPENDED') THEN RAISE EXCEPTION 'Only active or suspended accounts can be changed' USING ERRCODE='55000'; END IF;
 IF p_status='SUSPENDED' AND operations.security_last_super(p_user) THEN
   RAISE EXCEPTION 'This is the last active super admin' USING ERRCODE='55000';
 END IF;
 SELECT count(*) INTO n FROM iam.sessions WHERE user_id=p_user AND revoked_at IS NULL AND expires_at>clock_timestamp();
 UPDATE iam.users SET status=p_status WHERE id=p_user;  -- the trigger records history and revokes sessions
 IF p_status='ACTIVE' THEN n := 0; END IF;
 INSERT INTO operations.security_events(id, user_id, event_type, severity, occurred_at, details)
 VALUES (gen_random_uuid(), p_user, CASE p_status WHEN 'SUSPENDED' THEN 'ADMIN_SUSPENDED' ELSE 'ADMIN_REACTIVATED' END,
         'MEDIUM', clock_timestamp(), jsonb_build_object('by', a));
 PERFORM operations.admin_audit(a, CASE p_status WHEN 'SUSPENDED' THEN 'admin.admin_suspended' ELSE 'admin.admin_reactivated' END,
   'iam.user', p_user, jsonb_build_object('from', u.status, 'to', p_status, 'reason', reason, 'sessionsRevoked', n));
 RETURN operations.admin_sec_person(p_user) || jsonb_build_object('sessionsRevoked', n);
END $$;

CREATE FUNCTION operations.security_admin_roles(p_user uuid, p_roles text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('admins:manage'); u iam.users; before text[]; after text[];
BEGIN
 PERFORM pg_advisory_xact_lock(hashtext('pitchgo.admin_accounts'));
 after := ARRAY(SELECT DISTINCT x FROM unnest(p_roles) x ORDER BY x);
 IF cardinality(after) = 0 OR NOT after <@ iam.admin_roles() THEN
   RAISE EXCEPTION 'Choose one or more admin roles' USING ERRCODE='22023';
 END IF;
 u := operations.security_target(a, p_user);
 before := ARRAY(SELECT r.code FROM iam.user_roles ur JOIN iam.roles r ON r.id=ur.role_id
                 WHERE ur.user_id=p_user AND r.code=ANY(iam.admin_roles()) ORDER BY r.code);
 IF before = after THEN RAISE EXCEPTION 'Nothing changed' USING ERRCODE='55000'; END IF;
 IF 'SUPER_ADMIN'=ANY(before) AND NOT 'SUPER_ADMIN'=ANY(after) AND operations.security_last_super(p_user) THEN
   RAISE EXCEPTION 'This is the last active super admin' USING ERRCODE='55000';
 END IF;
 INSERT INTO iam.user_roles(id, user_id, role_id)
 SELECT gen_random_uuid(), p_user, r.id FROM iam.roles r WHERE r.code=ANY(after) AND NOT r.code=ANY(before);
 DELETE FROM iam.user_roles ur USING iam.roles r
  WHERE r.id=ur.role_id AND ur.user_id=p_user AND r.code=ANY(before) AND NOT r.code=ANY(after);
 INSERT INTO operations.security_events(id, user_id, event_type, severity, occurred_at, details)
 VALUES (gen_random_uuid(), p_user, 'ADMIN_ROLES_CHANGED', 'MEDIUM', clock_timestamp(), jsonb_build_object('by', a));
 PERFORM operations.admin_audit(a, 'admin.admin_roles_changed', 'iam.user', p_user,
   jsonb_build_object('from', to_jsonb(before), 'to', to_jsonb(after)));
 RETURN operations.admin_sec_person(p_user);
END $$;

CREATE FUNCTION operations.security_session_revoke(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('security:manage'); s iam.sessions;
BEGIN
 SELECT * INTO s FROM iam.sessions WHERE id=p_session AND kind='ADMIN_WEB' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session not found' USING ERRCODE='P0002'; END IF;
 IF s.user_id=a THEN RAISE EXCEPTION 'Manage your own sessions under Account, Sessions' USING ERRCODE='42501'; END IF;
 PERFORM operations.security_target(a, s.user_id);
 IF s.revoked_at IS NOT NULL OR s.expires_at<=clock_timestamp() THEN
   RAISE EXCEPTION 'The session has already ended' USING ERRCODE='55000';
 END IF;
 UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE id=p_session;
 PERFORM operations.admin_audit(a, 'admin.session_revoked_by_admin', 'iam.session', p_session, jsonb_build_object('admin', s.user_id));
 RETURN jsonb_build_object('id', p_session, 'revoked', true);
END $$;

CREATE FUNCTION operations.security_invite(p_email text, p_name text, p_roles text[], p_days int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('admins:manage'); e text := lower(btrim(p_email)); n text := btrim(p_name);
  rs text[] := ARRAY(SELECT DISTINCT x FROM unnest(p_roles) x ORDER BY x); i iam.admin_invitations;
BEGIN
 IF e IS NULL OR e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(e) > 254 THEN RAISE EXCEPTION 'Enter a valid email' USING ERRCODE='22023'; END IF;
 IF n IS NULL OR length(n) NOT BETWEEN 2 AND 80 THEN RAISE EXCEPTION 'Name must be 2 to 80 characters' USING ERRCODE='22023'; END IF;
 IF cardinality(rs) = 0 OR NOT rs <@ iam.admin_roles() THEN RAISE EXCEPTION 'Choose one or more admin roles' USING ERRCODE='22023'; END IF;
 IF p_days IS NULL OR p_days NOT BETWEEN 1 AND 14 THEN RAISE EXCEPTION 'Expiry must be 1 to 14 days' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtext('pitchgo.admin_invite:' || e));
 IF EXISTS (SELECT 1 FROM iam.users u WHERE lower(u.email)=e AND iam.is_admin_user(u.id)) THEN
   RAISE EXCEPTION 'This email already belongs to an admin' USING ERRCODE='23505';
 END IF;
 IF EXISTS (SELECT 1 FROM iam.admin_invitations x WHERE x.email=e AND operations.admin_sec_invite_status(x)='PENDING') THEN
   RAISE EXCEPTION 'A pending invitation for this email already exists' USING ERRCODE='23505';
 END IF;
 INSERT INTO iam.admin_invitations(id, email, display_name, roles, invited_by, created_at, expires_at)
 VALUES (gen_random_uuid(), e, n, rs, a, clock_timestamp(), clock_timestamp() + make_interval(days => p_days))
 RETURNING * INTO i;
 PERFORM operations.admin_audit(a, 'admin.admin_invited', 'iam.admin_invitation', i.id,
   jsonb_build_object('email', e, 'roles', to_jsonb(rs), 'expiresInDays', p_days));
 RETURN operations.admin_sec_invite_json(i);
END $$;

CREATE FUNCTION operations.security_invite_revoke(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('admins:manage'); i iam.admin_invitations;
BEGIN
 SELECT * INTO i FROM iam.admin_invitations WHERE id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invitation not found' USING ERRCODE='P0002'; END IF;
 IF operations.admin_sec_invite_status(i) <> 'PENDING' THEN RAISE EXCEPTION 'Only a pending invitation can be revoked' USING ERRCODE='55000'; END IF;
 UPDATE iam.admin_invitations SET revoked_at=clock_timestamp(), revoked_by=a WHERE id=p_id RETURNING * INTO i;
 PERFORM operations.admin_audit(a, 'admin.admin_invitation_revoked', 'iam.admin_invitation', p_id, jsonb_build_object('email', i.email));
 RETURN operations.admin_sec_invite_json(i);
END $$;

-- 6. Ownership and grants ---------------------------------------------------------------------
DO $$
DECLARE f text;
 read_helpers text[] := ARRAY['operations.admin_sec_person(uuid)','operations.admin_sec_name(uuid)',
   'operations.admin_sec_invite_status(iam.admin_invitations)','operations.admin_sec_invite_json(iam.admin_invitations)'];
 reads text[] := ARRAY['operations.admin_sec_admins(text,text,int,int)','operations.admin_sec_admin(uuid)',
   'operations.admin_sec_roles()','operations.admin_sec_invitations(text,int,int)',
   'operations.admin_sec_audit(text,uuid,date,date,int,int)','operations.admin_sec_logins(text,date,date,int,int)',
   'operations.admin_sec_incidents(text)','operations.admin_sec_sessions(int,int)','operations.admin_sec_workflows()',
   'operations.admin_sec_privacy()'];
 write_helpers text[] := ARRAY['operations.security_target(uuid,uuid)','operations.security_last_super(uuid)'];
 writes text[] := ARRAY['operations.security_admin_status(uuid,text,text)','operations.security_admin_roles(uuid,text[])',
   'operations.security_session_revoke(uuid)','operations.security_invite(text,text,text[],int)',
   'operations.security_invite_revoke(uuid)'];
BEGIN
 FOREACH f IN ARRAY read_helpers || reads LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_admin_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 FOREACH f IN ARRAY write_helpers || writes LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_security_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 -- The writer returns the same JSON shapes as the reader.
 EXECUTE 'GRANT EXECUTE ON FUNCTION operations.admin_sec_person(uuid), operations.admin_sec_name(uuid),
   operations.admin_sec_invite_status(iam.admin_invitations), operations.admin_sec_invite_json(iam.admin_invitations)
   TO pitchgo_security_owner';
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY reads || writes LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;

-- The reader helpers read these tables as pitchgo_admin_owner; the writer calls them too.
GRANT SELECT ON iam.login_events TO pitchgo_admin_owner;
GRANT SELECT (id, user_id, disabled_at) ON iam.mfa_factors TO pitchgo_security_owner;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM pg_class WHERE oid='iam.mfa_factors'::regclass AND relrowsecurity) THEN
   CREATE POLICY security_owner_read ON iam.mfa_factors FOR SELECT TO pitchgo_security_owner USING (iam.is_admin_user(user_id));
 END IF;
END $$;
