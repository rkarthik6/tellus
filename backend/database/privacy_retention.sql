-- Migration 0044: privacy, retention and account deletion (item 16, CR-023; docs/release-execution-plan-13-17-20-21.md
-- section 16; retention periods: docs/privacy-retention-schedule-draft.md, DRAFT pending legal/CA sign-off).
--
--  1. Deletion grace period. A deletion request (iam.mobile_request_deletion, 0017: account INACTIVE, sessions
--     revoked) is now scheduled 30 days ahead (deletion_requests.scheduled_at, set by trigger). Until then the
--     customer can cancel it after re-verifying with Firebase (compliance.tx_deletion_cancel): the request
--     becomes CANCELLED and the account ACTIVE again. compliance.tx_deletion_status shows it.
--  2. Deletion executor (app/privacy_jobs.py). compliance.tx_deletion_claim() takes one due request, checks for
--     an active legal hold (BLOCKED, recorded once per hold, request stays PENDING), then in one transaction:
--     revokes sessions, deletes devices and push tokens, deletes push preferences and settings, withdraws
--     consents, clears phone numbers kept on message deliveries, expires export links, anonymises the profile,
--     cricket player name and the account's name, email and phone. Bookings and finance rows are kept under the
--     account id, which no longer identifies anyone (pseudonymous). The worker then deletes the Firebase Auth user
--     (flag, outside the database) and compliance.tx_deletion_finish() replaces the Firebase UID, marks the account
--     DELETED and the request COMPLETED. Each step is a compliance.deletion_actions row.
--  3. Data export (right of access). compliance.tx_export_request(digest) records an EXPORT request with a
--     download link valid for 24 hours (only the digest of the link token is stored); one per 24 hours.
--     compliance.tx_export_download(digest) returns the customer's own data, assembled at download time (no copy
--     is stored).
--  4. Retention sweeper. compliance.tx_retention_sweep(dry_run, approved_run) applies the latest effective
--     compliance.retention_policies row of each supported category. A real run needs the id of a dry run from the
--     last 24 hours made under the same policy versions; every run is kept in the new table
--     compliance.retention_runs with its report. Bookings, finance and invoices are never purged here (statutory
--     retention). Rows of customers under an active legal hold are skipped. This migration seeds no policies:
--     periods need legal and CA approval first.
--
-- Gateways are SECURITY DEFINER, owned by the new NOLOGIN role pitchgo_privacy_owner; pitchgo_app gets EXECUTE only.
-- No finance table is read or written. Errors: 42501 no live session, P0002 not found, 22023 invalid input,
-- 55000 not allowed now.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_privacy_owner') THEN
   CREATE ROLE pitchgo_privacy_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_privacy_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_privacy_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_privacy_owner') THEN
   RAISE EXCEPTION 'pitchgo_privacy_owner must have no members';
 END IF;
END $$;

-- 1. Tables and columns -----------------------------------------------------------------------
ALTER TABLE compliance.privacy_requests DROP CONSTRAINT privacy_request_status;
ALTER TABLE compliance.privacy_requests
  ADD CONSTRAINT privacy_request_status CHECK (status IN ('PENDING','IN_PROGRESS','COMPLETED','REJECTED','CANCELLED'));

ALTER TABLE compliance.deletion_requests ADD COLUMN cancelled_at timestamptz;

-- 30-day grace period for every new request; existing requests get theirs from the request time.
CREATE FUNCTION compliance.deletion_schedule() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 NEW.scheduled_at := COALESCE(NEW.scheduled_at, clock_timestamp() + interval '30 days');
 RETURN NEW;
END $$;
CREATE TRIGGER deletion_schedule BEFORE INSERT ON compliance.deletion_requests
  FOR EACH ROW EXECUTE FUNCTION compliance.deletion_schedule();
UPDATE compliance.deletion_requests d SET scheduled_at = pr.requested_at + interval '30 days'
FROM compliance.privacy_requests pr WHERE pr.id = d.request_id AND d.scheduled_at IS NULL;

ALTER TABLE compliance.export_requests
  ADD COLUMN token_digest text CHECK (token_digest ~ '^[0-9a-f]{64}$'),
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN last_downloaded_at timestamptz;
CREATE UNIQUE INDEX ux_export_requests_token ON compliance.export_requests (token_digest) WHERE token_digest IS NOT NULL;

ALTER TABLE compliance.retention_policies ADD COLUMN legal_basis text CHECK (length(btrim(legal_basis)) BETWEEN 3 AND 500);

CREATE TABLE compliance.retention_runs (
  id uuid NOT NULL,
  dry_run boolean NOT NULL,
  approved_run_id uuid REFERENCES compliance.retention_runs(id),
  policy_snapshot jsonb NOT NULL,
  report jsonb NOT NULL,
  started_at timestamptz NOT NULL,
  finished_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  CHECK (dry_run = (approved_run_id IS NULL)),
  CHECK (finished_at >= started_at)
);
CREATE UNIQUE INDEX ux_retention_runs_approved ON compliance.retention_runs (approved_run_id) WHERE approved_run_id IS NOT NULL;
ALTER TABLE compliance.retention_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.retention_runs FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.retention_runs FROM PUBLIC;

CREATE INDEX ix_deletion_actions_category ON compliance.deletion_actions (request_id, record_category);

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA iam, compliance, communication, reservation, venue, cricket, operations, engagement TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(status, display_name, email, phone, firebase_uid) ON iam.users TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(bio, avatar_file_id, player_type, preferred_format, home_city, selected_city, updated_at)
  ON iam.user_profiles TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(revoked_at), DELETE ON iam.sessions TO pitchgo_privacy_owner;
GRANT SELECT, DELETE ON iam.devices, iam.login_events TO pitchgo_privacy_owner;
GRANT INSERT ON iam.account_status_history TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(status) ON compliance.privacy_requests TO pitchgo_privacy_owner;
GRANT INSERT ON compliance.privacy_requests TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(cancelled_at, completed_at) ON compliance.deletion_requests TO pitchgo_privacy_owner;
GRANT SELECT, INSERT ON compliance.deletion_actions, compliance.retention_runs TO pitchgo_privacy_owner;
GRANT SELECT, INSERT, UPDATE(token_digest, expires_at, last_downloaded_at) ON compliance.export_requests TO pitchgo_privacy_owner;
GRANT SELECT ON compliance.legal_holds, compliance.retention_policies TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(withdrawn_at) ON compliance.consents TO pitchgo_privacy_owner;
GRANT SELECT, DELETE ON communication.push_tokens, communication.preferences,
  communication.delivery_attempts TO pitchgo_privacy_owner;
GRANT SELECT, DELETE, UPDATE(recipient_phone) ON communication.deliveries TO pitchgo_privacy_owner;
GRANT SELECT, DELETE ON communication.notifications TO pitchgo_privacy_owner;
GRANT SELECT ON reservation.bookings, reservation.match_sessions, venue.playing_areas, venue.grounds,
  operations.support_tickets, operations.support_messages, engagement.reviews, engagement.favourites TO pitchgo_privacy_owner;
GRANT SELECT, UPDATE(display_name) ON cricket.players TO pitchgo_privacy_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['iam.users','iam.user_profiles','iam.sessions','iam.devices','iam.login_events',
   'iam.account_status_history','compliance.privacy_requests','compliance.deletion_requests','compliance.deletion_actions',
   'compliance.retention_runs','compliance.export_requests','compliance.consents','communication.push_tokens',
   'communication.preferences','communication.delivery_attempts','communication.deliveries',
   'communication.notifications','cricket.players'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY privacy_owner_all ON %s FOR ALL TO pitchgo_privacy_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['compliance.legal_holds','compliance.retention_policies','reservation.bookings',
   'reservation.match_sessions','venue.playing_areas','venue.grounds','operations.support_tickets',
   'operations.support_messages','engagement.reviews','engagement.favourites'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY privacy_owner_read ON %s FOR SELECT TO pitchgo_privacy_owner USING (true)', t);
   END IF;
 END LOOP;
 -- Push quiet-hour settings come from the push stream; used only when that table exists.
 IF to_regclass('communication.push_settings') IS NOT NULL THEN
   GRANT SELECT, DELETE ON communication.push_settings TO pitchgo_privacy_owner;
   CREATE POLICY privacy_owner_all ON communication.push_settings FOR ALL TO pitchgo_privacy_owner USING (true) WITH CHECK (true);
 END IF;
END $$;

-- 3. Helpers --------------------------------------------------------------------------------
CREATE FUNCTION compliance.privacy_session_user() RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid;
BEGIN
 SELECT s.user_id INTO u FROM iam.sessions s JOIN iam.users x ON x.id=s.user_id
 WHERE s.token_digest=current_setting('app.session_digest', true) AND s.kind='MOBILE'
   AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp() AND x.status='ACTIVE';
 IF u IS NULL THEN RAISE EXCEPTION 'live session required' USING ERRCODE='42501'; END IF;
 RETURN u;
END $$;

CREATE FUNCTION compliance.deletion_action(p_deletion uuid, p_category text, p_outcome text) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 INSERT INTO compliance.deletion_actions(id, request_id, record_category, outcome, executed_at)
 VALUES (gen_random_uuid(), p_deletion, p_category, left(p_outcome, 200), clock_timestamp())
$$;

-- Optional push-stream objects (quiet-hour settings, token last-update column), checked at run time so this
-- migration has no hard dependency on the push migrations.
CREATE FUNCTION compliance.push_settings_exist() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT to_regclass('communication.push_settings') IS NOT NULL
$$;

CREATE FUNCTION compliance.on_legal_hold(p_user uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM compliance.legal_holds WHERE user_id=p_user AND released_at IS NULL)
$$;

-- The latest deletion request of a Firebase UID (the API passes it only after verifying an ID token).
CREATE FUNCTION compliance.deletion_view(p_uid text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('request_id', pr.id, 'status', pr.status, 'requested_at', pr.requested_at,
   'scheduled_at', d.scheduled_at, 'completed_at', d.completed_at, 'cancelled_at', d.cancelled_at,
   'cancellable', pr.status='PENDING' AND d.cancelled_at IS NULL AND d.scheduled_at > clock_timestamp() AND u.status='INACTIVE')
 FROM iam.users u
 JOIN compliance.privacy_requests pr ON pr.user_id=u.id AND pr.kind='DELETION'
 JOIN compliance.deletion_requests d ON d.request_id=pr.id
 WHERE u.firebase_uid=p_uid
 ORDER BY pr.requested_at DESC LIMIT 1
$$;

-- 4. Customer gateways ----------------------------------------------------------------------
-- Status of the caller's deletion request, by verified Firebase UID (works while the account is INACTIVE).
-- Returns NULL when there is none.
CREATE FUNCTION compliance.tx_deletion_status(p_uid text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_uid IS NULL OR length(btrim(p_uid)) NOT BETWEEN 1 AND 128 THEN RAISE EXCEPTION 'invalid uid' USING ERRCODE='22023'; END IF;
 RETURN compliance.deletion_view(p_uid);
END $$;

-- Cancel a pending deletion during the grace period and reactivate the account. Returns the new status view.
CREATE FUNCTION compliance.tx_deletion_cancel(p_uid text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record;
BEGIN
 IF p_uid IS NULL OR length(btrim(p_uid)) NOT BETWEEN 1 AND 128 THEN RAISE EXCEPTION 'invalid uid' USING ERRCODE='22023'; END IF;
 SELECT pr.id AS request_id, d.id AS deletion_id, pr.status, d.scheduled_at, d.cancelled_at, u.id AS user_id, u.status AS user_status INTO r
 FROM iam.users u
 JOIN compliance.privacy_requests pr ON pr.user_id=u.id AND pr.kind='DELETION'
 JOIN compliance.deletion_requests d ON d.request_id=pr.id
 WHERE u.firebase_uid=p_uid
 ORDER BY pr.requested_at DESC LIMIT 1
 FOR UPDATE OF pr, d, u;
 IF NOT FOUND THEN RAISE EXCEPTION 'no deletion request' USING ERRCODE='P0002'; END IF;
 IF r.status <> 'PENDING' OR r.cancelled_at IS NOT NULL OR r.scheduled_at <= clock_timestamp() OR r.user_status <> 'INACTIVE' THEN
   RAISE EXCEPTION 'deletion can no longer be cancelled' USING ERRCODE='55000';
 END IF;
 UPDATE compliance.privacy_requests SET status='CANCELLED' WHERE id=r.request_id;
 UPDATE compliance.deletion_requests SET cancelled_at=clock_timestamp() WHERE id=r.deletion_id;
 UPDATE iam.users SET status='ACTIVE' WHERE id=r.user_id;
 PERFORM compliance.deletion_action(r.deletion_id, 'REQUEST', 'CANCELLED_BY_CUSTOMER');
 RETURN compliance.deletion_view(p_uid);
END $$;

-- The caller's privacy requests (session-bound).
CREATE FUNCTION compliance.tx_privacy_requests() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := compliance.privacy_session_user();
BEGIN
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', pr.id, 'kind', pr.kind, 'status', pr.status,
     'requested_at', pr.requested_at, 'scheduled_at', d.scheduled_at,
     'expires_at', e.expires_at, 'download_available', e.token_digest IS NOT NULL AND e.expires_at > clock_timestamp())
   ORDER BY pr.requested_at DESC)
   FROM compliance.privacy_requests pr
   LEFT JOIN compliance.deletion_requests d ON d.request_id=pr.id
   LEFT JOIN compliance.export_requests e ON e.request_id=pr.id
   WHERE pr.user_id=u), '[]'::jsonb);
END $$;

-- Request a data export. p_token_digest: sha256 of the random link token the API returns once. Valid for
-- 24 hours; one request per 24 hours (55000 otherwise).
CREATE FUNCTION compliance.tx_export_request(p_token_digest text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := compliance.privacy_session_user(); rid uuid := gen_random_uuid(); exp timestamptz := clock_timestamp() + interval '24 hours';
BEGIN
 IF p_token_digest IS NULL OR p_token_digest !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'invalid token' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('privacy-export:' || u::text, 0));
 IF EXISTS (SELECT 1 FROM compliance.privacy_requests WHERE user_id=u AND kind='EXPORT'
            AND requested_at > clock_timestamp() - interval '24 hours') THEN
   RAISE EXCEPTION 'one export per 24 hours' USING ERRCODE='55000';
 END IF;
 INSERT INTO compliance.privacy_requests(id, user_id, kind, status, requested_at) VALUES (rid, u, 'EXPORT', 'COMPLETED', clock_timestamp());
 INSERT INTO compliance.export_requests(id, request_id, file_id, expires_at, token_digest, created_at)
 VALUES (gen_random_uuid(), rid, NULL, exp, p_token_digest, clock_timestamp());
 RETURN jsonb_build_object('request_id', rid, 'expires_at', exp);
END $$;

-- The data of the export link's owner only. NULL when the link is unknown, expired or the account deleted.
CREATE FUNCTION compliance.tx_export_download(p_token_digest text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e compliance.export_requests%ROWTYPE; u uuid; quiet jsonb;
BEGIN
 IF p_token_digest IS NULL OR p_token_digest !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
 SELECT x.* INTO e FROM compliance.export_requests x WHERE x.token_digest=p_token_digest AND x.expires_at > clock_timestamp() FOR UPDATE;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT pr.user_id INTO u FROM compliance.privacy_requests pr JOIN iam.users x ON x.id=pr.user_id
 WHERE pr.id=e.request_id AND x.status <> 'DELETED';
 IF u IS NULL THEN RETURN NULL; END IF;
 UPDATE compliance.export_requests SET last_downloaded_at=clock_timestamp() WHERE id=e.id;
 IF compliance.push_settings_exist() THEN
   EXECUTE 'SELECT to_jsonb(x) - ''id'' - ''user_id'' FROM communication.push_settings x WHERE x.user_id=$1' INTO quiet USING u;
 END IF;
 RETURN jsonb_build_object(
   'format', 'pitchgo-export-v1', 'generated_at', clock_timestamp(), 'link_expires_at', e.expires_at,
   'account', (SELECT jsonb_build_object('id', x.id, 'display_name', x.display_name, 'email', x.email, 'phone', x.phone,
       'status', x.status, 'created_at', x.created_at) FROM iam.users x WHERE x.id=u),
   'profile', (SELECT jsonb_build_object('player_type', p.player_type, 'preferred_format', p.preferred_format,
       'home_city', p.home_city, 'selected_city', p.selected_city, 'bio', p.bio) FROM iam.user_profiles p WHERE p.user_id=u),
   'bookings', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'status', k.status, 'created_at', k.created_at,
       'total_minor', k.total_minor, 'ground', g.name, 'starts_at', lower(s.period), 'ends_at', upper(s.period)) ORDER BY k.created_at)
     FROM reservation.bookings k
     LEFT JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
     LEFT JOIN venue.playing_areas pa ON pa.organization_id=s.organization_id AND pa.id=s.area_id
     LEFT JOIN venue.grounds g ON g.organization_id=pa.organization_id AND g.id=pa.ground_id
     WHERE k.user_id=u), '[]'::jsonb),
   'devices', COALESCE((SELECT jsonb_agg(jsonb_build_object('installation_id', s.installation_id, 'platform', s.platform,
       'app_version', s.app_version, 'signed_in_at', s.created_at, 'ended_at', s.revoked_at) ORDER BY s.created_at)
     FROM iam.sessions s WHERE s.user_id=u AND s.kind='MOBILE'), '[]'::jsonb),
   'push_devices', (SELECT count(*) FROM communication.push_tokens WHERE user_id=u),
   'notification_preferences', COALESCE((SELECT jsonb_agg(jsonb_build_object('channel', channel, 'topic', event_type, 'enabled', enabled)
       ORDER BY channel, event_type) FROM communication.preferences WHERE user_id=u), '[]'::jsonb),
   'push_settings', quiet,
   'consents', COALESCE((SELECT jsonb_agg(jsonb_build_object('purpose', purpose, 'granted_at', granted_at, 'withdrawn_at', withdrawn_at)
       ORDER BY granted_at) FROM compliance.consents WHERE user_id=u), '[]'::jsonb),
   'notifications', COALESCE((SELECT jsonb_agg(jsonb_build_object('type', event_type, 'title', title, 'body', body,
       'created_at', created_at) ORDER BY created_at) FROM communication.notifications WHERE user_id=u), '[]'::jsonb),
   'support_requests', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'subject', t.subject, 'status', t.status,
       'created_at', t.created_at,
       -- the customer-visible thread only: internal notes and system events are excluded
       'messages', COALESCE((SELECT jsonb_agg(jsonb_build_object('from', CASE WHEN m.kind='CUSTOMER' THEN 'you' ELSE 'pitchgo' END,
           'body', m.body, 'created_at', m.created_at) ORDER BY m.created_at)
         FROM operations.support_messages m WHERE m.ticket_id=t.id AND m.kind IN ('CUSTOMER','REPLY','OWNER')), '[]'::jsonb))
       ORDER BY t.created_at) FROM operations.support_tickets t WHERE t.customer_id=u), '[]'::jsonb),
   'reviews', COALESCE((SELECT jsonb_agg(jsonb_build_object('booking_id', r.booking_id, 'ground', g.name, 'rating', r.rating,
       'body', r.body, 'status', r.status, 'created_at', r.created_at, 'updated_at', r.updated_at) ORDER BY r.created_at)
     FROM engagement.reviews r
     LEFT JOIN reservation.bookings k ON k.organization_id=r.organization_id AND k.id=r.booking_id
     LEFT JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
     LEFT JOIN venue.playing_areas pa ON pa.organization_id=s.organization_id AND pa.id=s.area_id
     LEFT JOIN venue.grounds g ON g.organization_id=pa.organization_id AND g.id=pa.ground_id
     WHERE r.user_id=u), '[]'::jsonb),
   'favourites', COALESCE((SELECT jsonb_agg(jsonb_build_object('ground', g.name, 'saved_at', f.created_at) ORDER BY f.created_at)
     FROM engagement.favourites f LEFT JOIN venue.grounds g ON g.organization_id=f.organization_id AND g.id=f.ground_id
     WHERE f.user_id=u), '[]'::jsonb),
   'privacy_requests', COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', kind, 'status', status, 'requested_at', requested_at)
       ORDER BY requested_at) FROM compliance.privacy_requests WHERE user_id=u), '[]'::jsonb));
END $$;

-- 5. Deletion executor ----------------------------------------------------------------------
-- Claim one due deletion request and run the database steps (idempotent; a retried request repeats them).
-- Returns {deletion_id, request_id, user_id, firebase_uid} for the Firebase step, or NULL when nothing is due.
CREATE FUNCTION compliance.tx_deletion_claim() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record; n bigint; hold timestamptz;
BEGIN
 LOOP
   SELECT pr.id AS request_id, d.id AS deletion_id, u.id AS user_id, u.firebase_uid INTO r
   FROM compliance.deletion_requests d
   JOIN compliance.privacy_requests pr ON pr.id=d.request_id AND pr.kind='DELETION'
   JOIN iam.users u ON u.id=pr.user_id
   WHERE pr.status IN ('PENDING','IN_PROGRESS') AND d.cancelled_at IS NULL AND d.completed_at IS NULL
     AND d.scheduled_at <= clock_timestamp() AND u.status IN ('INACTIVE','SUSPENDED')
     AND NOT (compliance.on_legal_hold(u.id) AND EXISTS (
       SELECT 1 FROM compliance.deletion_actions a WHERE a.request_id=d.id AND a.record_category='LEGAL_HOLD'
         AND a.executed_at >= (SELECT max(placed_at) FROM compliance.legal_holds h WHERE h.user_id=u.id AND h.released_at IS NULL)))
   ORDER BY d.scheduled_at LIMIT 1
   FOR UPDATE OF d, pr SKIP LOCKED;
   IF NOT FOUND THEN RETURN NULL; END IF;
   IF NOT compliance.on_legal_hold(r.user_id) THEN EXIT; END IF;
   -- Blocked: recorded once per hold; the request stays PENDING until the hold is released.
   PERFORM compliance.deletion_action(r.deletion_id, 'LEGAL_HOLD', 'BLOCKED');
   UPDATE compliance.privacy_requests SET status='PENDING' WHERE id=r.request_id;
 END LOOP;

 UPDATE compliance.privacy_requests SET status='IN_PROGRESS' WHERE id=r.request_id;
 PERFORM compliance.deletion_action(r.deletion_id, 'LEGAL_HOLD', 'NONE');
 UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE user_id=r.user_id AND revoked_at IS NULL;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'SESSIONS', 'REVOKED:' || n);
 DELETE FROM iam.devices WHERE user_id=r.user_id;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'DEVICES', 'DELETED:' || n);
 DELETE FROM communication.push_tokens WHERE user_id=r.user_id;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'PUSH_TOKENS', 'DELETED:' || n);
 DELETE FROM communication.preferences WHERE user_id=r.user_id;
 IF compliance.push_settings_exist() THEN
   EXECUTE 'DELETE FROM communication.push_settings WHERE user_id=$1' USING r.user_id;
 END IF;
 PERFORM compliance.deletion_action(r.deletion_id, 'NOTIFICATION_PREFERENCES', 'DELETED');
 UPDATE compliance.consents SET withdrawn_at=clock_timestamp() WHERE user_id=r.user_id AND withdrawn_at IS NULL;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'CONSENTS', 'WITHDRAWN:' || n);
 UPDATE communication.deliveries SET recipient_phone=NULL
 WHERE recipient_phone IS NOT NULL AND notification_id IN (SELECT id FROM communication.notifications WHERE user_id=r.user_id);
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'MESSAGE_RECIPIENTS', 'CLEARED:' || n);
 UPDATE compliance.export_requests SET token_digest=NULL, expires_at=LEAST(COALESCE(expires_at, clock_timestamp()), clock_timestamp())
 WHERE request_id IN (SELECT id FROM compliance.privacy_requests WHERE user_id=r.user_id) AND token_digest IS NOT NULL;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'EXPORT_LINKS', 'EXPIRED:' || n);
 UPDATE iam.user_profiles SET bio=NULL, avatar_file_id=NULL, player_type=NULL, preferred_format=NULL, home_city=NULL,
   selected_city=NULL, updated_at=clock_timestamp() WHERE user_id=r.user_id;
 PERFORM compliance.deletion_action(r.deletion_id, 'PROFILE', 'ANONYMISED');
 UPDATE cricket.players SET display_name='Deleted player' WHERE user_id=r.user_id;
 GET DIAGNOSTICS n = ROW_COUNT; PERFORM compliance.deletion_action(r.deletion_id, 'CRICKET_PLAYER', 'ANONYMISED:' || n);
 UPDATE iam.users SET display_name='Deleted user', email=NULL, phone=NULL WHERE id=r.user_id;
 PERFORM compliance.deletion_action(r.deletion_id, 'IDENTITY', 'ANONYMISED');
 SELECT count(*) INTO n FROM reservation.bookings WHERE user_id=r.user_id;
 PERFORM compliance.deletion_action(r.deletion_id, 'BOOKINGS', 'RETAINED_PSEUDONYMOUS:' || n);
 PERFORM compliance.deletion_action(r.deletion_id, 'FINANCE', 'RETAINED_STATUTORY');
 RETURN jsonb_build_object('deletion_id', r.deletion_id, 'request_id', r.request_id, 'user_id', r.user_id,
   'firebase_uid', r.firebase_uid);
END $$;

-- Finish a claimed request after the Firebase step. p_firebase_outcome: DELETED, NOT_FOUND (already gone) or
-- SKIPPED_DISABLED (Firebase deletion switched off). The Firebase UID is replaced, the account becomes DELETED
-- and the request COMPLETED.
CREATE FUNCTION compliance.tx_deletion_finish(p_deletion uuid, p_firebase_outcome text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record;
BEGIN
 IF p_firebase_outcome IS NULL OR p_firebase_outcome NOT IN ('DELETED','NOT_FOUND','SKIPPED_DISABLED') THEN
   RAISE EXCEPTION 'invalid Firebase outcome' USING ERRCODE='22023';
 END IF;
 SELECT d.id, pr.id AS request_id, pr.status, pr.user_id INTO r
 FROM compliance.deletion_requests d JOIN compliance.privacy_requests pr ON pr.id=d.request_id
 WHERE d.id=p_deletion FOR UPDATE OF d, pr;
 IF NOT FOUND THEN RAISE EXCEPTION 'deletion request not found' USING ERRCODE='P0002'; END IF;
 IF r.status <> 'IN_PROGRESS' THEN RAISE EXCEPTION 'deletion request not in progress' USING ERRCODE='55000'; END IF;
 PERFORM compliance.deletion_action(r.id, 'FIREBASE_AUTH', p_firebase_outcome);
 UPDATE iam.users SET firebase_uid='deleted:' || id, status='DELETED' WHERE id=r.user_id;
 PERFORM compliance.deletion_action(r.id, 'ACCOUNT', 'DELETED');
 UPDATE compliance.deletion_requests SET completed_at=clock_timestamp() WHERE id=r.id;
 UPDATE compliance.privacy_requests SET status='COMPLETED' WHERE id=r.request_id;
 RETURN jsonb_build_object('deletion_id', r.id, 'status', 'COMPLETED');
END $$;

-- 6. Retention sweeper ----------------------------------------------------------------------
-- Categories the sweeper acts on, and those it never purges.
CREATE FUNCTION compliance.retention_snapshot() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_object_agg(record_category, jsonb_build_object('version', version, 'retention_days', retention_days)
   ORDER BY record_category), '{}'::jsonb)
 FROM (SELECT DISTINCT ON (record_category) * FROM compliance.retention_policies
       WHERE effective_at <= clock_timestamp() ORDER BY record_category, version DESC) p
$$;

-- Dry run (p_dry_run true): counts what each policy would remove and records the report. Real run: needs
-- p_approved_run = a dry run from the last 24 hours under the same policy versions, used once.
CREATE FUNCTION compliance.tx_retention_sweep(p_dry_run boolean, p_approved_run uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE snap jsonb := compliance.retention_snapshot(); started timestamptz := clock_timestamp(); approved compliance.retention_runs%ROWTYPE;
        cat text; pol jsonb; cutoff timestamptz; col text; n bigint; action text; items jsonb := '[]'::jsonb; rid uuid := gen_random_uuid();
        supported constant text[] := ARRAY['MOBILE_SESSIONS','PUSH_TOKENS','NOTIFICATIONS','LOGIN_EVENTS','EXPORT_LINKS'];
        statutory constant text[] := ARRAY['BOOKINGS','FINANCE','INVOICES','PAYMENTS','REFUNDS','SETTLEMENTS'];
BEGIN
 IF p_dry_run IS NULL THEN RAISE EXCEPTION 'dry_run required' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('retention-sweep', 0));
 IF NOT p_dry_run THEN
   SELECT * INTO approved FROM compliance.retention_runs WHERE id=p_approved_run AND dry_run;
   IF NOT FOUND THEN RAISE EXCEPTION 'approved dry run required' USING ERRCODE='55000'; END IF;
   IF approved.finished_at < clock_timestamp() - interval '24 hours' THEN RAISE EXCEPTION 'dry run is older than 24 hours' USING ERRCODE='55000'; END IF;
   IF approved.policy_snapshot <> snap THEN RAISE EXCEPTION 'retention policies changed since the dry run' USING ERRCODE='55000'; END IF;
   IF EXISTS (SELECT 1 FROM compliance.retention_runs WHERE approved_run_id=p_approved_run) THEN
     RAISE EXCEPTION 'dry run already used' USING ERRCODE='55000';
   END IF;
 ELSIF p_approved_run IS NOT NULL THEN
   RAISE EXCEPTION 'a dry run takes no approved run' USING ERRCODE='22023';
 END IF;
 FOR cat, pol IN SELECT * FROM jsonb_each(snap) LOOP
   cutoff := clock_timestamp() - make_interval(days => (pol->>'retention_days')::int);
   n := NULL;
   IF cat = ANY (statutory) THEN
     action := 'RETAINED_STATUTORY';
   ELSIF NOT cat = ANY (supported) THEN
     action := 'UNSUPPORTED';
   ELSE
     action := CASE WHEN p_dry_run THEN 'WOULD_PURGE' ELSE 'PURGED' END;
     IF cat='MOBILE_SESSIONS' THEN
       IF p_dry_run THEN
         SELECT count(*) INTO n FROM iam.sessions s WHERE s.kind='MOBILE' AND COALESCE(s.revoked_at, s.expires_at) < cutoff
           AND NOT compliance.on_legal_hold(s.user_id);
       ELSE
         DELETE FROM iam.sessions s WHERE s.kind='MOBILE' AND COALESCE(s.revoked_at, s.expires_at) < cutoff
           AND NOT compliance.on_legal_hold(s.user_id);
         GET DIAGNOSTICS n = ROW_COUNT;
       END IF;
     ELSIF cat='PUSH_TOKENS' THEN
       -- Needs the push stream's last-update column; otherwise reported UNSUPPORTED.
       SELECT column_name INTO col FROM information_schema.columns
       WHERE table_schema='communication' AND table_name='push_tokens' AND column_name IN ('updated_at','last_seen_at')
       ORDER BY column_name DESC LIMIT 1;
       IF col IS NULL THEN
         action := 'UNSUPPORTED';
       ELSIF p_dry_run THEN
         EXECUTE format('SELECT count(*) FROM communication.push_tokens t WHERE t.%I < $1 AND NOT compliance.on_legal_hold(t.user_id)', col)
           INTO n USING cutoff;
       ELSE
         EXECUTE format('DELETE FROM communication.push_tokens t WHERE t.%I < $1 AND NOT compliance.on_legal_hold(t.user_id)', col)
           USING cutoff;
         GET DIAGNOSTICS n = ROW_COUNT;
       END IF;
     ELSIF cat='NOTIFICATIONS' THEN
       IF p_dry_run THEN
         SELECT count(*) INTO n FROM communication.notifications x WHERE x.created_at < cutoff AND NOT compliance.on_legal_hold(x.user_id);
       ELSE
         DELETE FROM communication.delivery_attempts a USING communication.deliveries d, communication.notifications x
         WHERE a.delivery_id=d.id AND d.notification_id=x.id AND x.created_at < cutoff AND NOT compliance.on_legal_hold(x.user_id);
         DELETE FROM communication.deliveries d USING communication.notifications x
         WHERE d.notification_id=x.id AND x.created_at < cutoff AND NOT compliance.on_legal_hold(x.user_id);
         DELETE FROM communication.notifications x WHERE x.created_at < cutoff AND NOT compliance.on_legal_hold(x.user_id);
         GET DIAGNOSTICS n = ROW_COUNT;
       END IF;
     ELSIF cat='LOGIN_EVENTS' THEN
       IF p_dry_run THEN
         SELECT count(*) INTO n FROM iam.login_events e WHERE e.occurred_at < cutoff
           AND (e.user_id IS NULL OR NOT compliance.on_legal_hold(e.user_id));
       ELSE
         DELETE FROM iam.login_events e WHERE e.occurred_at < cutoff AND (e.user_id IS NULL OR NOT compliance.on_legal_hold(e.user_id));
         GET DIAGNOSTICS n = ROW_COUNT;
       END IF;
     ELSIF cat='EXPORT_LINKS' THEN
       IF p_dry_run THEN
         SELECT count(*) INTO n FROM compliance.export_requests e WHERE e.token_digest IS NOT NULL AND e.expires_at < cutoff;
       ELSE
         UPDATE compliance.export_requests e SET token_digest=NULL WHERE e.token_digest IS NOT NULL AND e.expires_at < cutoff;
         GET DIAGNOSTICS n = ROW_COUNT;
       END IF;
     END IF;
   END IF;
   items := items || jsonb_build_object('category', cat, 'policy_version', (pol->>'version')::int,
     'retention_days', (pol->>'retention_days')::int, 'cutoff', cutoff, 'action', action, 'rows', n);
 END LOOP;
 INSERT INTO compliance.retention_runs(id, dry_run, approved_run_id, policy_snapshot, report, started_at, finished_at)
 VALUES (rid, p_dry_run, CASE WHEN p_dry_run THEN NULL ELSE p_approved_run END, snap,
         jsonb_build_object('items', items), started, clock_timestamp());
 RETURN jsonb_build_object('run_id', rid, 'dry_run', p_dry_run, 'items', items);
END $$;

-- 7. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 internal text[] := ARRAY['compliance.privacy_session_user()','compliance.push_settings_exist()','compliance.deletion_action(uuid,text,text)',
   'compliance.on_legal_hold(uuid)','compliance.deletion_view(text)','compliance.retention_snapshot()'];
 gateways text[] := ARRAY['compliance.tx_deletion_status(text)','compliance.tx_deletion_cancel(text)',
   'compliance.tx_privacy_requests()','compliance.tx_export_request(text)','compliance.tx_export_download(text)',
   'compliance.tx_deletion_claim()','compliance.tx_deletion_finish(uuid,text)','compliance.tx_retention_sweep(boolean,uuid)'];
BEGIN
 FOREACH f IN ARRAY internal || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_privacy_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 FOREACH f IN ARRAY gateways LOOP
   EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
 END LOOP;
END $$;
REVOKE ALL ON FUNCTION compliance.deletion_schedule() FROM PUBLIC;
GRANT USAGE ON SCHEMA compliance TO pitchgo_app;
