-- Admin web authentication and authorization (docs/admin-web-plan.md, Phase 1).
-- Passwords stay with the identity provider (Firebase). This migration stores admin
-- authorization, the TOTP second factor, MFA challenges, admin web sessions, login
-- attempts, security events and an append-only audit log.
-- Administrative migration. Grants to pitchgo_app are the minimum the admin auth API needs.

-- 1. Admin roles. SUPER_ADMIN, FINANCE_ADMIN and SUPPORT_ADMIN were seeded by the catalogue.
INSERT INTO iam.roles(id,code,name) VALUES
 (md5('role:OPERATIONS_ADMIN')::uuid,'OPERATIONS_ADMIN','Operations Admin'),
 (md5('role:VERIFICATION_ADMIN')::uuid,'VERIFICATION_ADMIN','Verification Admin'),
 (md5('role:MARKETING_ADMIN')::uuid,'MARKETING_ADMIN','Marketing Admin'),
 (md5('role:SECURITY_ADMIN')::uuid,'SECURITY_ADMIN','Security Admin'),
 (md5('role:AUDITOR')::uuid,'AUDITOR','Auditor')
ON CONFLICT(code) DO NOTHING;

-- 2. Admin permissions. Mirrors admin-web/src/permissions/roles.ts; this copy is authoritative.
INSERT INTO iam.permissions(id,code,description)
SELECT md5('permission:'||code)::uuid, code, description FROM (VALUES
 ('dashboard:view','View dashboards and metrics'),
 ('users:view','View customer accounts'),
 ('users:manage','Suspend, restore and process customer accounts'),
 ('owners:view','View ground owners and applications'),
 ('owners:verify','Verify owner KYC, bank accounts and decide applications'),
 ('owners:manage','Manage owner accounts and organizations'),
 ('grounds:view','View grounds'),
 ('grounds:verify','Verify grounds, images and pricing'),
 ('grounds:manage','Manage ground areas, facilities, hours and closures'),
 ('bookings:view','View bookings'),
 ('bookings:manage','Manage bookings through the booking engine'),
 ('finance:view','View payments, refunds, settlements and ledger'),
 ('finance:initiate','Initiate financial operations (maker)'),
 ('finance:approve','Approve financial operations (checker)'),
 ('finance:configure','Configure commission and tax'),
 ('masters:view','View master data'),
 ('masters:manage','Manage master data'),
 ('marketing:view','View marketing content'),
 ('marketing:manage','Manage marketing content and notifications'),
 ('support:view','View support tickets and disputes'),
 ('support:manage','Handle support tickets, disputes and moderation'),
 ('reports:view','View reports'),
 ('reports:export','Export reports'),
 ('audit:view','View audit logs'),
 ('security:view','View security monitoring'),
 ('security:manage','Manage security incidents, sessions and privacy'),
 ('admins:manage','Manage admin users, roles and invitations'),
 ('settings:view','View platform configuration'),
 ('settings:manage','Change platform configuration')
) AS p(code,description)
ON CONFLICT(code) DO NOTHING;

INSERT INTO iam.role_permissions(id,role_id,permission_id)
SELECT md5('role_permission:'||m.role_code||':'||m.permission_code)::uuid, r.id, p.id
FROM (VALUES
 ('SUPER_ADMIN','dashboard:view'),('SUPER_ADMIN','users:view'),('SUPER_ADMIN','owners:view'),('SUPER_ADMIN','grounds:view'),
 ('SUPER_ADMIN','bookings:view'),('SUPER_ADMIN','finance:view'),('SUPER_ADMIN','masters:view'),('SUPER_ADMIN','masters:manage'),
 ('SUPER_ADMIN','marketing:view'),('SUPER_ADMIN','support:view'),('SUPER_ADMIN','reports:view'),('SUPER_ADMIN','audit:view'),
 ('SUPER_ADMIN','security:view'),('SUPER_ADMIN','security:manage'),('SUPER_ADMIN','admins:manage'),('SUPER_ADMIN','settings:view'),
 ('SUPER_ADMIN','settings:manage'),
 ('OPERATIONS_ADMIN','dashboard:view'),('OPERATIONS_ADMIN','users:view'),('OPERATIONS_ADMIN','users:manage'),('OPERATIONS_ADMIN','owners:view'),
 ('OPERATIONS_ADMIN','owners:manage'),('OPERATIONS_ADMIN','grounds:view'),('OPERATIONS_ADMIN','grounds:manage'),('OPERATIONS_ADMIN','bookings:view'),
 ('OPERATIONS_ADMIN','bookings:manage'),('OPERATIONS_ADMIN','masters:view'),('OPERATIONS_ADMIN','reports:view'),
 ('VERIFICATION_ADMIN','dashboard:view'),('VERIFICATION_ADMIN','owners:view'),('VERIFICATION_ADMIN','owners:verify'),
 ('VERIFICATION_ADMIN','grounds:view'),('VERIFICATION_ADMIN','grounds:verify'),
 ('FINANCE_ADMIN','dashboard:view'),('FINANCE_ADMIN','bookings:view'),('FINANCE_ADMIN','finance:view'),('FINANCE_ADMIN','finance:initiate'),
 ('FINANCE_ADMIN','finance:approve'),('FINANCE_ADMIN','finance:configure'),('FINANCE_ADMIN','masters:view'),('FINANCE_ADMIN','reports:view'),
 ('FINANCE_ADMIN','reports:export'),
 ('SUPPORT_ADMIN','dashboard:view'),('SUPPORT_ADMIN','users:view'),('SUPPORT_ADMIN','bookings:view'),('SUPPORT_ADMIN','grounds:view'),
 ('SUPPORT_ADMIN','support:view'),('SUPPORT_ADMIN','support:manage'),
 ('MARKETING_ADMIN','dashboard:view'),('MARKETING_ADMIN','grounds:view'),('MARKETING_ADMIN','marketing:view'),('MARKETING_ADMIN','marketing:manage'),
 ('MARKETING_ADMIN','reports:view'),
 ('SECURITY_ADMIN','dashboard:view'),('SECURITY_ADMIN','audit:view'),('SECURITY_ADMIN','security:view'),('SECURITY_ADMIN','security:manage'),
 ('SECURITY_ADMIN','settings:view'),
 ('AUDITOR','dashboard:view'),('AUDITOR','users:view'),('AUDITOR','owners:view'),('AUDITOR','grounds:view'),('AUDITOR','bookings:view'),
 ('AUDITOR','finance:view'),('AUDITOR','masters:view'),('AUDITOR','support:view'),('AUDITOR','reports:view'),('AUDITOR','audit:view'),
 ('AUDITOR','security:view'),('AUDITOR','settings:view')
) AS m(role_code,permission_code)
JOIN iam.roles r ON r.code=m.role_code
JOIN iam.permissions p ON p.code=m.permission_code
ON CONFLICT(role_id,permission_id) DO NOTHING;

-- 3. Admin emails are unique (case-insensitive) so sign-in resolves to one account.
CREATE UNIQUE INDEX ux_users_email_ci ON iam.users (lower(email)) WHERE email IS NOT NULL;
ALTER TABLE iam.users ADD CONSTRAINT user_phone_format CHECK(phone IS NULL OR phone ~ '^\+[1-9][0-9]{7,14}$');

-- 4. Second factor. The TOTP secret is AES-GCM encrypted by the API; the database never sees plaintext.
CREATE TABLE iam.mfa_factors (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES iam.users(id),
  kind text NOT NULL CHECK(kind='TOTP'),
  secret_ciphertext bytea NOT NULL CHECK(octet_length(secret_ciphertext)>=28),
  last_used_step bigint NOT NULL DEFAULT 0 CHECK(last_used_step>=0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  disabled_at timestamptz
);
CREATE UNIQUE INDEX ux_mfa_factors_active ON iam.mfa_factors(user_id) WHERE disabled_at IS NULL;

ALTER TABLE iam.mfa_challenges
  ADD COLUMN attempts integer NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 5),
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD CONSTRAINT mfa_challenge_digest_unique UNIQUE(challenge_digest),
  ADD CONSTRAINT mfa_challenge_digest_nonblank CHECK(btrim(challenge_digest)<>'');

-- 5. Sessions: distinguish admin web sessions from mobile ones and keep what session management shows.
ALTER TABLE iam.sessions
  ADD COLUMN kind text NOT NULL DEFAULT 'MOBILE' CHECK(kind IN ('MOBILE','ADMIN_WEB')),
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN last_active_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN user_agent text CHECK(user_agent IS NULL OR length(user_agent)<=512),
  ADD COLUMN ip_address inet,
  ADD CONSTRAINT session_window CHECK(expires_at>created_at AND last_active_at>=created_at);
CREATE INDEX ix_sessions_active ON iam.sessions(user_id,kind) WHERE revoked_at IS NULL;

-- 6. Login attempts. Unknown emails are recorded by digest only, so lockout behaves the same for every email.
ALTER TABLE iam.login_events
  ADD COLUMN email_digest text,
  ADD COLUMN channel text NOT NULL DEFAULT 'MOBILE' CHECK(channel IN ('MOBILE','ADMIN_WEB')),
  ADD COLUMN reason text,
  ADD CONSTRAINT login_outcome_valid CHECK(outcome IN ('PASSWORD_OK','PASSWORD_FAILED','LOCKED','MFA_FAILED','SUCCESS','NOT_ADMIN'));
CREATE INDEX ix_login_events_email ON iam.login_events(email_digest,occurred_at) WHERE email_digest IS NOT NULL;

-- 7. Audit and security events carry details; audit rows are append-only.
ALTER TABLE operations.audit_logs
  ADD COLUMN details jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN ip_address inet;
CREATE INDEX ix_audit_logs_actor ON operations.audit_logs(actor_id,occurred_at);
CREATE INDEX ix_audit_logs_occurred ON operations.audit_logs(occurred_at);

ALTER TABLE operations.security_events
  ADD COLUMN details jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD CONSTRAINT security_severity_valid CHECK(severity IN ('INFO','LOW','MEDIUM','HIGH','CRITICAL'));

CREATE FUNCTION operations.guard_audit_immutable() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 RAISE EXCEPTION 'audit log is append-only';
END $$;
CREATE TRIGGER audit_logs_immutable BEFORE UPDATE OR DELETE ON operations.audit_logs FOR EACH ROW EXECUTE FUNCTION operations.guard_audit_immutable();
CREATE TRIGGER audit_logs_no_truncate BEFORE TRUNCATE ON operations.audit_logs FOR EACH STATEMENT EXECUTE FUNCTION operations.guard_audit_immutable();
REVOKE ALL ON FUNCTION operations.guard_audit_immutable() FROM PUBLIC;

-- 8. Row-level security. iam and operations tables are FORCE RLS with no policies (deny all).
-- These policies open only admin-related rows to the runtime role: customers, mobile sessions
-- and mobile login events stay invisible. Policies chain through iam.user_roles, which itself
-- only exposes admin-role assignments, so no SECURITY DEFINER helper is needed.
ALTER TABLE iam.mfa_factors ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.mfa_factors FORCE ROW LEVEL SECURITY;

DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  CREATE POLICY admin_auth_read ON iam.roles FOR SELECT TO pitchgo_app USING (true);
  CREATE POLICY admin_auth_read ON iam.permissions FOR SELECT TO pitchgo_app USING (true);
  CREATE POLICY admin_auth_read ON iam.role_permissions FOR SELECT TO pitchgo_app USING (true);
  CREATE POLICY admin_auth_read ON iam.user_roles FOR SELECT TO pitchgo_app
   USING (role_id IN (SELECT id FROM iam.roles WHERE code IN ('SUPER_ADMIN','OPERATIONS_ADMIN','VERIFICATION_ADMIN','FINANCE_ADMIN','SUPPORT_ADMIN','MARKETING_ADMIN','SECURITY_ADMIN','AUDITOR')));

  CREATE POLICY admin_auth_read ON iam.users FOR SELECT TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=users.id));
  CREATE POLICY admin_auth_update ON iam.users FOR UPDATE TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=users.id))
   WITH CHECK (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=users.id));

  CREATE POLICY admin_auth_read ON iam.mfa_factors FOR SELECT TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=mfa_factors.user_id));
  CREATE POLICY admin_auth_update ON iam.mfa_factors FOR UPDATE TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=mfa_factors.user_id));

  CREATE POLICY admin_auth_read ON iam.mfa_challenges FOR SELECT TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=mfa_challenges.user_id));
  CREATE POLICY admin_auth_insert ON iam.mfa_challenges FOR INSERT TO pitchgo_app
   WITH CHECK (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=mfa_challenges.user_id));
  CREATE POLICY admin_auth_update ON iam.mfa_challenges FOR UPDATE TO pitchgo_app
   USING (EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=mfa_challenges.user_id));

  CREATE POLICY admin_auth_read ON iam.sessions FOR SELECT TO pitchgo_app USING (kind='ADMIN_WEB');
  CREATE POLICY admin_auth_insert ON iam.sessions FOR INSERT TO pitchgo_app
   WITH CHECK (kind='ADMIN_WEB' AND EXISTS(SELECT 1 FROM iam.user_roles ur WHERE ur.user_id=sessions.user_id));
  CREATE POLICY admin_auth_update ON iam.sessions FOR UPDATE TO pitchgo_app USING (kind='ADMIN_WEB') WITH CHECK (kind='ADMIN_WEB');

  CREATE POLICY admin_auth_read ON iam.login_events FOR SELECT TO pitchgo_app USING (channel='ADMIN_WEB');
  CREATE POLICY admin_auth_insert ON iam.login_events FOR INSERT TO pitchgo_app WITH CHECK (channel='ADMIN_WEB');

  CREATE POLICY admin_auth_read ON operations.audit_logs FOR SELECT TO pitchgo_app USING (action LIKE 'admin.%');
  CREATE POLICY admin_auth_insert ON operations.audit_logs FOR INSERT TO pitchgo_app WITH CHECK (action LIKE 'admin.%');
  CREATE POLICY admin_auth_read ON operations.security_events FOR SELECT TO pitchgo_app USING (event_type LIKE 'ADMIN\_%');
  CREATE POLICY admin_auth_insert ON operations.security_events FOR INSERT TO pitchgo_app WITH CHECK (event_type LIKE 'ADMIN\_%');
 END IF;
END $$;

-- 9. Least-privilege runtime grants. Role assignment and MFA enrolment remain administrative (CLI).
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT USAGE ON SCHEMA iam, operations TO pitchgo_app;
  GRANT SELECT ON iam.roles, iam.permissions, iam.role_permissions, iam.user_roles TO pitchgo_app;
  GRANT SELECT ON iam.users TO pitchgo_app;
  GRANT UPDATE(display_name, phone) ON iam.users TO pitchgo_app;
  GRANT SELECT ON iam.mfa_factors TO pitchgo_app;
  GRANT UPDATE(last_used_step) ON iam.mfa_factors TO pitchgo_app;
  GRANT SELECT, INSERT ON iam.mfa_challenges TO pitchgo_app;
  GRANT UPDATE(attempts, consumed_at) ON iam.mfa_challenges TO pitchgo_app;
  GRANT SELECT, INSERT ON iam.sessions TO pitchgo_app;
  GRANT UPDATE(last_active_at, revoked_at) ON iam.sessions TO pitchgo_app;
  GRANT SELECT, INSERT ON iam.login_events TO pitchgo_app;
  GRANT SELECT, INSERT ON operations.audit_logs, operations.security_events TO pitchgo_app;
 END IF;
END $$;
