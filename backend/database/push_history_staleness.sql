-- 0046: push history without sending, a 24-hour staleness rule, and cleanup of 0045.
--  * tx_push_prepare(limit, send): always records the notification (in-app history). With send=false
--    (PUSH_ENABLED off) every delivery is SKIPPED 'PUSH_DISABLED', so enabling push later sends no backlog.
--  * Events older than 24 hours are recorded but never sent ('STALE_EVENT'), both at prepare and at claim
--    time (a worker outage must not deliver day-old pushes).
--  * Drops ux_push_outbox_sources (a non-unique index on the primary key, unused).

DROP INDEX operations.ux_push_outbox_sources;

DROP FUNCTION communication.tx_push_prepare(integer);

CREATE FUNCTION communication.tx_push_prepare(p_limit integer DEFAULT 100, p_send boolean DEFAULT true) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e operations.outbox_events%ROWTYPE; b uuid; o uuid; u uuid; sid uuid; nid uuid;
  starts timestamptz; title_text text; body_text text; reason text; count_prepared integer := 0; kind text;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 OR p_send IS NULL THEN
   RAISE EXCEPTION 'invalid limit' USING ERRCODE='22023';
 END IF;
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
   reason := CASE WHEN NOT p_send THEN 'PUSH_DISABLED'
                  WHEN e.created_at < clock_timestamp() - interval '24 hours' THEN 'STALE_EVENT'
                  ELSE communication.push_v1_skip(u,kind,b,o,sid) END;
   INSERT INTO communication.deliveries(id,notification_id,channel,status,error_code,next_attempt_at,push_token_id)
   SELECT gen_random_uuid(),nid,'PUSH',CASE WHEN reason IS NULL AND t.id IS NOT NULL THEN 'PENDING' ELSE 'SKIPPED' END,
     COALESCE(reason,CASE WHEN t.id IS NULL THEN 'NO_DEVICE' END),clock_timestamp(),t.id
   FROM (SELECT 1) x LEFT JOIN communication.push_tokens t ON t.user_id=u AND t.active AND t.platform='ANDROID';
   count_prepared := count_prepared+1;
 END LOOP;
 RETURN count_prepared;
END $$;

ALTER FUNCTION communication.tx_push_prepare(integer,boolean) OWNER TO pitchgo_push_owner;
REVOKE ALL ON FUNCTION communication.tx_push_prepare(integer,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION communication.tx_push_prepare(integer,boolean) TO pitchgo_app;

-- Same as 0045, plus the staleness rule. CREATE OR REPLACE keeps the owner and grants.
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
   reason := CASE WHEN t.id IS NULL THEN 'DEVICE_INACTIVE'
                  WHEN n.created_at < clock_timestamp() - interval '24 hours' THEN 'STALE_EVENT'
                  ELSE communication.push_v1_skip(n.user_id,n.event_type,
     (n.data->>'booking_id')::uuid,n.organization_id,(n.data->>'session_id')::uuid) END;
   IF reason IS NULL THEN EXIT; END IF;
   UPDATE communication.deliveries SET status='SKIPPED',error_code=reason,updated_at=clock_timestamp() WHERE id=d.id;
 END LOOP;
 UPDATE communication.deliveries SET status='SENDING', attempts=attempts+1,updated_at=clock_timestamp() WHERE id=d.id;
 RETURN jsonb_build_object('delivery_id',d.id,'attempt',d.attempts+1,'type',n.event_type,'title',n.title,'body',n.body,
   'booking_id',n.data->>'booking_id','digest',t.token_digest,'ciphertext',encode(t.token_ciphertext,'base64'));
END $$;
