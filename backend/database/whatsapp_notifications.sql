-- Migration 0034: WhatsApp booking confirmation (docs/whatsapp-confirmation-plan.md, phases 1-2).
--
-- One WhatsApp utility message per confirmed booking. The booking never depends on the message:
--  1. An AFTER UPDATE trigger on reservation.bookings writes one BOOKING_CONFIRMED outbox event when a
--     booking moves PENDING_PAYMENT -> CONFIRMED, in the same transaction. A partial unique index keeps
--     it to one event per booking (replayed captures, duplicate callbacks, refreshes).
--  2. communication.tx_whatsapp_prepare() turns events into one notification + one WHATSAPP delivery
--     (unique per booking). Deliveries without consent, a valid +91 mobile number, a still-confirmed
--     booking or a future match are recorded as SKIPPED with the reason in error_code.
--  3. communication.tx_whatsapp_claim() marks one PENDING delivery SENDING and commits before the provider
--     call (app/whatsapp_worker.py). It returns the message parameters, read from the database only.
--  4. communication.tx_whatsapp_result() records the outcome: ACCEPTED (provider message id), RETRY
--     (provably not sent: back off, FAILED after max attempts), UNKNOWN (ambiguous: never resent
--     automatically), FAILED (permanent). A SENDING row left by a crashed worker becomes UNKNOWN.
--  5. communication.tx_whatsapp_status() applies provider status callbacks: deduplicated in
--     operations.webhook_events, forward-only (ACCEPTED < SENT < DELIVERED < READ), FAILED only before
--     delivery. A callback carrying our delivery id resolves an UNKNOWN delivery.
--  6. communication.tx_whatsapp_consent(granted) records the customer's opt-in in compliance.consents
--     and mirrors it in communication.preferences. Booking never requires it.
--  7. iam.mobile_record_phone() saves the phone number Firebase verified by OTP (the ID token's
--     phone_number claim) on sign-in and refresh, in the same transaction as the new session.
--
-- Gateways are SECURITY DEFINER, owned by the NOLOGIN role pitchgo_notify_owner; pitchgo_app gets EXECUTE
-- only. Phone numbers are readable only by that role. Errors: P0002 not found, 22023 invalid input.

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_notify_owner') THEN
   CREATE ROLE pitchgo_notify_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_notify_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_notify_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_notify_owner') THEN
   RAISE EXCEPTION 'pitchgo_notify_owner must have no members';
 END IF;
END $$;

-- 1. Columns and indexes ----------------------------------------------------------------------
-- Area for the message's "Area, City" location. Nullable: existing grounds have none yet.
ALTER TABLE venue.ground_addresses ADD COLUMN locality_id uuid REFERENCES master.localities(id);
CREATE INDEX ix_ground_addresses_locality ON venue.ground_addresses (locality_id);

ALTER TABLE communication.notifications
  ADD COLUMN organization_id uuid REFERENCES organization.organizations(id),
  ADD COLUMN booking_id uuid,
  ADD CONSTRAINT notifications_booking_fk FOREIGN KEY (organization_id, booking_id)
    REFERENCES reservation.bookings (organization_id, id);
CREATE UNIQUE INDEX ux_notifications_booking_event ON communication.notifications (organization_id, booking_id, event_type)
  WHERE booking_id IS NOT NULL;

ALTER TABLE communication.deliveries
  ADD COLUMN recipient_phone text CHECK (recipient_phone ~ '^\+91[6-9][0-9]{9}$'),
  ADD COLUMN attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  ADD COLUMN next_attempt_at timestamptz,
  ADD COLUMN error_code text CHECK (length(error_code) <= 300),
  ADD COLUMN estimated_cost_micros bigint CHECK (estimated_cost_micros >= 0),
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN delivered_at timestamptz,
  ADD COLUMN read_at timestamptz,
  ADD CONSTRAINT deliveries_whatsapp_status CHECK (channel <> 'WHATSAPP' OR status IN
    ('PENDING','SENDING','UNKNOWN','ACCEPTED','SENT','DELIVERED','READ','FAILED','SKIPPED')),
  ADD CONSTRAINT deliveries_one_per_channel UNIQUE (notification_id, channel);
CREATE UNIQUE INDEX ux_deliveries_provider_ref ON communication.deliveries (channel, provider_ref) WHERE provider_ref IS NOT NULL;
CREATE INDEX ix_deliveries_due ON communication.deliveries (next_attempt_at) WHERE status = 'PENDING';
CREATE INDEX ix_deliveries_sending ON communication.deliveries (updated_at) WHERE status = 'SENDING';

CREATE UNIQUE INDEX ux_outbox_booking_confirmed ON operations.outbox_events ((payload->>'organization_id'), aggregate_id)
  WHERE event_type = 'BOOKING_CONFIRMED';
CREATE INDEX ix_outbox_booking_confirmed_pending ON operations.outbox_events (created_at)
  WHERE event_type = 'BOOKING_CONFIRMED' AND published_at IS NULL;

-- 2. Privileges of the gateway owner -------------------------------------------------------
GRANT USAGE ON SCHEMA communication, compliance, operations, reservation, venue, master, iam, organization, public
  TO pitchgo_notify_owner;
GRANT SELECT ON iam.users, reservation.bookings, reservation.match_sessions, reservation.quotes, venue.playing_areas,
  venue.grounds, venue.ground_addresses, master.localities, master.cities TO pitchgo_notify_owner;
GRANT SELECT, INSERT, UPDATE(published_at) ON operations.outbox_events TO pitchgo_notify_owner;
GRANT SELECT, INSERT, UPDATE(status) ON operations.webhook_events TO pitchgo_notify_owner;
GRANT SELECT, INSERT ON communication.notifications, communication.delivery_attempts TO pitchgo_notify_owner;
GRANT SELECT, INSERT, UPDATE(status, provider_ref, sent_at, recipient_phone, attempts, next_attempt_at, error_code,
  estimated_cost_micros, updated_at, delivered_at, read_at) ON communication.deliveries TO pitchgo_notify_owner;
GRANT SELECT, INSERT, UPDATE(withdrawn_at) ON compliance.consents TO pitchgo_notify_owner;
GRANT SELECT, INSERT, UPDATE(enabled) ON communication.preferences TO pitchgo_notify_owner;
GRANT EXECUTE ON FUNCTION reservation.tx_actor() TO pitchgo_notify_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['iam.users','reservation.bookings','reservation.match_sessions','reservation.quotes',
   'venue.playing_areas','venue.grounds','venue.ground_addresses','master.localities','master.cities'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY notify_owner_read ON %s FOR SELECT TO pitchgo_notify_owner USING (true)', t);
   END IF;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['operations.outbox_events','operations.webhook_events','communication.notifications',
   'communication.deliveries','communication.delivery_attempts','compliance.consents','communication.preferences'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY notify_owner_all ON %s FOR ALL TO pitchgo_notify_owner USING (true) WITH CHECK (true)', t);
   END IF;
 END LOOP;
END $$;

-- 3. Booking confirmed -> outbox event (same transaction as the confirmation) ----------------
CREATE FUNCTION communication.booking_confirmed_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO operations.outbox_events(id, event_type, aggregate_id, payload, created_at)
 VALUES (gen_random_uuid(), 'BOOKING_CONFIRMED', NEW.id,
         jsonb_build_object('organization_id', NEW.organization_id, 'booking_id', NEW.id, 'user_id', NEW.user_id),
         clock_timestamp())
 ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;

CREATE TRIGGER booking_confirmed_event AFTER UPDATE OF status ON reservation.bookings
  FOR EACH ROW WHEN (OLD.status = 'PENDING_PAYMENT' AND NEW.status = 'CONFIRMED')
  EXECUTE FUNCTION communication.booking_confirmed_event();

-- 4. Customer consent ----------------------------------------------------------------------
CREATE FUNCTION communication.tx_whatsapp_consent(p_granted boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); purpose_code constant text := 'WHATSAPP_BOOKING_CONFIRMATION';
BEGIN
 IF p_granted IS NULL THEN RAISE EXCEPTION 'granted required' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('whatsapp-consent:' || u::text, 0));
 -- Consent names "my WhatsApp number": only meaningful with a verified Indian mobile on file.
 IF p_granted AND NOT EXISTS (SELECT 1 FROM iam.users WHERE id=u AND phone ~ '^\+91[6-9][0-9]{9}$') THEN
   RAISE EXCEPTION 'no eligible phone' USING ERRCODE='55000';
 END IF;
 IF p_granted THEN
   IF NOT EXISTS (SELECT 1 FROM compliance.consents WHERE user_id=u AND purpose=purpose_code AND withdrawn_at IS NULL) THEN
     INSERT INTO compliance.consents(id, user_id, purpose, granted_at) VALUES (gen_random_uuid(), u, purpose_code, clock_timestamp());
   END IF;
 ELSE
   UPDATE compliance.consents SET withdrawn_at=clock_timestamp() WHERE user_id=u AND purpose=purpose_code AND withdrawn_at IS NULL;
 END IF;
 INSERT INTO communication.preferences(id, user_id, channel, event_type, enabled)
 VALUES (gen_random_uuid(), u, 'WHATSAPP', 'BOOKING_CONFIRMED', p_granted)
 ON CONFLICT (user_id, channel, event_type) DO UPDATE SET enabled=EXCLUDED.enabled;
 RETURN p_granted;
END $$;

-- The caller's choice for the checkout switch. Never returns the full number.
CREATE FUNCTION communication.tx_whatsapp_consent_status() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'enabled', EXISTS (SELECT 1 FROM compliance.consents c WHERE c.user_id=u.id
                      AND c.purpose='WHATSAPP_BOOKING_CONFIRMATION' AND c.withdrawn_at IS NULL),
   'eligible', COALESCE(u.phone ~ '^\+91[6-9][0-9]{9}$', false),
   'phone_masked', CASE WHEN u.phone ~ '^\+91[6-9][0-9]{9}$' THEN '+91 ••••• ' || right(u.phone, 5) END)
 FROM iam.users u WHERE u.id = reservation.tx_actor()
$$;

-- 5. Worker gateways -----------------------------------------------------------------------
-- Why a confirmed booking must not be messaged (NULL = send). Shared by prepare and claim.
CREATE FUNCTION communication.whatsapp_skip_reason(o uuid, b uuid, event_at timestamptz) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE
   WHEN k.id IS NULL OR k.status <> 'CONFIRMED' THEN 'BOOKING_NOT_CONFIRMED'
   WHEN lower(s.period) <= clock_timestamp() THEN 'MATCH_STARTED'
   WHEN event_at < clock_timestamp() - interval '24 hours' THEN 'STALE_EVENT'
   WHEN NOT EXISTS (SELECT 1 FROM compliance.consents c WHERE c.user_id=k.user_id
                    AND c.purpose='WHATSAPP_BOOKING_CONFIRMATION' AND c.withdrawn_at IS NULL) THEN 'NO_CONSENT'
   WHEN u.phone IS NULL OR u.phone !~ '^\+91[6-9][0-9]{9}$' THEN 'NO_VALID_PHONE'
 END
 FROM (SELECT 1) one
 LEFT JOIN reservation.bookings k ON k.organization_id=o AND k.id=b
 LEFT JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
 LEFT JOIN iam.users u ON u.id=k.user_id
$$;

-- Turn up to p_limit BOOKING_CONFIRMED events into notification + delivery rows. Returns the count.
CREATE FUNCTION communication.tx_whatsapp_prepare(p_limit integer DEFAULT 50) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e operations.outbox_events%ROWTYPE; o uuid; uid uuid; nid uuid; reason text; n integer := 0;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'limit 1-500' USING ERRCODE='22023'; END IF;
 FOR e IN SELECT * FROM operations.outbox_events
          WHERE event_type='BOOKING_CONFIRMED' AND published_at IS NULL
          ORDER BY created_at LIMIT p_limit FOR UPDATE SKIP LOCKED LOOP
   o := (e.payload->>'organization_id')::uuid;
   SELECT user_id INTO uid FROM reservation.bookings WHERE organization_id=o AND id=e.aggregate_id;
   IF uid IS NOT NULL THEN
     reason := communication.whatsapp_skip_reason(o, e.aggregate_id, e.created_at);
     nid := NULL;
     INSERT INTO communication.notifications(id, user_id, event_type, title, body, created_at, organization_id, booking_id)
     VALUES (gen_random_uuid(), uid, 'BOOKING_CONFIRMED', 'Booking confirmed', 'WhatsApp booking confirmation',
             clock_timestamp(), o, e.aggregate_id)
     ON CONFLICT (organization_id, booking_id, event_type) WHERE booking_id IS NOT NULL DO NOTHING
     RETURNING id INTO nid;
     IF nid IS NOT NULL THEN
       INSERT INTO communication.deliveries(id, notification_id, channel, status, recipient_phone, error_code, next_attempt_at)
       SELECT gen_random_uuid(), nid, 'WHATSAPP', CASE WHEN reason IS NULL THEN 'PENDING' ELSE 'SKIPPED' END,
              CASE WHEN reason IS NULL THEN u.phone END, reason, clock_timestamp()
       FROM iam.users u WHERE u.id=uid;
     END IF;
   END IF;
   UPDATE operations.outbox_events SET published_at=clock_timestamp() WHERE id=e.id;
   n := n + 1;
 END LOOP;
 RETURN n;
END $$;

-- Claim one due delivery: SENDING, attempts+1, committed by the caller before the provider call.
-- Returns the message parameters, or NULL when nothing is due.
CREATE FUNCTION communication.tx_whatsapp_claim(p_stuck_after interval DEFAULT interval '10 minutes') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; nt communication.notifications%ROWTYPE; reason text; result jsonb;
BEGIN
 -- A worker that died after claiming may or may not have reached the provider: never resend blindly.
 UPDATE communication.deliveries SET status='UNKNOWN', error_code='WORKER_INTERRUPTED', updated_at=clock_timestamp()
 WHERE channel='WHATSAPP' AND status='SENDING' AND updated_at < clock_timestamp() - p_stuck_after;
 LOOP
   SELECT * INTO d FROM communication.deliveries
   WHERE channel='WHATSAPP' AND status='PENDING' AND next_attempt_at <= clock_timestamp()
   ORDER BY next_attempt_at LIMIT 1 FOR UPDATE SKIP LOCKED;
   IF NOT FOUND THEN RETURN NULL; END IF;
   SELECT * INTO STRICT nt FROM communication.notifications WHERE id=d.notification_id;
   -- Re-check at send time: cancelled since, match started, consent withdrawn or phone changed.
   reason := communication.whatsapp_skip_reason(nt.organization_id, nt.booking_id, nt.created_at);
   IF reason IS NULL AND d.recipient_phone IS DISTINCT FROM (SELECT phone FROM iam.users WHERE id=nt.user_id) THEN
     reason := 'PHONE_CHANGED';
   END IF;
   IF reason IS NULL THEN EXIT; END IF;
   UPDATE communication.deliveries SET status='SKIPPED', error_code=reason, updated_at=clock_timestamp() WHERE id=d.id;
 END LOOP;
 UPDATE communication.deliveries SET status='SENDING', attempts=attempts+1, updated_at=clock_timestamp() WHERE id=d.id;
 SELECT jsonb_build_object(
   'delivery_id', d.id, 'attempt', d.attempts + 1, 'phone', d.recipient_phone, 'booking_id', k.id,
   'display_name', u.display_name, 'ground_name', g.name, 'locality', l.name, 'city', c.name,
   'starts_at', lower(s.period), 'ends_at', upper(s.period), 'side', q.side,
   'latitude', CASE WHEN ga.location IS NOT NULL THEN public.ST_Y(ga.location::public.geometry) END,
   'longitude', CASE WHEN ga.location IS NOT NULL THEN public.ST_X(ga.location::public.geometry) END)
 INTO result
 FROM reservation.bookings k
 JOIN iam.users u ON u.id=k.user_id
 JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
 JOIN venue.playing_areas pa ON pa.organization_id=s.organization_id AND pa.id=s.area_id
 JOIN venue.grounds g ON g.organization_id=pa.organization_id AND g.id=pa.ground_id
 LEFT JOIN reservation.quotes q ON q.organization_id=k.organization_id AND q.id=k.quote_id
 LEFT JOIN venue.ground_addresses ga ON ga.organization_id=g.organization_id AND ga.ground_id=g.id
 LEFT JOIN master.localities l ON l.id=ga.locality_id
 LEFT JOIN master.cities c ON c.id=ga.city_id
 WHERE k.organization_id=nt.organization_id AND k.id=nt.booking_id;
 RETURN result;
END $$;

-- Record the provider call outcome for a claimed delivery. Returns the delivery's status afterwards.
--   ACCEPTED  provider took the message (p_provider_ref = message id); p_cost_micros is the estimate.
--   RETRY     provably not sent (no connection, 429/5xx before acceptance): back off, FAILED at p_max_attempts.
--   UNKNOWN   the request may have reached the provider: kept for a person, never resent automatically.
--   FAILED    permanent rejection.
CREATE FUNCTION communication.tx_whatsapp_result(p_delivery uuid, p_outcome text, p_provider_ref text, p_error text,
  p_cost_micros bigint, p_max_attempts integer, p_retry_after interval) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; err text := left(NULLIF(btrim(p_error), ''), 300); next_status text;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('ACCEPTED','RETRY','UNKNOWN','FAILED') THEN
   RAISE EXCEPTION 'invalid outcome' USING ERRCODE='22023';
 END IF;
 IF p_outcome='ACCEPTED' AND (p_provider_ref IS NULL OR length(p_provider_ref) NOT BETWEEN 1 AND 200) THEN
   RAISE EXCEPTION 'provider message id required' USING ERRCODE='22023';
 END IF;
 IF p_max_attempts IS NULL OR p_max_attempts NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'max attempts 1-10' USING ERRCODE='22023'; END IF;
 SELECT * INTO d FROM communication.deliveries WHERE id=p_delivery AND channel='WHATSAPP' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'delivery not found' USING ERRCODE='P0002'; END IF;
 IF d.attempts > 0 THEN
   INSERT INTO communication.delivery_attempts(id, delivery_id, attempt_no, outcome, attempted_at)
   VALUES (gen_random_uuid(), d.id, d.attempts, left(p_outcome || COALESCE(': ' || err, ''), 300), clock_timestamp())
   ON CONFLICT (delivery_id, attempt_no) DO NOTHING;
 END IF;
 -- Only a claimed row takes an outcome. A late ACCEPTED still fills in the message id of an UNKNOWN
 -- row or of one a status callback already moved forward.
 IF d.status <> 'SENDING' THEN
   IF p_outcome='ACCEPTED' AND d.provider_ref IS NULL AND d.status IN ('UNKNOWN','SENT','DELIVERED','READ','FAILED') THEN
     UPDATE communication.deliveries SET provider_ref=p_provider_ref,
       status=CASE WHEN status='UNKNOWN' THEN 'ACCEPTED' ELSE status END,
       sent_at=COALESCE(sent_at, clock_timestamp()), estimated_cost_micros=COALESCE(estimated_cost_micros, p_cost_micros),
       updated_at=clock_timestamp()
     WHERE id=d.id RETURNING status INTO next_status;
     RETURN next_status;
   END IF;
   RETURN d.status;
 END IF;
 next_status := CASE p_outcome
   WHEN 'ACCEPTED' THEN 'ACCEPTED'
   WHEN 'RETRY' THEN CASE WHEN d.attempts >= p_max_attempts THEN 'FAILED' ELSE 'PENDING' END
   ELSE p_outcome END;
 UPDATE communication.deliveries SET
   status=next_status,
   provider_ref=CASE WHEN p_outcome='ACCEPTED' THEN p_provider_ref ELSE provider_ref END,
   sent_at=CASE WHEN p_outcome='ACCEPTED' THEN clock_timestamp() ELSE sent_at END,
   estimated_cost_micros=CASE WHEN p_outcome='ACCEPTED' THEN p_cost_micros ELSE estimated_cost_micros END,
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

-- Apply a provider status callback (sent, delivered, read, failed). p_event_key deduplicates; p_delivery is
-- the id we sent as callback data, used to match a delivery whose message id we never received.
-- Returns DUPLICATE, UNMATCHED, IGNORED (would move backwards) or the delivery's new status.
CREATE FUNCTION communication.tx_whatsapp_status(p_event_key text, p_provider_ref text, p_status text,
  p_delivery uuid, p_error text, p_payload jsonb) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; wid uuid := gen_random_uuid(); st text := upper(btrim(p_status));
        ranks constant jsonb := '{"PENDING":0,"SENDING":0,"UNKNOWN":0,"ACCEPTED":1,"SENT":2,"DELIVERED":3,"READ":4}';
        outcome text;
BEGIN
 IF p_event_key IS NULL OR length(p_event_key) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'event key required' USING ERRCODE='22023'; END IF;
 IF st IS NULL OR st NOT IN ('SENT','DELIVERED','READ','FAILED') THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 IF p_provider_ref IS NULL OR length(p_provider_ref) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'provider message id required' USING ERRCODE='22023'; END IF;
 INSERT INTO operations.webhook_events(id, provider, event_key, payload, received_at, status)
 VALUES (wid, 'meta_whatsapp', p_event_key, COALESCE(p_payload, '{}'::jsonb), clock_timestamp(), 'RECEIVED')
 ON CONFLICT (provider, event_key) DO NOTHING;
 IF NOT FOUND THEN RETURN 'DUPLICATE'; END IF;

 SELECT * INTO d FROM communication.deliveries
 WHERE channel='WHATSAPP' AND (provider_ref=p_provider_ref OR (p_delivery IS NOT NULL AND id=p_delivery AND provider_ref IS NULL))
 ORDER BY (provider_ref=p_provider_ref) DESC NULLS LAST LIMIT 1 FOR UPDATE;
 IF NOT FOUND THEN
   UPDATE operations.webhook_events SET status='UNMATCHED' WHERE id=wid;
   RETURN 'UNMATCHED';
 END IF;

 IF d.status IN ('SKIPPED','FAILED')
    OR (st='FAILED' AND d.status NOT IN ('SENDING','UNKNOWN','ACCEPTED','SENT'))
    OR (st<>'FAILED' AND (ranks->>st)::int <= COALESCE((ranks->>d.status)::int, 99)) THEN
   UPDATE operations.webhook_events SET status='IGNORED' WHERE id=wid;
   -- An older status still teaches us the message id of an UNKNOWN delivery.
   IF d.provider_ref IS NULL THEN
     UPDATE communication.deliveries SET provider_ref=p_provider_ref, updated_at=clock_timestamp() WHERE id=d.id;
   END IF;
   RETURN 'IGNORED';
 END IF;

 UPDATE communication.deliveries SET
   status=st,
   provider_ref=COALESCE(provider_ref, p_provider_ref),
   sent_at=COALESCE(sent_at, clock_timestamp()),
   delivered_at=CASE WHEN st IN ('DELIVERED','READ') THEN COALESCE(delivered_at, clock_timestamp()) ELSE delivered_at END,
   read_at=CASE WHEN st='READ' THEN clock_timestamp() ELSE read_at END,
   error_code=CASE WHEN st='FAILED' THEN left(COALESCE(NULLIF(btrim(p_error), ''), 'provider failed'), 300) ELSE error_code END,
   updated_at=clock_timestamp()
 WHERE id=d.id RETURNING status INTO outcome;
 UPDATE operations.webhook_events SET status='APPLIED' WHERE id=wid;
 RETURN outcome;
END $$;

-- 6. Ownership and execute rights ----------------------------------------------------------
ALTER FUNCTION communication.booking_confirmed_event() OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_consent(boolean) OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_consent_status() OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.whatsapp_skip_reason(uuid,uuid,timestamptz) OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_prepare(integer) OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_claim(interval) OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_result(uuid,text,text,text,bigint,integer,interval) OWNER TO pitchgo_notify_owner;
ALTER FUNCTION communication.tx_whatsapp_status(text,text,text,uuid,text,jsonb) OWNER TO pitchgo_notify_owner;

REVOKE ALL ON FUNCTION communication.booking_confirmed_event(), communication.tx_whatsapp_consent(boolean),
  communication.tx_whatsapp_consent_status(),
  communication.whatsapp_skip_reason(uuid,uuid,timestamptz), communication.tx_whatsapp_prepare(integer),
  communication.tx_whatsapp_claim(interval), communication.tx_whatsapp_result(uuid,text,text,text,bigint,integer,interval),
  communication.tx_whatsapp_status(text,text,text,uuid,text,jsonb) FROM PUBLIC;
GRANT USAGE ON SCHEMA communication TO pitchgo_app;
GRANT EXECUTE ON FUNCTION communication.tx_whatsapp_consent(boolean), communication.tx_whatsapp_consent_status(),
  communication.tx_whatsapp_prepare(integer),
  communication.tx_whatsapp_claim(interval), communication.tx_whatsapp_result(uuid,text,text,text,bigint,integer,interval),
  communication.tx_whatsapp_status(text,text,text,uuid,text,jsonb) TO pitchgo_app;

-- 7. Verified phone number at sign-in ------------------------------------------------------
-- Called by the API in the same transaction as iam.mobile_sign_in / iam.mobile_refresh, with the new
-- session's digest. Only the Firebase-verified phone_number claim is passed; there is no endpoint that
-- lets a customer type a number. Updates only the live session's own, active user, and only on change.
-- Returns true when the stored number changed.
GRANT UPDATE(phone) ON iam.users TO pitchgo_identity_owner;

CREATE FUNCTION iam.mobile_record_phone(p_digest text, p_uid text, p_phone text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_digest IS NULL OR p_digest !~ '^[0-9a-f]{64}$' OR p_uid IS NULL OR length(p_uid) NOT BETWEEN 1 AND 128 THEN
   RAISE EXCEPTION 'invalid phone input' USING ERRCODE='22023';
 END IF;
 IF p_phone IS NULL OR p_phone !~ '^\+[1-9][0-9]{7,14}$' THEN RAISE EXCEPTION 'invalid phone input' USING ERRCODE='22023'; END IF;
 UPDATE iam.users u SET phone=p_phone
 FROM iam.sessions s
 WHERE s.token_digest=p_digest AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp()
   AND s.user_id=u.id AND u.firebase_uid=p_uid AND u.status='ACTIVE' AND u.phone IS DISTINCT FROM p_phone;
 RETURN FOUND;
END $$;

ALTER FUNCTION iam.mobile_record_phone(text,text,text) OWNER TO pitchgo_identity_owner;
REVOKE ALL ON FUNCTION iam.mobile_record_phone(text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION iam.mobile_record_phone(text,text,text) TO pitchgo_app;
