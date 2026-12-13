-- 0017 Mobile identity in PostgreSQL (architecture-review Phase 1, items 11-12, identity slice).
-- Administrative migration.
--
-- Replaces the API's in-memory customer users and sessions with iam.users, iam.user_profiles and
-- iam.sessions (kind MOBILE).
--
-- Security model:
--  * The API keeps a single runtime role, pitchgo_app, so connection pooling works.
--  * Each request transaction calls iam.mobile_bind(<sha256 of the bearer token>). If the
--    session is live it sets two transaction-local settings:
--      app.session_digest  read by iam.session_actor(), which every customer RLS policy uses
--      app.actor_id        read by the booking gateways (reservation.tx_actor, booking_r9.sql)
--  * Customer policies resolve the actor from the token digest through iam.session_actor(),
--    which re-checks the session on every statement. pitchgo_app cannot read other customers'
--    MOBILE session digests, so a compromised API process cannot act as a customer without
--    that customer's token (unlike setting app.actor_id alone).
--  * Sign-in, refresh and deletion need rows the caller can't see yet, so they run as
--    SECURITY DEFINER gateways owned by pitchgo_identity_owner: NOLOGIN, no superuser, no
--    BYPASSRLS, no members (same pattern as pitchgo_booking_owner in booking_r9.sql).

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_identity_owner') THEN
   CREATE ROLE pitchgo_identity_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_identity_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_identity_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_identity_owner') THEN
   RAISE EXCEPTION 'pitchgo_identity_owner must have no members';
 END IF;
END $$;

-- 1. Schema.
-- Before this migration the API kept mobile sessions in memory; MOBILE rows can only be test data.
DELETE FROM iam.sessions WHERE kind='MOBILE';
ALTER TABLE iam.sessions
  ADD COLUMN installation_id uuid,
  ADD COLUMN platform text CHECK (platform IN ('ANDROID','IOS')),
  ADD COLUMN app_version text CHECK (length(app_version) BETWEEN 1 AND 40),
  ADD CONSTRAINT mobile_session_device CHECK (kind<>'MOBILE' OR (installation_id IS NOT NULL AND platform IS NOT NULL AND app_version IS NOT NULL));
CREATE INDEX ix_sessions_mobile_live ON iam.sessions(user_id, installation_id) WHERE kind='MOBILE' AND revoked_at IS NULL;

ALTER TABLE iam.user_profiles
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ADD COLUMN player_type text CHECK (player_type IN ('BATSMAN','BOWLER','ALL_ROUNDER','WICKET_KEEPER')),
  ADD COLUMN preferred_format text REFERENCES master.match_formats(code),
  ADD COLUMN home_city text CHECK (length(btrim(home_city)) BETWEEN 1 AND 100 AND home_city !~ '[[:cntrl:]]'),
  ADD COLUMN selected_city text CHECK (length(selected_city) BETWEEN 1 AND 80),
  ADD COLUMN updated_at timestamptz NOT NULL DEFAULT clock_timestamp();

ALTER TABLE compliance.privacy_requests
  ADD CONSTRAINT privacy_request_kind CHECK (kind IN ('DELETION','EXPORT')),
  ADD CONSTRAINT privacy_request_status CHECK (status IN ('PENDING','IN_PROGRESS','COMPLETED','REJECTED'));

-- 2. Owner privileges (explicit table grants plus policies scoped TO the owner only).
GRANT USAGE ON SCHEMA iam, compliance TO pitchgo_identity_owner;
GRANT SELECT, INSERT, UPDATE(status) ON iam.users TO pitchgo_identity_owner;
GRANT SELECT, INSERT ON iam.user_profiles TO pitchgo_identity_owner;
-- UPDATE(revoked_at) on every kind: the iam.users status trigger revokes all of a user's sessions.
GRANT SELECT, INSERT, DELETE, UPDATE(revoked_at) ON iam.sessions TO pitchgo_identity_owner;
GRANT INSERT ON iam.account_status_history TO pitchgo_identity_owner;
GRANT INSERT ON compliance.privacy_requests, compliance.deletion_requests TO pitchgo_identity_owner;

CREATE POLICY identity_owner_all ON iam.users FOR SELECT TO pitchgo_identity_owner USING (true);
CREATE POLICY identity_owner_insert ON iam.users FOR INSERT TO pitchgo_identity_owner WITH CHECK (status='ACTIVE');
CREATE POLICY identity_owner_update ON iam.users FOR UPDATE TO pitchgo_identity_owner USING (true) WITH CHECK (true);
CREATE POLICY identity_owner_all ON iam.user_profiles FOR SELECT TO pitchgo_identity_owner USING (true);
CREATE POLICY identity_owner_insert ON iam.user_profiles FOR INSERT TO pitchgo_identity_owner WITH CHECK (true);
CREATE POLICY identity_owner_all ON iam.sessions FOR SELECT TO pitchgo_identity_owner USING (true);
CREATE POLICY identity_owner_insert ON iam.sessions FOR INSERT TO pitchgo_identity_owner WITH CHECK (kind='MOBILE');
CREATE POLICY identity_owner_update ON iam.sessions FOR UPDATE TO pitchgo_identity_owner USING (true) WITH CHECK (true);
CREATE POLICY identity_owner_delete ON iam.sessions FOR DELETE TO pitchgo_identity_owner USING (kind='MOBILE');
CREATE POLICY identity_owner_insert ON iam.account_status_history FOR INSERT TO pitchgo_identity_owner WITH CHECK (true);
CREATE POLICY identity_owner_insert ON compliance.privacy_requests FOR INSERT TO pitchgo_identity_owner WITH CHECK (true);
CREATE POLICY identity_owner_insert ON compliance.deletion_requests FOR INSERT TO pitchgo_identity_owner WITH CHECK (true);

-- 3. Actor resolution.
CREATE FUNCTION iam.session_actor() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT s.user_id FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
 WHERE s.token_digest=current_setting('app.session_digest', true) AND s.kind='MOBILE'
   AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp() AND u.status='ACTIVE'
$$;

CREATE FUNCTION iam.mobile_bind(p_digest text)
RETURNS TABLE(o_session uuid, o_user uuid, o_firebase_uid text, o_installation uuid, o_platform text, o_app_version text, o_expires timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record;
BEGIN
 PERFORM set_config('app.session_digest', '', true);
 PERFORM set_config('app.actor_id', '', true);
 IF p_digest IS NULL OR p_digest !~ '^[0-9a-f]{64}$' THEN RETURN; END IF;
 SELECT s.id, s.user_id, u.firebase_uid, s.installation_id, s.platform, s.app_version, s.expires_at INTO r
 FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
 WHERE s.token_digest=p_digest AND s.kind='MOBILE' AND s.revoked_at IS NULL
   AND s.expires_at>clock_timestamp() AND u.status='ACTIVE';
 IF NOT FOUND THEN RETURN; END IF;
 PERFORM set_config('app.session_digest', p_digest, true);
 PERFORM set_config('app.actor_id', r.user_id::text, true);
 o_session:=r.id; o_user:=r.user_id; o_firebase_uid:=r.firebase_uid; o_installation:=r.installation_id;
 o_platform:=r.platform; o_app_version:=r.app_version; o_expires:=r.expires_at;
 RETURN NEXT;
END $$;

-- 4. Gateways that run before an actor exists.
CREATE FUNCTION iam.mobile_validate(p_uid text, p_platform text, p_version text, p_digest text, p_ttl integer) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$ BEGIN
 IF p_uid IS NULL OR btrim(p_uid)='' OR length(p_uid)>128 OR p_platform IS NULL OR p_platform NOT IN ('ANDROID','IOS')
    OR p_version IS NULL OR length(p_version) NOT BETWEEN 1 AND 40 OR p_digest IS NULL OR p_digest !~ '^[0-9a-f]{64}$'
    OR p_ttl IS NULL OR p_ttl NOT BETWEEN 60 AND 86400 THEN
   RAISE EXCEPTION 'invalid sign-in input' USING ERRCODE='22023';
 END IF;
END $$;

CREATE FUNCTION iam.mobile_sign_in(p_uid text, p_installation uuid, p_platform text, p_version text, p_digest text, p_ttl integer)
RETURNS TABLE(o_session uuid, o_user uuid, o_expires timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u iam.users%ROWTYPE;
BEGIN
 PERFORM iam.mobile_validate(p_uid, p_platform, p_version, p_digest, p_ttl);
 IF p_installation IS NULL THEN RAISE EXCEPTION 'invalid sign-in input' USING ERRCODE='22023'; END IF;
 INSERT INTO iam.users(id,firebase_uid,display_name,status,created_at)
 VALUES(gen_random_uuid(),p_uid,'Player','ACTIVE',clock_timestamp()) ON CONFLICT (firebase_uid) DO NOTHING;
 SELECT * INTO STRICT u FROM iam.users WHERE firebase_uid=p_uid FOR UPDATE;
 IF u.status<>'ACTIVE' THEN RAISE EXCEPTION 'account unavailable' USING ERRCODE='28000'; END IF;
 INSERT INTO iam.user_profiles(user_id) VALUES(u.id) ON CONFLICT (user_id) DO NOTHING;
 -- One live session per installation.
 UPDATE iam.sessions SET revoked_at=clock_timestamp()
 WHERE user_id=u.id AND kind='MOBILE' AND installation_id=p_installation AND revoked_at IS NULL;
 -- Bound the table: drop this user's mobile sessions that ended more than a day ago.
 DELETE FROM iam.sessions WHERE user_id=u.id AND kind='MOBILE'
   AND (expires_at<clock_timestamp()-interval '1 day' OR revoked_at<clock_timestamp()-interval '1 day');
 o_session:=gen_random_uuid(); o_user:=u.id; o_expires:=clock_timestamp()+make_interval(secs=>p_ttl);
 INSERT INTO iam.sessions(id,user_id,token_digest,expires_at,kind,installation_id,platform,app_version)
 VALUES(o_session,u.id,p_digest,o_expires,'MOBILE',p_installation,p_platform,p_version);
 RETURN NEXT;
END $$;

-- Rotates the token: the old session is revoked and a new one issued. Returns no row when the old
-- session is not live, belongs to another identity or another installation (caller answers 401).
CREATE FUNCTION iam.mobile_refresh(p_old text, p_uid text, p_installation uuid, p_platform text, p_version text, p_digest text, p_ttl integer)
RETURNS TABLE(o_session uuid, o_user uuid, o_expires timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record;
BEGIN
 PERFORM iam.mobile_validate(p_uid, p_platform, p_version, p_digest, p_ttl);
 SELECT s.id, s.user_id INTO r FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
 WHERE s.token_digest=p_old AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()
   AND u.status='ACTIVE' AND u.firebase_uid=p_uid AND s.installation_id=p_installation
 FOR UPDATE OF s;
 IF NOT FOUND THEN RETURN; END IF;
 UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE id=r.id;
 o_session:=gen_random_uuid(); o_user:=r.user_id; o_expires:=clock_timestamp()+make_interval(secs=>p_ttl);
 INSERT INTO iam.sessions(id,user_id,token_digest,expires_at,kind,installation_id,platform,app_version)
 VALUES(o_session,r.user_id,p_digest,o_expires,'MOBILE',p_installation,p_platform,p_version);
 RETURN NEXT;
END $$;

-- Records a deletion request and deactivates the account (the iam.users status trigger revokes
-- every session and writes the status history). Returns NULL when the session is no longer live
-- or the re-verified identity is not the session's owner.
CREATE FUNCTION iam.mobile_request_deletion(p_digest text, p_uid text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE target uuid; request uuid:=gen_random_uuid();
BEGIN
 SELECT u.id INTO target FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
 WHERE s.token_digest=p_digest AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()
   AND u.status='ACTIVE' AND u.firebase_uid=p_uid
 FOR UPDATE OF u;
 IF NOT FOUND THEN RETURN NULL; END IF;
 INSERT INTO compliance.privacy_requests(id,user_id,kind,status,requested_at) VALUES(request,target,'DELETION','PENDING',clock_timestamp());
 INSERT INTO compliance.deletion_requests(id,request_id) VALUES(gen_random_uuid(),request);
 UPDATE iam.users SET status='INACTIVE' WHERE id=target;
 RETURN request;
END $$;

ALTER FUNCTION iam.session_actor() OWNER TO pitchgo_identity_owner;
ALTER FUNCTION iam.mobile_bind(text) OWNER TO pitchgo_identity_owner;
ALTER FUNCTION iam.mobile_sign_in(text,uuid,text,text,text,integer) OWNER TO pitchgo_identity_owner;
ALTER FUNCTION iam.mobile_refresh(text,text,uuid,text,text,text,integer) OWNER TO pitchgo_identity_owner;
ALTER FUNCTION iam.mobile_request_deletion(text,text) OWNER TO pitchgo_identity_owner;
REVOKE ALL ON FUNCTION iam.mobile_validate(text,text,text,text,integer), iam.session_actor(), iam.mobile_bind(text),
  iam.mobile_sign_in(text,uuid,text,text,text,integer), iam.mobile_refresh(text,text,uuid,text,text,text,integer),
  iam.mobile_request_deletion(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION iam.mobile_validate(text,text,text,text,integer) TO pitchgo_identity_owner;

-- 5. Runtime role: customer rows through the session actor only.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT EXECUTE ON FUNCTION iam.session_actor(), iam.mobile_bind(text),
    iam.mobile_sign_in(text,uuid,text,text,text,integer), iam.mobile_refresh(text,text,uuid,text,text,text,integer),
    iam.mobile_request_deletion(text,text) TO pitchgo_app;
  GRANT SELECT ON iam.user_profiles TO pitchgo_app;
  GRANT UPDATE(player_type, preferred_format, home_city, selected_city, updated_at) ON iam.user_profiles TO pitchgo_app;
  -- iam.users SELECT and UPDATE(display_name, phone), and iam.sessions SELECT and
  -- UPDATE(last_active_at, revoked_at), were granted by admin_auth.sql.

  CREATE POLICY mobile_self_read ON iam.users FOR SELECT TO pitchgo_app USING (id=(SELECT iam.session_actor()));
  CREATE POLICY mobile_self_update ON iam.users FOR UPDATE TO pitchgo_app
    USING (id=(SELECT iam.session_actor())) WITH CHECK (id=(SELECT iam.session_actor()));
  CREATE POLICY mobile_self_read ON iam.user_profiles FOR SELECT TO pitchgo_app USING (user_id=(SELECT iam.session_actor()));
  CREATE POLICY mobile_self_update ON iam.user_profiles FOR UPDATE TO pitchgo_app
    USING (user_id=(SELECT iam.session_actor())) WITH CHECK (user_id=(SELECT iam.session_actor()));
  CREATE POLICY mobile_self_read ON iam.sessions FOR SELECT TO pitchgo_app
    USING (kind='MOBILE' AND user_id=(SELECT iam.session_actor()));
  -- WITH CHECK omits the actor: revoking the caller's own session ends that actor mid-statement.
  CREATE POLICY mobile_self_update ON iam.sessions FOR UPDATE TO pitchgo_app
    USING (kind='MOBILE' AND user_id=(SELECT iam.session_actor())) WITH CHECK (kind='MOBILE');
 END IF;
END $$;
