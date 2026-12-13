-- Transactional Android V1. Keep the earlier schema and replace its event and delivery paths.
ALTER TABLE communication.push_tokens
  ADD COLUMN active boolean NOT NULL DEFAULT true,
  ADD COLUMN last_seen_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN disabled_at timestamptz,
  ADD COLUMN disabled_reason text,
  DROP CONSTRAINT push_tokens_token_digest_key;
CREATE UNIQUE INDEX ux_push_active_digest ON communication.push_tokens(token_digest) WHERE active;

ALTER TABLE communication.deliveries DROP CONSTRAINT deliveries_one_per_channel,
  ADD COLUMN push_token_id uuid REFERENCES communication.push_tokens(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX ux_deliveries_other_channel ON communication.deliveries(notification_id,channel) WHERE channel <> 'PUSH';
CREATE UNIQUE INDEX ux_push_delivery_device ON communication.deliveries(notification_id,push_token_id) WHERE channel = 'PUSH';
CREATE INDEX ix_deliveries_push_token ON communication.deliveries(push_token_id) WHERE push_token_id IS NOT NULL;

CREATE TABLE communication.push_event_claims (
  event_id uuid PRIMARY KEY REFERENCES operations.outbox_events(id) ON DELETE CASCADE,
  claimed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE communication.push_event_claims ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.push_event_claims FORCE ROW LEVEL SECURITY;
CREATE POLICY push_owner_claim ON communication.push_event_claims TO pitchgo_push_owner USING (true) WITH CHECK (true);
GRANT SELECT, INSERT ON communication.push_event_claims TO pitchgo_push_owner;
GRANT SELECT ON reservation.quotes, reservation.holds TO pitchgo_push_owner;
CREATE POLICY push_owner_read ON reservation.quotes FOR SELECT TO pitchgo_push_owner USING (true);
CREATE POLICY push_owner_read ON reservation.holds FOR SELECT TO pitchgo_push_owner USING (true);
GRANT EXECUTE ON FUNCTION reservation.tx_actor() TO pitchgo_push_owner;
GRANT UPDATE(title, body, read_at, category, data) ON communication.notifications TO pitchgo_push_owner;

-- Suppress historical outbox events when first rolling out the worker.
INSERT INTO communication.push_event_claims(event_id)
 SELECT id FROM operations.outbox_events
 WHERE event_type IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED');

DROP TRIGGER push_booking_event ON reservation.bookings;
CREATE OR REPLACE FUNCTION operations.support_notify_reply(p_ticket uuid, p_customer uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN RETURN; END $$;

REVOKE EXECUTE ON FUNCTION communication.tx_push_result(uuid,text,text,text,uuid[],integer,interval),
 communication.tx_push_register(bytea,text,text), communication.tx_push_preferences(),
 communication.tx_push_set_preferences(jsonb,boolean,time,time) FROM pitchgo_app;
UPDATE communication.deliveries SET status='SKIPPED', error_code='SUPERSEDED'
 WHERE channel='PUSH' AND status IN ('PENDING','SENDING');

ALTER TABLE communication.preferences DROP CONSTRAINT preferences_push_topic;
ALTER TABLE communication.preferences ADD CONSTRAINT preferences_push_topic CHECK (
 channel <> 'PUSH' OR event_type IN ('BOOKING_UPDATES','REFUND_UPDATES','MATCH_REMINDERS','SUPPORT_REPLIES','MARKETING',
 'BOOKING_CONFIRMED','BOOKING_CANCELLED','BOOKING_RESCHEDULED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED','REFUND_COMPLETED','PAYMENT_FAILED'));

CREATE FUNCTION communication.tx_push_register(p_installation uuid, p_platform text, p_ciphertext bytea, p_digest text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid; c record;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('pitchgo:push-registration',0));
 actor := reservation.tx_actor();
 SELECT * INTO c FROM communication.push_caller();
 IF p_installation IS DISTINCT FROM c.o_installation OR p_platform IS DISTINCT FROM 'ANDROID'
    OR p_ciphertext IS NULL OR p_digest IS NULL THEN
   RAISE EXCEPTION 'invalid installation or platform' USING ERRCODE='22023';
 END IF;
 -- A digest can be active on only one installation, even during token rotation.
 UPDATE communication.push_tokens SET active=false, disabled_at=clock_timestamp(), disabled_reason='REPLACED'
 WHERE active AND (token_digest=p_digest OR installation_id=p_installation)
   AND (user_id,installation_id) <> (actor,p_installation);
 INSERT INTO communication.push_tokens(id,user_id,installation_id,platform,token_ciphertext,token_digest)
 VALUES(gen_random_uuid(),actor,p_installation,p_platform,p_ciphertext,p_digest)
 ON CONFLICT(user_id,installation_id) DO UPDATE
 SET active=true, disabled_at=NULL, disabled_reason=NULL, token_ciphertext=EXCLUDED.token_ciphertext,
     token_digest=EXCLUDED.token_digest, platform=EXCLUDED.platform,
     last_seen_at=clock_timestamp(), updated_at=clock_timestamp();
 RETURN jsonb_build_object('registered',true);
END $$;

CREATE OR REPLACE FUNCTION communication.tx_push_unregister() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid; c record;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('pitchgo:push-registration',0));
 actor := reservation.tx_actor();
 SELECT * INTO c FROM communication.push_caller();
 UPDATE communication.push_tokens SET active=false, disabled_at=clock_timestamp(), disabled_reason='LOGOUT'
 WHERE user_id=actor AND installation_id=c.o_installation AND active;
 RETURN FOUND;
END $$;

CREATE OR REPLACE FUNCTION communication.push_forget_installation() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('pitchgo:push-registration',0));
 IF NOT EXISTS (SELECT 1 FROM iam.sessions s WHERE s.user_id=NEW.user_id AND s.installation_id=NEW.installation_id
       AND s.kind='MOBILE' AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()) THEN
   UPDATE communication.push_tokens SET active=false, disabled_at=clock_timestamp(), disabled_reason='LOGOUT'
   WHERE user_id=NEW.user_id AND installation_id=NEW.installation_id AND active;
 END IF;
 RETURN NULL;
END $$;

CREATE UNIQUE INDEX ux_push_generated_outbox ON operations.outbox_events((payload->>'organization_id'),aggregate_id,event_type)
 WHERE event_type IN ('PAYMENT_FAILED','REFUND_COMPLETED','BOOKING_RESCHEDULED');

CREATE FUNCTION communication.push_payment_failed_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM reservation.holds WHERE organization_id=NEW.organization_id AND quote_id=NEW.quote_id AND status='CANCELLED') THEN
   INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
   VALUES(gen_random_uuid(),'PAYMENT_FAILED',NEW.id,jsonb_build_object('organization_id',NEW.organization_id,'booking_id',NEW.id),clock_timestamp())
   ON CONFLICT DO NOTHING;
 END IF;
 RETURN NULL;
END $$;
CREATE TRIGGER push_payment_failed AFTER UPDATE OF status ON reservation.bookings
 FOR EACH ROW WHEN (OLD.status='PENDING_PAYMENT' AND NEW.status='EXPIRED')
 EXECUTE FUNCTION communication.push_payment_failed_event();

CREATE FUNCTION communication.push_refund_completed_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
 SELECT gen_random_uuid(),'REFUND_COMPLETED',NEW.refund_id,
        jsonb_build_object('organization_id',NEW.organization_id,'booking_id',e.payload->>'booking_id'),clock_timestamp()
 FROM operations.outbox_events e
 WHERE e.aggregate_id=NEW.refund_id AND e.payload->>'organization_id'=NEW.organization_id::text
   AND e.event_type IN ('BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED')
   AND e.payload ? 'booking_id'
 LIMIT 1 ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;
CREATE TRIGGER push_refund_completed AFTER INSERT OR UPDATE OF status ON finance.refund_events
 FOR EACH ROW WHEN (NEW.status='PROCESSED') EXECUTE FUNCTION communication.push_refund_completed_event();

CREATE FUNCTION communication.push_rescheduled_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
 VALUES(gen_random_uuid(),'BOOKING_RESCHEDULED',NEW.id,
        jsonb_build_object('organization_id',NEW.organization_id,'booking_id',NEW.booking_id,'session_id',NEW.new_session_id),clock_timestamp())
 ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;
CREATE TRIGGER push_rescheduled AFTER INSERT ON reservation.reschedules
 FOR EACH ROW EXECUTE FUNCTION communication.push_rescheduled_event();

CREATE FUNCTION communication.push_v1_skip(p_user uuid,p_kind text,p_book uuid,p_org uuid,p_session uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE
   WHEN u.status IS DISTINCT FROM 'ACTIVE' THEN 'INACTIVE_CUSTOMER'
   WHEN EXISTS (SELECT 1 FROM communication.preferences p WHERE p.user_id=p_user AND p.channel='PUSH' AND NOT p.enabled
      AND p.event_type IN (p_kind, CASE WHEN p_kind='BOOKING_RESCHEDULED' THEN 'RESCHEDULE_REFUND_RESERVED' END,
        CASE WHEN p_kind IN ('BOOKING_REFUND_RESERVED','REFUND_COMPLETED') THEN 'REFUND_UPDATES' ELSE 'BOOKING_UPDATES' END))
      THEN 'PREFERENCE_OFF'
   WHEN p_kind IN ('BOOKING_CONFIRMED','BOOKING_RESCHEDULED') AND k.status IS DISTINCT FROM 'CONFIRMED' THEN 'BOOKING_NOT_CONFIRMED'
   WHEN p_session IS NOT NULL AND k.session_id IS DISTINCT FROM p_session THEN 'BOOKING_MOVED'
   WHEN p_kind IN ('BOOKING_CONFIRMED','BOOKING_RESCHEDULED') AND lower(s.period)<=CURRENT_TIMESTAMP THEN 'MATCH_STARTED'
 END
 FROM (SELECT 1) x
 LEFT JOIN iam.users u ON u.id=p_user
 LEFT JOIN reservation.bookings k ON k.id=p_book AND k.organization_id=p_org
 LEFT JOIN reservation.match_sessions s ON s.id=k.session_id AND s.organization_id=k.organization_id
$$;

CREATE OR REPLACE FUNCTION communication.tx_push_prepare(p_limit integer DEFAULT 100) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e operations.outbox_events%ROWTYPE; b uuid; o uuid; u uuid; sid uuid; nid uuid;
  starts timestamptz; title_text text; body_text text; reason text; count_prepared integer := 0; kind text;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid limit' USING ERRCODE='22023'; END IF;
 FOR e IN SELECT x.* FROM operations.outbox_events x
   WHERE x.event_type IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED','BOOKING_RESCHEDULED','BOOKING_REFUND_RESERVED','REFUND_COMPLETED','PAYMENT_FAILED')
     AND NOT EXISTS(SELECT 1 FROM communication.push_event_claims c WHERE c.event_id=x.id)
   ORDER BY x.created_at,x.id LIMIT p_limit
 LOOP
   INSERT INTO communication.push_event_claims(event_id) VALUES(e.id) ON CONFLICT DO NOTHING;
   IF NOT FOUND THEN CONTINUE; END IF;
   o := (e.payload->>'organization_id')::uuid;
   b := (e.payload->>'booking_id')::uuid;
   sid := (e.payload->>'session_id')::uuid;
   kind := e.event_type;
   SELECT k.user_id,lower(s.period) INTO u,starts FROM reservation.bookings k
   JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=COALESCE(sid,k.session_id)
   JOIN reservation.quotes q ON q.organization_id=k.organization_id AND q.id=k.quote_id AND q.side='FULL'
   WHERE k.organization_id=o AND k.id=b;
   IF NOT FOUND THEN CONTINUE; END IF;
   CASE kind
     WHEN 'BOOKING_CONFIRMED' THEN title_text := 'Booking confirmed'; body_text := communication.push_when(starts);
     WHEN 'BOOKING_CANCELLED' THEN title_text := 'Booking cancelled';
       body_text := CASE WHEN (e.payload->>'refund_minor')::bigint > 0 THEN 'Your refund will be processed' ELSE 'Your slot was released' END;
     WHEN 'BOOKING_RESCHEDULED' THEN title_text := 'Booking rescheduled'; body_text := 'New time: ' || communication.push_when(starts);
     WHEN 'BOOKING_REFUND_RESERVED' THEN title_text := 'Refund initiated'; body_text := 'Your refund is being processed';
     WHEN 'REFUND_COMPLETED' THEN title_text := 'Refund completed'; body_text := 'Open Bookings to view the update';
     WHEN 'PAYMENT_FAILED' THEN title_text := 'Payment failed'; body_text := 'Your slot was released';
   END CASE;
   -- Confirmation shares a notification with WhatsApp, whichever worker prepares first.
   IF kind='BOOKING_CONFIRMED' THEN
     INSERT INTO communication.notifications(id,user_id,event_type,title,body,created_at,organization_id,booking_id,category,data)
     VALUES(gen_random_uuid(),u,kind,title_text,body_text,e.created_at,o,b,'TRANSACTIONAL',jsonb_build_object('booking_id',b))
     ON CONFLICT(organization_id,booking_id,event_type) WHERE booking_id IS NOT NULL DO UPDATE
     SET title=EXCLUDED.title, body=EXCLUDED.body, category=EXCLUDED.category, data=EXCLUDED.data
     RETURNING id INTO nid;
   ELSE
     INSERT INTO communication.notifications(id,user_id,event_type,title,body,created_at,organization_id,category,data,dedupe_key)
     VALUES(gen_random_uuid(),u,kind,title_text,body_text,e.created_at,o,'TRANSACTIONAL',
            jsonb_build_object('booking_id',b,'session_id',sid),'PUSH_V1:' || e.id)
     RETURNING id INTO nid;
   END IF;
   reason := communication.push_v1_skip(u,kind,b,o,sid);
   INSERT INTO communication.deliveries(id,notification_id,channel,status,error_code,next_attempt_at,push_token_id)
   SELECT gen_random_uuid(),nid,'PUSH',CASE WHEN reason IS NULL AND t.id IS NOT NULL THEN 'PENDING' ELSE 'SKIPPED' END,
     COALESCE(reason,CASE WHEN t.id IS NULL THEN 'NO_DEVICE' END),clock_timestamp(),t.id
   FROM (SELECT 1) x LEFT JOIN communication.push_tokens t ON t.user_id=u AND t.active AND t.platform='ANDROID';
   count_prepared := count_prepared+1;
 END LOOP;
 RETURN count_prepared;
END $$;

-- Allow WhatsApp to attach its delivery when the shared confirmation record already exists.
CREATE INDEX ux_push_outbox_sources ON operations.outbox_events(id)
 WHERE event_type IN ('BOOKING_CONFIRMED','BOOKING_CANCELLED','BOOKING_RESCHEDULED','BOOKING_REFUND_RESERVED','REFUND_COMPLETED','PAYMENT_FAILED');

CREATE OR REPLACE FUNCTION communication.tx_push_claim(p_stuck_after interval DEFAULT interval '10 minutes') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; n communication.notifications%ROWTYPE;
 t communication.push_tokens%ROWTYPE; reason text;
BEGIN
 UPDATE communication.deliveries SET status='UNKNOWN',error_code='WORKER_INTERRUPTED',updated_at=clock_timestamp()
 WHERE channel='PUSH' AND status='SENDING' AND updated_at<clock_timestamp()-p_stuck_after;
 LOOP
   SELECT * INTO d FROM communication.deliveries WHERE channel='PUSH' AND status='PENDING' AND next_attempt_at<=clock_timestamp()
   ORDER BY next_attempt_at,id LIMIT 1 FOR UPDATE SKIP LOCKED;
   IF NOT FOUND THEN RETURN NULL; END IF;
   SELECT * INTO n FROM communication.notifications WHERE id=d.notification_id;
   SELECT * INTO t FROM communication.push_tokens WHERE id=d.push_token_id AND user_id=n.user_id AND active;
   reason := CASE WHEN t.id IS NULL THEN 'DEVICE_INACTIVE' ELSE communication.push_v1_skip(n.user_id,n.event_type,
     (n.data->>'booking_id')::uuid,n.organization_id,(n.data->>'session_id')::uuid) END;
   IF reason IS NULL THEN EXIT; END IF;
   UPDATE communication.deliveries SET status='SKIPPED',error_code=reason,updated_at=clock_timestamp() WHERE id=d.id;
 END LOOP;
 UPDATE communication.deliveries SET status='SENDING', attempts=attempts+1,updated_at=clock_timestamp() WHERE id=d.id;
 RETURN jsonb_build_object('delivery_id',d.id,'attempt',d.attempts+1,'type',n.event_type,'title',n.title,'body',n.body,
   'booking_id',n.data->>'booking_id','digest',t.token_digest,'ciphertext',encode(t.token_ciphertext,'base64'));
END $$;

CREATE FUNCTION communication.tx_push_device_result(p_id uuid,p_attempt integer,p_digest text,p_outcome text,p_ref text,
 p_error text,p_max integer,p_delay interval) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d communication.deliveries%ROWTYPE; next_status text;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('ACCEPTED','RETRY','UNKNOWN','FAILED') OR p_max IS NULL OR p_max NOT BETWEEN 1 AND 10
    OR (p_outcome='ACCEPTED' AND COALESCE(length(p_ref),0) NOT BETWEEN 1 AND 300) THEN
   RAISE EXCEPTION 'invalid push result' USING ERRCODE='22023';
 END IF;
 SELECT * INTO STRICT d FROM communication.deliveries WHERE id=p_id AND channel='PUSH' FOR UPDATE;
 IF d.status<>'SENDING' OR d.attempts IS DISTINCT FROM p_attempt THEN RETURN d.status; END IF;
 INSERT INTO communication.delivery_attempts(id,delivery_id,attempt_no,outcome,attempted_at)
 VALUES(gen_random_uuid(),p_id,p_attempt,p_outcome,clock_timestamp());
 IF p_outcome='FAILED' AND p_error IN ('UNREGISTERED','INVALID_ARGUMENT','SENDER_ID_MISMATCH') THEN
   UPDATE communication.push_tokens SET active=false,disabled_at=clock_timestamp(),disabled_reason=p_error
   WHERE id=d.push_token_id AND token_digest=p_digest AND active;
 END IF;
 next_status := CASE WHEN p_outcome='RETRY' THEN CASE WHEN p_attempt<p_max THEN 'PENDING' ELSE 'FAILED' END ELSE p_outcome END;
 UPDATE communication.deliveries SET status=next_status,provider_ref=CASE WHEN next_status='ACCEPTED' THEN p_ref END,
   sent_at=CASE WHEN next_status='ACCEPTED' THEN clock_timestamp() END,
   error_code=left(CASE WHEN p_outcome='RETRY' AND next_status='FAILED' THEN 'MAX_ATTEMPTS: ' || p_error ELSE p_error END,300),
   updated_at=clock_timestamp(),next_attempt_at=CASE WHEN next_status='PENDING' THEN clock_timestamp()+p_delay*power(2,p_attempt-1) END
 WHERE id=p_id;
 RETURN next_status;
END $$;

CREATE INDEX ix_push_history ON communication.notifications(user_id,created_at DESC,id DESC) WHERE category='TRANSACTIONAL';

CREATE FUNCTION communication.tx_my_notifications(p_before timestamptz,p_before_id uuid,p_limit integer) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(to_jsonb(v) ORDER BY v.created_at DESC,v.id DESC),'[]'::jsonb)
 FROM (SELECT id,event_type AS type,title,body,created_at,read_at,data->>'booking_id' AS booking_id
   FROM communication.notifications WHERE user_id=reservation.tx_actor() AND category='TRANSACTIONAL'
   AND data ? 'booking_id' AND (p_before IS NULL OR (created_at,id) < (p_before,COALESCE(p_before_id,'00000000-0000-0000-0000-000000000000')))
   ORDER BY created_at DESC,id DESC LIMIT LEAST(GREATEST(p_limit,1),100)) v
$$;

CREATE FUNCTION communication.tx_unread_count() RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT count(*) FROM communication.notifications WHERE user_id=reservation.tx_actor()
 AND category='TRANSACTIONAL' AND data ? 'booking_id' AND read_at IS NULL
$$;

CREATE FUNCTION communication.tx_mark_read(p_id uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 UPDATE communication.notifications SET read_at=COALESCE(read_at,clock_timestamp())
 WHERE id=p_id AND user_id=reservation.tx_actor() AND category='TRANSACTIONAL' AND data ? 'booking_id';
 RETURN FOUND;
END $$;

CREATE FUNCTION communication.tx_mark_all_read() RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE changed bigint;
BEGIN
 UPDATE communication.notifications SET read_at=clock_timestamp()
 WHERE user_id=reservation.tx_actor() AND category='TRANSACTIONAL' AND data ? 'booking_id' AND read_at IS NULL;
 GET DIAGNOSTICS changed=ROW_COUNT;
 RETURN changed;
END $$;

DO $$
DECLARE f text;
 internal text[] := ARRAY['push_payment_failed_event()','push_refund_completed_event()','push_rescheduled_event()',
   'push_v1_skip(uuid,text,uuid,uuid,uuid)'];
 gateways text[] := ARRAY['tx_push_register(uuid,text,bytea,text)','tx_push_device_result(uuid,integer,text,text,text,text,integer,interval)',
   'tx_my_notifications(timestamptz,uuid,integer)','tx_unread_count()','tx_mark_read(uuid)','tx_mark_all_read()'];
BEGIN
 FOREACH f IN ARRAY internal || gateways LOOP
   EXECUTE format('ALTER FUNCTION communication.%s OWNER TO pitchgo_push_owner',f);
   EXECUTE format('REVOKE ALL ON FUNCTION communication.%s FROM PUBLIC',f);
 END LOOP;
 FOREACH f IN ARRAY gateways LOOP
   EXECUTE format('GRANT EXECUTE ON FUNCTION communication.%s TO pitchgo_app',f);
 END LOOP;
END $$;

-- TODO: agree retention periods for device and delivery history before enabling production push.


-- The WhatsApp worker still processes its own outbox and can attach to a confirmation prepared by push.
CREATE OR REPLACE FUNCTION communication.tx_whatsapp_prepare(p_limit integer DEFAULT 50) RETURNS integer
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
     reason := communication.whatsapp_skip_reason(o,e.aggregate_id,e.created_at);
     INSERT INTO communication.notifications(id,user_id,event_type,title,body,created_at,organization_id,booking_id)
     VALUES(gen_random_uuid(),uid,'BOOKING_CONFIRMED','Booking confirmed','WhatsApp booking confirmation',clock_timestamp(),o,e.aggregate_id)
     ON CONFLICT (organization_id,booking_id,event_type) WHERE booking_id IS NOT NULL DO NOTHING;
     SELECT id INTO nid FROM communication.notifications
     WHERE organization_id=o AND booking_id=e.aggregate_id AND event_type='BOOKING_CONFIRMED';
     INSERT INTO communication.deliveries(id,notification_id,channel,status,recipient_phone,error_code,next_attempt_at)
     SELECT gen_random_uuid(),nid,'WHATSAPP',CASE WHEN reason IS NULL THEN 'PENDING' ELSE 'SKIPPED' END,
            CASE WHEN reason IS NULL THEN u.phone END,reason,clock_timestamp()
     FROM iam.users u WHERE u.id=uid
     ON CONFLICT (notification_id,channel) WHERE channel<>'PUSH' DO NOTHING;
   END IF;
   UPDATE operations.outbox_events SET published_at=clock_timestamp() WHERE id=e.id;
   n := n+1;
 END LOOP;
 RETURN n;
END $$;
