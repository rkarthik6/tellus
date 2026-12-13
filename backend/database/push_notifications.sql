-- Migration 0043: push notifications (item 14, CR-021; docs/release-execution-plan-13-17-20-21.md section 14).
--
-- Transactional push through Firebase Cloud Messaging (FCM HTTP v1). The booking engine never depends on it.
--  1. Device tokens: communication.push_tokens gains installation_id, created_at and updated_at. A token is
--     registered by a live MOBILE session and belongs to that session's user and installation (one token per
--     installation). The API encrypts the token (AES-GCM, app/push.py) and sends a keyed digest for uniqueness;
--     the database never sees the plain token. Re-registering a token that another account or installation
--     held moves it. A token is removed when the installation's sessions end without a successor: sign-out,
--     sign-out everywhere, session or device revocation, account deactivation (deferred trigger on
--     iam.sessions). Rotation (refresh, sign-in again on the same installation) keeps it.
--  2. Preferences: communication.preferences rows with channel PUSH and a topic (BOOKING_UPDATES,
--     REFUND_UPDATES, MATCH_REMINDERS, SUPPORT_REPLIES, MARKETING). No row = default: transactional topics on,
--     MARKETING off. MARKETING on records a compliance.consents row (purpose PUSH_MARKETING, granted_at);
--     off withdraws it. Quiet hours live in the new table communication.push_settings (default 22:00-07:00
--     Asia/Kolkata, on); non-urgent pushes (refund status, support reply, marketing) wait until quiet hours end.
--  3. Events: a trigger on reservation.bookings writes PUSH_NOTIFY outbox events for CONFIRMED and CANCELLED
--     (same transaction, insert only). communication.tx_push_prepare() turns them into notification + PUSH
--     delivery rows, and also scans refund status (finance.refund_events, read-only: status only, never an
--     amount) and confirmed matches starting within 2 hours (reminder). Support replies are enqueued directly by the
--     0042 hook operations.support_notify_reply(ticket, customer), replaced here. Every notification has a unique dedupe_key.
--  4. Sending (app/push_worker.py): tx_push_claim() marks one due delivery SENDING (re-checking preference,
--     consent, quiet hours, account and booking state) and returns the encrypted tokens; the worker calls FCM
--     outside any transaction; tx_push_result() records ACCEPTED / RETRY (back off; FAILED with MAX_ATTEMPTS
--     after the limit: the dead-letter state, shown in ADM-080) / FAILED / UNKNOWN and deletes tokens FCM
--     reported as unregistered. A SENDING row left by a crashed worker becomes UNKNOWN (never resent).
--  5. Campaign (marketing) push stays disabled: campaigns remain drafts (0037) and nothing here produces a
--     MARKETING notification.
--
-- Gateways are SECURITY DEFINER, owned by the new NOLOGIN role pitchgo_push_owner; pitchgo_app gets EXECUTE
-- only (no table privileges). Errors: 42501 no live session, P0002 not found, 22023 invalid input.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_push_owner') THEN
   CREATE ROLE pitchgo_push_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_push_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_push_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_push_owner') THEN
   RAISE EXCEPTION 'pitchgo_push_owner must have no members';
 END IF;
END $$;

-- 1. Tables and columns -----------------------------------------------------------------------
-- No code path wrote push tokens before this migration, and a token without an installation cannot be
-- managed: any existing row can only be test data.
DELETE FROM communication.push_tokens;
ALTER TABLE communication.push_tokens
  ADD COLUMN installation_id uuid NOT NULL,
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD CONSTRAINT push_token_platform CHECK (platform IN ('ANDROID','IOS')),
  ADD CONSTRAINT push_token_digest CHECK (token_digest ~ '^[0-9a-f]{64}$'),
  ADD CONSTRAINT push_token_ciphertext CHECK (octet_length(token_ciphertext) BETWEEN 29 AND 8192),
  ADD CONSTRAINT push_token_installation UNIQUE (user_id, installation_id);
CREATE INDEX ix_push_tokens_updated ON communication.push_tokens (updated_at);

ALTER TABLE communication.notifications
  ADD COLUMN category text CHECK (category IN ('TRANSACTIONAL','MARKETING')),
  ADD COLUMN data jsonb CHECK (data IS NULL OR (jsonb_typeof(data)='object' AND length(data::text) <= 2000)),
  ADD COLUMN dedupe_key text CHECK (length(dedupe_key) BETWEEN 1 AND 200);
CREATE UNIQUE INDEX ux_notifications_dedupe ON communication.notifications (dedupe_key) WHERE dedupe_key IS NOT NULL;

ALTER TABLE communication.deliveries
  ADD CONSTRAINT deliveries_push_status CHECK (channel <> 'PUSH' OR status IN
    ('PENDING','SENDING','UNKNOWN','ACCEPTED','FAILED','SKIPPED'));

ALTER TABLE communication.preferences
  ADD CONSTRAINT preferences_push_topic CHECK (channel <> 'PUSH' OR event_type IN
    ('BOOKING_UPDATES','REFUND_UPDATES','MATCH_REMINDERS','SUPPORT_REPLIES','MARKETING'));

CREATE TABLE communication.push_settings (
  id uuid NOT NULL,
  user_id uuid NOT NULL REFERENCES iam.users(id),
  quiet_hours_enabled boolean NOT NULL DEFAULT true,
  quiet_start time NOT NULL DEFAULT '22:00',
  quiet_end time NOT NULL DEFAULT '07:00',
  time_zone text NOT NULL DEFAULT 'Asia/Kolkata' CHECK (time_zone = 'Asia/Kolkata'),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (id),
  UNIQUE (user_id),
  CHECK (quiet_start <> quiet_end)
);
ALTER TABLE communication.push_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.push_settings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.push_settings FROM PUBLIC;

-- One outbox event per dedupe key; pending ones are found quickly.
CREATE UNIQUE INDEX ux_outbox_push_notify ON operations.outbox_events ((payload->>'dedupe_key'))
  WHERE event_type = 'PUSH_NOTIFY';
CREATE INDEX ix_outbox_push_notify_pending ON operations.outbox_events (created_at)
  WHERE event_type = 'PUSH_NOTIFY' AND published_at IS NULL;
CREATE INDEX ix_deliveries_push_due ON communication.deliveries (next_attempt_at)
  WHERE channel = 'PUSH' AND status = 'PENDING';

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA communication, compliance, operations, reservation, venue, iam, finance TO pitchgo_push_owner;
GRANT SELECT ON iam.users, iam.sessions, reservation.bookings, reservation.match_sessions, venue.playing_areas,
  venue.grounds, finance.refund_events, operations.support_tickets TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE(published_at) ON operations.outbox_events TO pitchgo_push_owner;
GRANT INSERT ON operations.dead_letter_events TO pitchgo_push_owner;
GRANT SELECT, INSERT ON communication.notifications, communication.delivery_attempts TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE(status, provider_ref, sent_at, attempts, next_attempt_at, error_code, updated_at)
  ON communication.deliveries TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE, DELETE ON communication.push_tokens TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE ON communication.push_settings TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE(enabled) ON communication.preferences TO pitchgo_push_owner;
GRANT SELECT, INSERT, UPDATE(withdrawn_at) ON compliance.consents TO pitchgo_push_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['iam.users','iam.sessions','reservation.bookings','reservation.match_sessions',
   'venue.playing_areas','venue.grounds','finance.refund_events','operations.support_tickets'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY push_owner_read ON %s FOR SELECT TO pitchgo_push_owner USING (true)', t);
   END IF;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['operations.outbox_events','operations.dead_letter_events','communication.notifications',
   'communication.deliveries','communication.delivery_attempts','communication.push_tokens','communication.push_settings',
   'communication.preferences','compliance.consents'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY push_owner_all ON %s FOR ALL TO pitchgo_push_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
END $$;

-- 3. Helpers --------------------------------------------------------------------------------
-- The caller's live MOBILE session (bound by iam.mobile_bind): user and installation.
CREATE FUNCTION communication.push_caller(OUT o_user uuid, OUT o_installation uuid)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 SELECT s.user_id, s.installation_id INTO o_user, o_installation
 FROM iam.sessions s JOIN iam.users u ON u.id=s.user_id
 WHERE s.token_digest=current_setting('app.session_digest', true) AND s.kind='MOBILE'
   AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp() AND u.status='ACTIVE';
 IF o_user IS NULL THEN RAISE EXCEPTION 'live session required' USING ERRCODE='42501'; END IF;
END $$;

CREATE FUNCTION communication.push_topic(p_kind text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE p_kind
   WHEN 'BOOKING_CONFIRMED' THEN 'BOOKING_UPDATES' WHEN 'BOOKING_CANCELLED' THEN 'BOOKING_UPDATES'
   WHEN 'REFUND_STATUS' THEN 'REFUND_UPDATES' WHEN 'MATCH_REMINDER' THEN 'MATCH_REMINDERS'
   WHEN 'SUPPORT_REPLY' THEN 'SUPPORT_REPLIES' WHEN 'MARKETING' THEN 'MARKETING' END
$$;

-- Urgent pushes ignore quiet hours: booking confirmed or cancelled, and the match reminder.
CREATE FUNCTION communication.push_urgent(p_kind text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT p_kind IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED','MATCH_REMINDER')
$$;

-- Whether the user receives this topic now (preference and, for MARKETING, a live consent).
CREATE FUNCTION communication.push_topic_enabled(p_user uuid, p_topic text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_topic='MARKETING' THEN
     COALESCE((SELECT enabled FROM communication.preferences WHERE user_id=p_user AND channel='PUSH' AND event_type='MARKETING'), false)
     AND EXISTS (SELECT 1 FROM compliance.consents WHERE user_id=p_user AND purpose='PUSH_MARKETING' AND withdrawn_at IS NULL)
   ELSE COALESCE((SELECT enabled FROM communication.preferences WHERE user_id=p_user AND channel='PUSH' AND event_type=p_topic), true)
 END
$$;

-- When quiet hours end, if p_at falls inside the user's quiet hours; NULL otherwise.
CREATE FUNCTION communication.push_quiet_until(p_user uuid, p_at timestamptz) RETURNS timestamptz
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE st communication.push_settings%ROWTYPE; tz text; local_at timestamp; t time; until_local timestamp;
BEGIN
 SELECT * INTO st FROM communication.push_settings WHERE user_id=p_user;
 IF NOT FOUND THEN st.quiet_hours_enabled := true; st.quiet_start := '22:00'; st.quiet_end := '07:00'; st.time_zone := 'Asia/Kolkata'; END IF;
 IF NOT st.quiet_hours_enabled THEN RETURN NULL; END IF;
 tz := st.time_zone; local_at := p_at AT TIME ZONE tz; t := local_at::time;
 IF st.quiet_start < st.quiet_end THEN
   IF NOT (t >= st.quiet_start AND t < st.quiet_end) THEN RETURN NULL; END IF;
 ELSIF NOT (t >= st.quiet_start OR t < st.quiet_end) THEN
   RETURN NULL;
 END IF;
 until_local := local_at::date + st.quiet_end;
 IF until_local <= local_at THEN until_local := until_local + interval '1 day'; END IF;
 RETURN until_local AT TIME ZONE tz;
END $$;

-- Owner, status, ground and IST start of a booking. Push text carries the time only (lock-screen privacy:
-- no names, places, amounts or phone numbers).
CREATE FUNCTION communication.push_booking_info(o uuid, b uuid, OUT o_user uuid, OUT o_status text, OUT o_ground text,
  OUT o_starts timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT k.user_id, k.status, g.name, lower(s.period)
 FROM reservation.bookings k
 JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
 LEFT JOIN venue.playing_areas pa ON pa.organization_id=s.organization_id AND pa.id=s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id=pa.organization_id AND g.id=pa.ground_id
 WHERE k.organization_id=o AND k.id=b
$$;

CREATE FUNCTION communication.push_when(p_at timestamptz) RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT to_char(p_at AT TIME ZONE 'Asia/Kolkata', 'DD Mon, HH12:MI AM') || ' IST'
$$;

-- Create one notification and its PUSH delivery. Idempotent on p_dedupe. Inactive or deleted users get
-- nothing. The delivery is SKIPPED when the topic is off (or MARKETING lacks consent) or no device is
-- registered; otherwise PENDING, due now or (non-urgent) when quiet hours end. Returns the notification id
-- or NULL when nothing was created.
CREATE FUNCTION communication.push_enqueue(p_user uuid, p_kind text, p_dedupe text, p_title text, p_body text,
  p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE nid uuid; topic text := communication.push_topic(p_kind); reason text; due timestamptz := clock_timestamp();
BEGIN
 IF topic IS NULL THEN RAISE EXCEPTION 'unknown push kind' USING ERRCODE='22023'; END IF;
 IF p_dedupe IS NULL OR length(p_dedupe) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'dedupe key required' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS (SELECT 1 FROM iam.users WHERE id=p_user AND status='ACTIVE') THEN RETURN NULL; END IF;
 INSERT INTO communication.notifications(id, user_id, event_type, title, body, created_at, category, data, dedupe_key)
 VALUES (gen_random_uuid(), p_user, p_kind, left(p_title, 120), left(p_body, 300), clock_timestamp(),
         CASE WHEN topic='MARKETING' THEN 'MARKETING' ELSE 'TRANSACTIONAL' END, COALESCE(p_data, '{}'::jsonb), p_dedupe)
 ON CONFLICT (dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING
 RETURNING id INTO nid;
 IF nid IS NULL THEN RETURN NULL; END IF;
 IF NOT communication.push_topic_enabled(p_user, topic) THEN
   reason := CASE WHEN topic='MARKETING' THEN 'NO_CONSENT' ELSE 'PREFERENCE_OFF' END;
 ELSIF NOT EXISTS (SELECT 1 FROM communication.push_tokens WHERE user_id=p_user) THEN
   reason := 'NO_DEVICE';
 ELSIF NOT communication.push_urgent(p_kind) THEN
   due := COALESCE(communication.push_quiet_until(p_user, clock_timestamp()), due);
 END IF;
 INSERT INTO communication.deliveries(id, notification_id, channel, status, error_code, next_attempt_at)
 VALUES (gen_random_uuid(), nid, 'PUSH', CASE WHEN reason IS NULL THEN 'PENDING' ELSE 'SKIPPED' END, reason, due);
 RETURN nid;
END $$;

-- 4. Event sources --------------------------------------------------------------------------
-- Booking confirmed or cancelled -> PUSH_NOTIFY outbox event, in the booking's transaction. Insert only.
CREATE FUNCTION communication.push_booking_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE kind text := CASE NEW.status WHEN 'CONFIRMED' THEN 'BOOKING_CONFIRMED' ELSE 'BOOKING_CANCELLED' END;
BEGIN
 INSERT INTO operations.outbox_events(id, event_type, aggregate_id, payload, created_at)
 VALUES (gen_random_uuid(), 'PUSH_NOTIFY', NEW.id,
         jsonb_build_object('kind', kind, 'dedupe_key', kind || ':' || NEW.organization_id || ':' || NEW.id,
           'user_id', NEW.user_id, 'organization_id', NEW.organization_id, 'booking_id', NEW.id),
         clock_timestamp())
 ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;

CREATE TRIGGER push_booking_event AFTER UPDATE OF status ON reservation.bookings
  FOR EACH ROW WHEN ((OLD.status = 'PENDING_PAYMENT' AND NEW.status = 'CONFIRMED')
                  OR (OLD.status = 'CONFIRMED' AND NEW.status = 'CANCELLED'))
  EXECUTE FUNCTION communication.push_booking_event();

-- Support reply hook (item 15). 0042 defines operations.support_notify_reply as a no-op called, in the same
-- transaction, when staff or a ground owner reply to a ticket the customer opened in the app. Replaced here to
-- queue a SUPPORT_REPLY push: reference only, never the message text. It never raises, so a delivery problem
-- cannot block a reply. One push per replying transaction.
CREATE OR REPLACE FUNCTION operations.support_notify_reply(p_ticket uuid, p_customer uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n bigint;
BEGIN
 BEGIN
   SELECT number INTO n FROM operations.support_tickets WHERE id=p_ticket AND customer_id=p_customer AND channel='APP';
   IF FOUND THEN
     PERFORM communication.push_enqueue(p_customer, 'SUPPORT_REPLY',
       'SUPPORT_REPLY:' || p_ticket || ':' || txid_current(), 'Support replied',
       'pitchGo support replied to your request ' || operations.support_ref(n) || '. Open pitchGo to read it.',
       jsonb_build_object('type', 'SUPPORT_REPLY', 'ticket_id', p_ticket));
   END IF;
 EXCEPTION WHEN others THEN
   NULL;
 END;
END $$;

-- Turn pending PUSH_NOTIFY events, refund status changes and due match reminders into deliveries.
-- Returns the number of notifications created.
CREATE FUNCTION communication.tx_push_prepare(p_limit integer DEFAULT 100) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e operations.outbox_events%ROWTYPE; info record; r record; n integer := 0; kind text; o uuid; b uuid;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'limit 1-500' USING ERRCODE='22023'; END IF;
 FOR e IN SELECT * FROM operations.outbox_events
          WHERE event_type='PUSH_NOTIFY' AND published_at IS NULL
          ORDER BY created_at LIMIT p_limit FOR UPDATE SKIP LOCKED LOOP
   BEGIN
     kind := e.payload->>'kind'; o := (e.payload->>'organization_id')::uuid; b := (e.payload->>'booking_id')::uuid;
     IF kind NOT IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED') THEN RAISE EXCEPTION 'unknown kind' USING ERRCODE='22023'; END IF;
     SELECT * INTO info FROM communication.push_booking_info(o, b);
     -- Confirmed then cancelled before preparing: only the latest state is worth a push.
     IF info.o_user IS NOT NULL AND (kind <> 'BOOKING_CONFIRMED' OR info.o_status = 'CONFIRMED') THEN
       IF communication.push_enqueue(info.o_user, kind, e.payload->>'dedupe_key',
            CASE kind WHEN 'BOOKING_CONFIRMED' THEN 'Booking confirmed' ELSE 'Booking cancelled' END,
            CASE kind WHEN 'BOOKING_CONFIRMED'
              THEN 'Your booking for ' || communication.push_when(info.o_starts) || ' is confirmed. Details are in the app.'
              ELSE 'Your booking for ' || communication.push_when(info.o_starts)
                   || ' was cancelled. Refund updates appear in the app.' END,
            jsonb_build_object('type', kind, 'booking_id', b)) IS NOT NULL THEN
         n := n + 1;
       END IF;
     END IF;
   EXCEPTION WHEN data_exception OR invalid_parameter_value OR raise_exception THEN
     INSERT INTO operations.dead_letter_events(id, event_id, error_code, failed_at)
     VALUES (gen_random_uuid(), e.id, left('PUSH_PREPARE: ' || SQLERRM, 300), clock_timestamp());
   END;
   UPDATE operations.outbox_events SET published_at=clock_timestamp() WHERE id=e.id;
 END LOOP;

 -- Refund status (status only; amounts are never read). Refund ids are the ids of the outbox events that
 -- reserved them (booking_r11.sql); the event payload names the booking.
 FOR r IN SELECT re.refund_id, re.status, (ev.payload->>'organization_id')::uuid AS org, (ev.payload->>'booking_id')::uuid AS booking
          FROM finance.refund_events re
          JOIN operations.outbox_events ev ON ev.aggregate_id=re.refund_id
           AND ev.event_type IN ('BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED')
           AND (ev.payload->>'organization_id')::uuid=re.organization_id
          WHERE re.occurred_at > clock_timestamp() - interval '30 days'
            AND NOT EXISTS (SELECT 1 FROM communication.notifications x
                            WHERE x.dedupe_key='REFUND_STATUS:' || re.refund_id || ':' || re.status)
          ORDER BY re.occurred_at LIMIT p_limit LOOP
   SELECT * INTO info FROM communication.push_booking_info(r.org, r.booking);
   IF info.o_user IS NOT NULL AND communication.push_enqueue(info.o_user, 'REFUND_STATUS',
        'REFUND_STATUS:' || r.refund_id || ':' || r.status, 'Refund update',
        CASE r.status WHEN 'PENDING' THEN 'Your refund has been initiated.'
                      WHEN 'PROCESSED' THEN 'Your refund has been processed.'
                      WHEN 'FAILED' THEN 'Your refund needs attention. Our team is reviewing it.'
                      ELSE 'Your refund status has changed.' END || ' See the booking in pitchGo for details.',
        jsonb_build_object('type', 'REFUND_STATUS', 'booking_id', r.booking, 'status', r.status)) IS NOT NULL THEN
     n := n + 1;
   END IF;
 END LOOP;

 -- Match reminders: confirmed bookings starting between 15 minutes and 2 hours from now.
 FOR r IN SELECT k.organization_id AS org, k.id AS booking, k.user_id, lower(s.period) AS starts
          FROM reservation.match_sessions s
          JOIN reservation.bookings k ON k.organization_id=s.organization_id AND k.session_id=s.id
          WHERE lower(s.period) BETWEEN clock_timestamp() + interval '15 minutes' AND clock_timestamp() + interval '2 hours'
            AND k.status='CONFIRMED'
            AND NOT EXISTS (SELECT 1 FROM communication.notifications x
                            WHERE x.dedupe_key='MATCH_REMINDER:' || k.organization_id || ':' || k.id)
          ORDER BY lower(s.period) LIMIT p_limit LOOP
   SELECT * INTO info FROM communication.push_booking_info(r.org, r.booking);
   IF communication.push_enqueue(r.user_id, 'MATCH_REMINDER', 'MATCH_REMINDER:' || r.org || ':' || r.booking, 'Match reminder',
        'Your match starts at ' || to_char(r.starts AT TIME ZONE 'Asia/Kolkata', 'HH12:MI AM') || ' IST. Details are in the app.',
        jsonb_build_object('type', 'MATCH_REMINDER', 'booking_id', r.booking)) IS NOT NULL THEN
     n := n + 1;
   END IF;
 END LOOP;
 RETURN n;
END $$;

-- 5. Worker gateways ------------------------------------------------------------------------
-- Why a due delivery must not be sent now (NULL = send). 'DEFER' = quiet hours: wait.
CREATE FUNCTION communication.push_skip_reason(d communication.deliveries, nt communication.notifications) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE info record; topic text := communication.push_topic(nt.event_type);
BEGIN
 IF NOT EXISTS (SELECT 1 FROM iam.users WHERE id=nt.user_id AND status='ACTIVE') THEN RETURN 'ACCOUNT_INACTIVE'; END IF;
 IF NOT communication.push_topic_enabled(nt.user_id, topic) THEN
   RETURN CASE WHEN topic='MARKETING' THEN 'NO_CONSENT' ELSE 'PREFERENCE_OFF' END;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM communication.push_tokens WHERE user_id=nt.user_id) THEN RETURN 'NO_DEVICE'; END IF;
 IF nt.event_type IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED','MATCH_REMINDER') THEN
   IF nt.created_at < clock_timestamp() - interval '24 hours' THEN RETURN 'STALE_EVENT'; END IF;
   SELECT * INTO info FROM reservation.bookings k WHERE k.id=(nt.data->>'booking_id')::uuid AND k.user_id=nt.user_id LIMIT 1;
   IF nt.event_type IN ('BOOKING_CONFIRMED','MATCH_REMINDER') AND (info IS NULL OR info.status <> 'CONFIRMED') THEN
     RETURN 'BOOKING_NOT_CONFIRMED';
   END IF;
   IF nt.event_type='MATCH_REMINDER' AND EXISTS (SELECT 1 FROM reservation.match_sessions s
        WHERE s.organization_id=info.organization_id AND s.id=info.session_id AND lower(s.period) <= clock_timestamp()) THEN
     RETURN 'MATCH_STARTED';
   END IF;
 ELSIF communication.push_quiet_until(nt.user_id, clock_timestamp()) IS NOT NULL THEN
   RETURN 'DEFER';
 END IF;
 RETURN NULL;
END $$;

-- Claim one due PUSH delivery: SENDING, attempts+1; the caller commits before calling FCM. Returns the
-- message and the user's encrypted tokens (base64), or NULL when nothing is due.
CREATE FUNCTION communication.tx_push_claim(p_stuck_after interval DEFAULT interval '10 minutes') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; nt communication.notifications%ROWTYPE; reason text;
BEGIN
 -- A worker that died after claiming may already have reached FCM: never resend blindly.
 UPDATE communication.deliveries SET status='UNKNOWN', error_code='WORKER_INTERRUPTED', updated_at=clock_timestamp()
 WHERE channel='PUSH' AND status='SENDING' AND updated_at < clock_timestamp() - COALESCE(p_stuck_after, interval '10 minutes');
 LOOP
   SELECT * INTO d FROM communication.deliveries
   WHERE channel='PUSH' AND status='PENDING' AND next_attempt_at <= clock_timestamp()
   ORDER BY next_attempt_at LIMIT 1 FOR UPDATE SKIP LOCKED;
   IF NOT FOUND THEN RETURN NULL; END IF;
   SELECT * INTO STRICT nt FROM communication.notifications WHERE id=d.notification_id;
   reason := communication.push_skip_reason(d, nt);
   IF reason IS NULL THEN EXIT; END IF;
   IF reason='DEFER' THEN
     UPDATE communication.deliveries SET next_attempt_at=communication.push_quiet_until(nt.user_id, clock_timestamp()),
       updated_at=clock_timestamp() WHERE id=d.id;
   ELSE
     UPDATE communication.deliveries SET status='SKIPPED', error_code=reason, updated_at=clock_timestamp() WHERE id=d.id;
   END IF;
 END LOOP;
 UPDATE communication.deliveries SET status='SENDING', attempts=attempts+1, updated_at=clock_timestamp() WHERE id=d.id;
 RETURN jsonb_build_object('delivery_id', d.id, 'attempt', d.attempts + 1, 'kind', nt.event_type,
   'title', nt.title, 'body', nt.body, 'data', COALESCE(nt.data, '{}'::jsonb),
   'urgent', communication.push_urgent(nt.event_type),
   'tokens', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'platform', t.platform,
                         'ciphertext', encode(t.token_ciphertext, 'base64')) ORDER BY t.updated_at DESC)
                       FROM communication.push_tokens t WHERE t.user_id=nt.user_id), '[]'::jsonb));
END $$;

-- Record the FCM outcome for a claimed delivery. Returns the delivery's status afterwards.
--   ACCEPTED  FCM accepted the message for at least one device (p_message_id = FCM message name).
--   RETRY     not sent to any device for a temporary reason (429, 5xx, network): back off; FAILED with
--             MAX_ATTEMPTS at p_max_attempts (dead letter).
--   UNKNOWN   may have reached FCM; never resent automatically.
--   FAILED    permanent (every token invalid, bad request).
-- p_invalid_tokens: tokens FCM reported as unregistered or invalid; they are deleted (only the
-- delivery's own user's tokens).
CREATE FUNCTION communication.tx_push_result(p_delivery uuid, p_outcome text, p_message_id text, p_error text,
  p_invalid_tokens uuid[], p_max_attempts integer, p_retry_after interval) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; u uuid; err text := left(NULLIF(btrim(p_error), ''), 300); next_status text;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('ACCEPTED','RETRY','UNKNOWN','FAILED') THEN
   RAISE EXCEPTION 'invalid outcome' USING ERRCODE='22023';
 END IF;
 IF p_outcome='ACCEPTED' AND (p_message_id IS NULL OR length(p_message_id) NOT BETWEEN 1 AND 300) THEN
   RAISE EXCEPTION 'message id required' USING ERRCODE='22023';
 END IF;
 IF p_max_attempts IS NULL OR p_max_attempts NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'max attempts 1-10' USING ERRCODE='22023'; END IF;
 SELECT * INTO d FROM communication.deliveries WHERE id=p_delivery AND channel='PUSH' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'delivery not found' USING ERRCODE='P0002'; END IF;
 SELECT user_id INTO u FROM communication.notifications WHERE id=d.notification_id;
 IF p_invalid_tokens IS NOT NULL AND cardinality(p_invalid_tokens) > 0 THEN
   DELETE FROM communication.push_tokens WHERE user_id=u AND id = ANY (p_invalid_tokens);
 END IF;
 IF d.attempts > 0 THEN
   INSERT INTO communication.delivery_attempts(id, delivery_id, attempt_no, outcome, attempted_at)
   VALUES (gen_random_uuid(), d.id, d.attempts, left(p_outcome || COALESCE(': ' || err, ''), 300), clock_timestamp())
   ON CONFLICT (delivery_id, attempt_no) DO NOTHING;
 END IF;
 IF d.status <> 'SENDING' THEN RETURN d.status; END IF;
 next_status := CASE p_outcome
   WHEN 'RETRY' THEN CASE WHEN d.attempts >= p_max_attempts THEN 'FAILED' ELSE 'PENDING' END
   ELSE p_outcome END;
 UPDATE communication.deliveries SET
   status=next_status,
   provider_ref=CASE WHEN p_outcome='ACCEPTED' THEN p_message_id ELSE provider_ref END,
   sent_at=CASE WHEN p_outcome='ACCEPTED' THEN clock_timestamp() ELSE sent_at END,
   error_code=CASE WHEN p_outcome='ACCEPTED' THEN NULL
                   WHEN next_status='FAILED' AND p_outcome='RETRY' THEN left('MAX_ATTEMPTS: ' || COALESCE(err, 'retry'), 300)
                   ELSE err END,
   next_attempt_at=CASE WHEN next_status='PENDING'
                        THEN clock_timestamp() + COALESCE(p_retry_after, interval '1 minute') * power(2, d.attempts - 1)
                        ELSE next_attempt_at END,
   updated_at=clock_timestamp()
 WHERE id=d.id;
 RETURN next_status;
END $$;

-- 6. Customer gateways (session-bound) --------------------------------------------------------
-- Register this installation's FCM token. p_ciphertext is AES-GCM ciphertext and p_digest the keyed digest
-- (both from the API). Returns {"registered": true, "platform": ...}.
CREATE FUNCTION communication.tx_push_register(p_ciphertext bytea, p_digest text, p_platform text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE c record;
BEGIN
 SELECT * INTO c FROM communication.push_caller();
 IF p_digest IS NULL OR p_digest !~ '^[0-9a-f]{64}$' OR p_ciphertext IS NULL
    OR octet_length(p_ciphertext) NOT BETWEEN 29 AND 8192 OR p_platform IS NULL OR p_platform NOT IN ('ANDROID','IOS') THEN
   RAISE EXCEPTION 'invalid push token' USING ERRCODE='22023';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('push-token:' || p_digest, 0));
 -- The same device token now belongs to this account and installation only.
 DELETE FROM communication.push_tokens WHERE token_digest=p_digest AND NOT (user_id=c.o_user AND installation_id=c.o_installation);
 INSERT INTO communication.push_tokens(id, user_id, token_ciphertext, token_digest, platform, installation_id, created_at, updated_at)
 VALUES (gen_random_uuid(), c.o_user, p_ciphertext, p_digest, p_platform, c.o_installation, clock_timestamp(), clock_timestamp())
 ON CONFLICT (user_id, installation_id) DO UPDATE
   SET token_ciphertext=EXCLUDED.token_ciphertext, token_digest=EXCLUDED.token_digest, platform=EXCLUDED.platform,
       updated_at=clock_timestamp();
 RETURN jsonb_build_object('registered', true, 'platform', p_platform);
END $$;

-- Remove this installation's token (sign-out does this too). Returns true when one was removed.
CREATE FUNCTION communication.tx_push_unregister() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE c record;
BEGIN
 SELECT * INTO c FROM communication.push_caller();
 DELETE FROM communication.push_tokens WHERE user_id=c.o_user AND installation_id=c.o_installation;
 RETURN FOUND;
END $$;

CREATE FUNCTION communication.tx_push_preferences() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE c record; st communication.push_settings%ROWTYPE;
BEGIN
 SELECT * INTO c FROM communication.push_caller();
 SELECT * INTO st FROM communication.push_settings WHERE user_id=c.o_user;
 RETURN jsonb_build_object(
   'topics', (SELECT jsonb_object_agg(t, communication.push_topic_enabled(c.o_user, t))
              FROM unnest(ARRAY['BOOKING_UPDATES','REFUND_UPDATES','MATCH_REMINDERS','SUPPORT_REPLIES','MARKETING']) t),
   'marketing_consent_at', (SELECT max(granted_at) FROM compliance.consents
                            WHERE user_id=c.o_user AND purpose='PUSH_MARKETING' AND withdrawn_at IS NULL),
   'quiet_hours', jsonb_build_object('enabled', COALESCE(st.quiet_hours_enabled, true),
      'start', to_char(COALESCE(st.quiet_start, '22:00'::time), 'HH24:MI'),
      'end', to_char(COALESCE(st.quiet_end, '07:00'::time), 'HH24:MI'),
      'time_zone', COALESCE(st.time_zone, 'Asia/Kolkata')),
   'device_registered', EXISTS (SELECT 1 FROM communication.push_tokens WHERE user_id=c.o_user AND installation_id=c.o_installation));
END $$;

-- Change topics (partial object of booleans) and quiet hours (NULL = unchanged). MARKETING true records the
-- consent (granted_at); false withdraws it. Returns the new preferences.
CREATE FUNCTION communication.tx_push_set_preferences(p_topics jsonb, p_quiet_enabled boolean, p_quiet_start time,
  p_quiet_end time) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE c record; k text; v jsonb;
BEGIN
 SELECT * INTO c FROM communication.push_caller();
 IF p_topics IS NOT NULL AND jsonb_typeof(p_topics) <> 'object' THEN RAISE EXCEPTION 'topics must be an object' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('push-preferences:' || c.o_user::text, 0));
 FOR k, v IN SELECT * FROM jsonb_each(COALESCE(p_topics, '{}'::jsonb)) LOOP
   IF k NOT IN ('BOOKING_UPDATES','REFUND_UPDATES','MATCH_REMINDERS','SUPPORT_REPLIES','MARKETING') OR jsonb_typeof(v) <> 'boolean' THEN
     RAISE EXCEPTION 'invalid topic %', k USING ERRCODE='22023';
   END IF;
   IF k='MARKETING' THEN
     IF v::boolean THEN
       IF NOT EXISTS (SELECT 1 FROM compliance.consents WHERE user_id=c.o_user AND purpose='PUSH_MARKETING' AND withdrawn_at IS NULL) THEN
         INSERT INTO compliance.consents(id, user_id, purpose, granted_at) VALUES (gen_random_uuid(), c.o_user, 'PUSH_MARKETING', clock_timestamp());
       END IF;
     ELSE
       UPDATE compliance.consents SET withdrawn_at=clock_timestamp() WHERE user_id=c.o_user AND purpose='PUSH_MARKETING' AND withdrawn_at IS NULL;
     END IF;
   END IF;
   INSERT INTO communication.preferences(id, user_id, channel, event_type, enabled)
   VALUES (gen_random_uuid(), c.o_user, 'PUSH', k, v::boolean)
   ON CONFLICT (user_id, channel, event_type) DO UPDATE SET enabled=EXCLUDED.enabled;
 END LOOP;
 IF p_quiet_enabled IS NOT NULL OR p_quiet_start IS NOT NULL OR p_quiet_end IS NOT NULL THEN
   IF COALESCE(p_quiet_start, (SELECT quiet_start FROM communication.push_settings WHERE user_id=c.o_user), '22:00')
      = COALESCE(p_quiet_end, (SELECT quiet_end FROM communication.push_settings WHERE user_id=c.o_user), '07:00') THEN
     RAISE EXCEPTION 'quiet hours must start and end at different times' USING ERRCODE='22023';
   END IF;
   INSERT INTO communication.push_settings(id, user_id, quiet_hours_enabled, quiet_start, quiet_end, updated_at)
   VALUES (gen_random_uuid(), c.o_user, COALESCE(p_quiet_enabled, true), COALESCE(p_quiet_start, '22:00'),
           COALESCE(p_quiet_end, '07:00'), clock_timestamp())
   ON CONFLICT (user_id) DO UPDATE SET
     quiet_hours_enabled=COALESCE(p_quiet_enabled, communication.push_settings.quiet_hours_enabled),
     quiet_start=COALESCE(p_quiet_start, communication.push_settings.quiet_start),
     quiet_end=COALESCE(p_quiet_end, communication.push_settings.quiet_end),
     updated_at=clock_timestamp();
 END IF;
 RETURN communication.tx_push_preferences();
END $$;

-- 7. Token removal when an installation's sessions end -----------------------------------------
-- Deferred to commit, so a rotation (old session revoked, new one inserted for the same installation in
-- the same transaction: refresh, sign-in again) keeps the token. Sign-out, sign-out everywhere, session or
-- device revocation and account deactivation leave no live session for the installation: the token goes.
CREATE FUNCTION communication.push_forget_installation() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM iam.sessions s WHERE s.user_id=NEW.user_id AND s.installation_id=NEW.installation_id
                AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()) THEN
   DELETE FROM communication.push_tokens WHERE user_id=NEW.user_id AND installation_id=NEW.installation_id;
 END IF;
 RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER push_forget_installation AFTER UPDATE OF revoked_at ON iam.sessions
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL AND NEW.kind = 'MOBILE')
  EXECUTE FUNCTION communication.push_forget_installation();

-- 8. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 internal text[] := ARRAY['communication.push_caller()','communication.push_topic(text)','communication.push_urgent(text)',
   'communication.push_topic_enabled(uuid,text)','communication.push_quiet_until(uuid,timestamptz)',
   'communication.push_booking_info(uuid,uuid)','communication.push_when(timestamptz)',
   'communication.push_enqueue(uuid,text,text,text,text,jsonb)','communication.push_booking_event()',
   'communication.push_skip_reason(communication.deliveries,communication.notifications)',
   'communication.push_forget_installation()'];
 gateways text[] := ARRAY['communication.tx_push_prepare(integer)',
   'communication.tx_push_claim(interval)','communication.tx_push_result(uuid,text,text,text,uuid[],integer,interval)',
   'communication.tx_push_register(bytea,text,text)','communication.tx_push_unregister()',
   'communication.tx_push_preferences()','communication.tx_push_set_preferences(jsonb,boolean,time,time)'];
BEGIN
 FOREACH f IN ARRAY internal || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_push_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 FOREACH f IN ARRAY gateways LOOP
   EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
 END LOOP;
END $$;
GRANT USAGE ON SCHEMA communication TO pitchgo_app;

-- The support-reply hook now runs as the push owner. Its callers (0042 gateways) are owned by
-- pitchgo_engagement_owner, which keeps EXECUTE; the hook needs the ticket reference helper.
ALTER FUNCTION operations.support_notify_reply(uuid,uuid) OWNER TO pitchgo_push_owner;
REVOKE ALL ON FUNCTION operations.support_notify_reply(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION operations.support_notify_reply(uuid,uuid) TO pitchgo_engagement_owner;
GRANT EXECUTE ON FUNCTION operations.support_ref(bigint) TO pitchgo_push_owner;
