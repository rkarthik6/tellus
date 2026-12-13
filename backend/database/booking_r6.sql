-- R6: narrow refund-only price adjustment; upward changes remain fail closed.
CREATE FUNCTION reservation.single_funded_payment(o uuid,b uuid,expected bigint) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE pay uuid; captured bigint; reserved bigint; original bigint;
BEGIN
 SELECT q.total_minor INTO STRICT original FROM reservation.bookings k JOIN reservation.quotes q ON q.organization_id=k.organization_id AND q.id=k.quote_id WHERE k.organization_id=o AND k.id=b;
 SELECT fp.id,fp.captured_minor,fp.refunded_minor INTO STRICT pay,captured,reserved FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id JOIN finance.payments fp ON fp.organization_id=pa.organization_id AND fp.id=pa.payment_id WHERE po.organization_id=o AND po.booking_id=b AND po.status='CAPTURED' AND po.amount_minor=original AND pa.amount_minor=original AND fp.captured_minor=original FOR UPDATE OF fp;
 IF captured-reserved<>expected OR EXISTS(SELECT 1 FROM finance.payment_orders WHERE organization_id=o AND booking_id=b AND status='CAPTURED' AND NOT EXISTS (SELECT 1 FROM finance.payment_allocations pa WHERE pa.organization_id=o AND pa.order_id=payment_orders.id AND pa.payment_id=pay)) THEN RAISE EXCEPTION 'unsupported funding history'; END IF;
 RETURN pay;
END $$;
CREATE OR REPLACE FUNCTION reservation.move_booking(o uuid,b uuid,a uuid,p tstzrange,ball text,fmt text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 booking reservation.bookings%ROWTYPE;
 snapshot reservation.booking_price_snapshots%ROWTYPE;
 sides text[];
 side_code text;
 target uuid;
 amount bigint;
 refund bigint;
 payment uuid;
 reschedule_id uuid:=gen_random_uuid();
BEGIN
 SELECT * INTO STRICT booking FROM reservation.bookings WHERE organization_id=o AND id=b;
 PERFORM 1 FROM iam.users WHERE id=booking.user_id AND status='ACTIVE' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'inactive customer'; END IF;
 PERFORM reservation.lock_inventory(o);
 PERFORM reservation.expire_holds(o);
 SELECT * INTO STRICT booking FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 IF booking.status<>'CONFIRMED' THEN RAISE EXCEPTION 'confirmed booking required'; END IF;
 IF NOT EXISTS(SELECT 1 FROM reservation.match_sessions WHERE organization_id=o AND id=booking.session_id AND lower(period)>clock_timestamp()) THEN
   RAISE EXCEPTION 'booking started';
 END IF;
 SELECT array_agg(r.side ORDER BY r.side) INTO sides
 FROM reservation.participation_rights r WHERE r.organization_id=o AND r.booking_id=b;
 side_code:=CASE sides WHEN ARRAY['A','B'] THEN 'FULL' WHEN ARRAY['A'] THEN 'TEAM_A' WHEN ARRAY['B'] THEN 'TEAM_B' END;
 IF side_code IS NULL THEN RAISE EXCEPTION 'booking rights missing'; END IF;
 SELECT * INTO STRICT snapshot FROM reservation.booking_price_snapshots
 WHERE organization_id=o AND booking_id=b ORDER BY version DESC LIMIT 1;
 IF EXISTS(SELECT 1 FROM reservation.match_sessions m WHERE m.organization_id=o AND m.id=booking.session_id
           AND m.area_id=a AND m.period=p AND m.ball_type=ball AND m.match_format=fmt) THEN
   RAISE EXCEPTION 'same session';
 END IF;

 -- The organization lock protects the transfer. Errors roll back the release.
 PERFORM reservation.release_rights(o,b);
 IF NOT reservation.available(o,a,p,ball,fmt,side_code) THEN
   RAISE EXCEPTION 'unavailable' USING ERRCODE='23P01';
 END IF;
 amount:=venue.resolve_price(o,a,lower(p),upper(p));
 IF side_code='TEAM_A' THEN amount:=amount/2+amount%2;
 ELSIF side_code='TEAM_B' THEN amount:=amount/2; END IF;
 IF amount>booking.total_minor THEN RAISE EXCEPTION 'additional capture required; original booking preserved'; END IF;
 refund:=booking.total_minor-amount;
 IF refund>0 THEN
   payment:=reservation.single_funded_payment(o,b,booking.total_minor);
   PERFORM finance.reserve_refund(o,reschedule_id,payment,refund);
   INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
   VALUES(gen_random_uuid(),'RESCHEDULE_REFUND_RESERVED',reschedule_id,
          jsonb_build_object('organization_id',o,'booking_id',b,'payment_id',payment,'refund_minor',refund),
          clock_timestamp());
 END IF;
 SELECT id INTO target FROM reservation.match_sessions WHERE organization_id=o
 AND resource_ids=reservation.resource_set(o,a) AND period=p AND active;
 IF target IS NULL THEN
   target:=gen_random_uuid();
   PERFORM reservation.acquire_session(o,target,a,p,ball,fmt,b,sides);
 ELSE
   INSERT INTO reservation.participation_rights
   SELECT o,target,side,b FROM unnest(sides) AS rights(side);
 END IF;
 UPDATE reservation.bookings SET session_id=target,total_minor=amount WHERE organization_id=o AND id=b;
 INSERT INTO reservation.booking_price_snapshots
   (id,organization_id,booking_id,version,total_minor,policy_version,cancellation_policy)
 VALUES(gen_random_uuid(),o,b,snapshot.version+1,amount,snapshot.policy_version,snapshot.cancellation_policy);
 INSERT INTO reservation.reschedules(id,organization_id,booking_id,old_session_id,new_session_id,status)
 VALUES(reschedule_id,o,b,booking.session_id,target,'COMPLETED');
 RETURN target;
END $$;

CREATE OR REPLACE FUNCTION reservation.cancel_paid(o uuid,b uuid,u uuid,reason uuid) RETURNS bigint LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE k reservation.bookings%ROWTYPE; pay uuid; amount bigint; rate integer; g uuid; pv integer; policy jsonb; start_at timestamptz; cid uuid:=gen_random_uuid();
BEGIN
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=u FOR UPDATE;
 IF k.status='CANCELLED' THEN SELECT refund_minor INTO STRICT amount FROM reservation.cancellations WHERE organization_id=o AND booking_id=b; RETURN amount; END IF;
 IF k.status<>'CONFIRMED' THEN RAISE EXCEPTION 'confirmed booking required'; END IF;
 SELECT a.ground_id,lower(s.period) INTO STRICT g,start_at FROM reservation.match_sessions s JOIN venue.playing_areas a ON a.organization_id=s.organization_id AND a.id=s.area_id WHERE s.organization_id=o AND s.id=k.session_id;
 IF start_at<=clock_timestamp() THEN RAISE EXCEPTION 'booking started'; END IF;
 SELECT cancellation_policy INTO STRICT policy FROM reservation.booking_price_snapshots WHERE organization_id=o AND booking_id=b ORDER BY version DESC LIMIT 1;
 PERFORM reservation.validate_policy(policy);
 SELECT (r->>'refund_bps')::integer INTO STRICT rate FROM jsonb_array_elements(policy->'rules') r WHERE (r->>'notice_minutes')::integer<=extract(epoch FROM start_at-clock_timestamp())/60 ORDER BY (r->>'notice_minutes')::integer DESC LIMIT 1;
 pay:=reservation.single_funded_payment(o,b,k.total_minor);
 amount:=floor(k.total_minor::numeric*rate/10000)::bigint;
 IF amount>0 THEN PERFORM finance.reserve_refund(o,cid,pay,amount); END IF;
 INSERT INTO reservation.cancellations(id,organization_id,booking_id,reason_id,refund_minor,requested_at) VALUES(cid,o,b,reason,amount,clock_timestamp());
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at) VALUES(gen_random_uuid(),'BOOKING_CANCELLED',cid,jsonb_build_object('organization_id',o,'booking_id',b,'payment_id',pay,'refund_minor',amount),clock_timestamp());
 UPDATE reservation.bookings SET status='CANCELLED' WHERE organization_id=o AND id=b;
 PERFORM reservation.release_rights(o,b); RETURN amount;
END $$;
-- Narrow identity reader: no login, no bypass, no write access.
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_identity_reader') THEN
   CREATE ROLE pitchgo_identity_reader NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_identity_reader'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_identity_reader role';
 END IF;
END $$;
GRANT USAGE ON SCHEMA iam,reservation TO pitchgo_identity_reader;
GRANT SELECT(id,status) ON iam.users TO pitchgo_identity_reader;
CREATE POLICY identity_reader_self ON iam.users FOR SELECT TO pitchgo_identity_reader USING (replace(id::text,'-','')=substring(session_user from 15) AND session_user ~ '^pitchgo_actor_[0-9a-f]{32}$');
ALTER FUNCTION reservation.bound_actor() OWNER TO pitchgo_identity_reader;
REVOKE ALL ON FUNCTION reservation.bound_actor(),reservation.single_funded_payment(uuid,uuid,bigint) FROM PUBLIC,pitchgo_app,pitchgo_booking_executor;
-- Existing workflow gateways still migration-owned: disable external execution pending dedicated ownership and complete RLS.
REVOKE EXECUTE ON FUNCTION reservation.actor_issue_quote(uuid,uuid,tstzrange,text,text,text),reservation.actor_accept_quote(uuid,uuid),reservation.actor_cancel_paid(uuid,uuid,uuid),reservation.actor_move_booking(uuid,uuid,uuid,tstzrange,text,text) FROM pitchgo_booking_executor;

CREATE OR REPLACE FUNCTION reservation.confirm_capture(o uuid,b uuid,payment uuid,order_id_arg uuid) RETURNS text LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE k reservation.bookings%ROWTYPE; h reservation.holds%ROWTYPE; original bigint; BEGIN
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 SELECT total_minor INTO STRICT original FROM reservation.quotes WHERE organization_id=o AND id=k.quote_id;
 IF NOT EXISTS(SELECT 1 FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id JOIN finance.payments fp ON fp.organization_id=pa.organization_id AND fp.id=pa.payment_id WHERE po.organization_id=o AND po.id=order_id_arg AND po.booking_id=b AND po.status='CAPTURED' AND pa.payment_id=payment AND pa.amount_minor=original AND po.amount_minor=original AND fp.captured_minor=original AND (k.status<>'PENDING_PAYMENT' OR fp.refunded_minor=0)) THEN RAISE EXCEPTION 'capture evidence missing'; END IF;
 IF k.status='CONFIRMED' THEN RETURN 'CONFIRMED'; END IF;
 IF k.status='CANCELLED' AND EXISTS(SELECT 1 FROM reservation.cancellations WHERE organization_id=o AND booking_id=b) THEN RETURN 'ALREADY_CANCELLED'; END IF;
 SELECT * INTO STRICT h FROM reservation.holds WHERE organization_id=o AND quote_id=k.quote_id FOR UPDATE;
 IF k.status<>'PENDING_PAYMENT' OR h.status<>'ACTIVE' OR h.expires_at<=clock_timestamp() THEN INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at) VALUES(gen_random_uuid(),'BOOKING_CAPTURE_RECONCILE',payment,jsonb_build_object('organization_id',o,'booking_id',b,'order_id',order_id_arg),clock_timestamp()) ON CONFLICT DO NOTHING; RETURN 'RECONCILIATION_REQUIRED'; END IF;
 UPDATE reservation.bookings SET status='CONFIRMED' WHERE organization_id=o AND id=b;
 UPDATE reservation.holds SET status='CONSUMED' WHERE organization_id=o AND id=h.id;
 RETURN 'CONFIRMED';
END $$;
