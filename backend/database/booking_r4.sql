-- Administrative booking workflows. Legacy policy snapshots remain unknown.
ALTER TABLE reservation.quotes ADD COLUMN cancellation_policy jsonb;
ALTER TABLE reservation.booking_price_snapshots ADD COLUMN cancellation_policy jsonb;

CREATE FUNCTION reservation.cancellation_terms(o uuid,g uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
   'ground_id',p.ground_id,'policy_id',p.id,'version',p.version,
   'effective_at',p.effective_at,'rounding','floor_minor',
   'rules',COALESCE((
     SELECT jsonb_agg(jsonb_build_object('notice_minutes',r.notice_minutes,'refund_bps',r.refund_bps)
                      ORDER BY r.notice_minutes)
     FROM venue.cancellation_rules r WHERE r.organization_id=p.organization_id AND r.policy_id=p.id
   ),'[]'::jsonb))
 FROM venue.booking_policies p WHERE p.organization_id=o AND p.ground_id=g
 AND p.effective_at<=statement_timestamp()
 ORDER BY p.effective_at DESC,p.version DESC LIMIT 1
$$;


CREATE OR REPLACE FUNCTION reservation.issue_quote(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE q uuid:=gen_random_uuid(); amount bigint; terms jsonb; g uuid;
BEGIN
 PERFORM reservation.lock_inventory(o);
 IF NOT EXISTS(SELECT 1 FROM iam.users WHERE id=u AND status='ACTIVE') THEN RAISE EXCEPTION 'inactive customer'; END IF;
 IF NOT reservation.available(o,a,p,ball,fmt,side_code) THEN RAISE EXCEPTION 'unavailable' USING ERRCODE='23P01'; END IF;
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=o AND id=a;
 terms:=reservation.cancellation_terms(o,g);
 IF terms IS NULL THEN RAISE EXCEPTION 'booking policy missing'; END IF;
 amount:=venue.resolve_price(o,a,lower(p),upper(p));
 IF side_code='TEAM_A' THEN amount:=amount/2+amount%2; ELSIF side_code='TEAM_B' THEN amount:=amount/2; END IF;
 INSERT INTO reservation.quotes(id,organization_id,area_id,user_id,period,total_minor,expires_at,side,ball_type,match_format,policy_version,cancellation_policy) VALUES(q,o,a,u,p,amount,least(lower(p),clock_timestamp()+interval '5 minutes'),side_code,ball,fmt,(terms->>'version')::integer,terms);
 RETURN q;
END $$;
CREATE OR REPLACE FUNCTION reservation.accept_quote(o uuid,q uuid,u uuid) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v reservation.quotes%ROWTYPE; b uuid:=gen_random_uuid(); s uuid; sides text[]; expiry timestamptz;
BEGIN
 PERFORM 1 FROM iam.users WHERE id=u AND status='ACTIVE' FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'inactive customer'; END IF;
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 SELECT * INTO STRICT v FROM reservation.quotes WHERE organization_id=o AND id=q AND user_id=u;
 IF v.expires_at<=clock_timestamp() OR v.policy_version IS NULL THEN RAISE EXCEPTION 'expired or legacy quote'; END IF;
 IF EXISTS(SELECT 1 FROM reservation.bookings WHERE organization_id=o AND quote_id=q) THEN RAISE EXCEPTION 'quote used' USING ERRCODE='23505'; END IF;
 IF (SELECT count(*) FROM reservation.holds h JOIN reservation.bookings k ON k.organization_id=h.organization_id AND k.quote_id=h.quote_id WHERE k.user_id=u AND h.status='ACTIVE' AND h.expires_at>clock_timestamp())>=2 THEN RAISE EXCEPTION 'hold limit'; END IF;
 IF NOT reservation.available(o,v.area_id,v.period,v.ball_type,v.match_format,v.side) THEN RAISE EXCEPTION 'unavailable' USING ERRCODE='23P01'; END IF;
 sides:=CASE v.side WHEN 'TEAM_A' THEN ARRAY['A'] WHEN 'TEAM_B' THEN ARRAY['B'] ELSE ARRAY['A','B'] END;
 SELECT id INTO s FROM reservation.match_sessions WHERE organization_id=o AND resource_ids=reservation.resource_set(o,v.area_id) AND period=v.period AND active;
 IF s IS NULL THEN s:=gen_random_uuid(); PERFORM reservation.acquire_session(o,s,v.area_id,v.period,v.ball_type,v.match_format,b,sides); ELSE INSERT INTO reservation.participation_rights SELECT o,s,x,b FROM unnest(sides) x; END IF;
 expiry:=least(lower(v.period),clock_timestamp()+interval '10 minutes');
 INSERT INTO reservation.bookings(id,organization_id,session_id,user_id,quote_id,status,total_minor,created_at) VALUES(b,o,s,u,q,'PENDING_PAYMENT',v.total_minor,clock_timestamp());
 INSERT INTO reservation.holds(id,organization_id,quote_id,session_id,expires_at,status) VALUES(gen_random_uuid(),o,q,s,expiry,'ACTIVE');
 INSERT INTO reservation.booking_price_snapshots(id,organization_id,booking_id,version,total_minor,policy_version,cancellation_policy) VALUES(gen_random_uuid(),o,b,1,v.total_minor,v.policy_version,v.cancellation_policy);
 RETURN b;
END $$;


CREATE OR REPLACE FUNCTION reservation.cancel_paid(o uuid,b uuid,u uuid,reason uuid) RETURNS bigint LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE k reservation.bookings%ROWTYPE; pay uuid; amount bigint; rate integer; terms jsonb; start_at timestamptz; cid uuid:=gen_random_uuid();
BEGIN
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=u FOR UPDATE;
 IF k.status='CANCELLED' THEN SELECT refund_minor INTO STRICT amount FROM reservation.cancellations WHERE organization_id=o AND booking_id=b; RETURN amount; END IF;
 IF k.status<>'CONFIRMED' THEN RAISE EXCEPTION 'confirmed booking required'; END IF;
 SELECT lower(s.period) INTO STRICT start_at FROM reservation.match_sessions s WHERE s.organization_id=o AND s.id=k.session_id;
 IF start_at<=clock_timestamp() THEN RAISE EXCEPTION 'booking started'; END IF;
 SELECT cancellation_policy INTO terms FROM reservation.booking_price_snapshots
 WHERE organization_id=o AND booking_id=b ORDER BY version DESC LIMIT 1;
 IF terms IS NULL THEN RAISE EXCEPTION 'historical cancellation policy missing'; END IF;
 SELECT r.refund_bps INTO rate
 FROM jsonb_to_recordset(terms->'rules') AS r(notice_minutes integer,refund_bps integer)
 WHERE r.notice_minutes<=extract(epoch FROM start_at-clock_timestamp())/60
 ORDER BY r.notice_minutes DESC LIMIT 1;
 IF rate IS NULL THEN RAISE EXCEPTION 'historical cancellation rule missing'; END IF;
 SELECT pa.payment_id INTO STRICT pay FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id WHERE po.organization_id=o AND po.booking_id=b AND po.status='CAPTURED' AND pa.amount_minor=k.total_minor;
 amount:=floor(k.total_minor::numeric*rate/10000)::bigint;
 IF amount>0 THEN PERFORM finance.reserve_refund(o,cid,pay,amount); END IF;
 INSERT INTO reservation.cancellations(id,organization_id,booking_id,reason_id,refund_minor,requested_at) VALUES(cid,o,b,reason,amount,clock_timestamp());
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at) VALUES(gen_random_uuid(),'BOOKING_CANCELLED',cid,jsonb_build_object('organization_id',o,'booking_id',b,'payment_id',pay,'refund_minor',amount),clock_timestamp());
 UPDATE reservation.bookings SET status='CANCELLED' WHERE organization_id=o AND id=b;
 PERFORM reservation.release_rights(o,b); RETURN amount;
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
 IF amount<>booking.total_minor THEN RAISE EXCEPTION 'replacement price differs'; END IF;
 SELECT id INTO target FROM reservation.match_sessions WHERE organization_id=o
 AND resource_ids=reservation.resource_set(o,a) AND period=p AND active;
 IF target IS NULL THEN
   target:=gen_random_uuid();
   PERFORM reservation.acquire_session(o,target,a,p,ball,fmt,b,sides);
 ELSE
   INSERT INTO reservation.participation_rights
   SELECT o,target,side,b FROM unnest(sides) AS rights(side);
 END IF;
 UPDATE reservation.bookings SET session_id=target WHERE organization_id=o AND id=b;
 INSERT INTO reservation.booking_price_snapshots
   (id,organization_id,booking_id,version,total_minor,policy_version,cancellation_policy)
 VALUES(gen_random_uuid(),o,b,snapshot.version+1,amount,snapshot.policy_version,snapshot.cancellation_policy);
 INSERT INTO reservation.reschedules(id,organization_id,booking_id,old_session_id,new_session_id,status)
 VALUES(gen_random_uuid(),o,b,booking.session_id,target,'COMPLETED');
 RETURN target;
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC,pitchgo_app;
