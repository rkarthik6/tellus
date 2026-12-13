-- R3 candidate; administrative execution only. No runtime grants.
ALTER TABLE reservation.quotes ADD COLUMN ball_type text, ADD COLUMN match_format text, ADD COLUMN policy_version integer;
ALTER TABLE reservation.match_sessions ADD COLUMN resource_ids uuid[];
UPDATE reservation.match_sessions s SET resource_ids=ARRAY(SELECT r.resource_id FROM reservation.resource_allocations r WHERE r.organization_id=s.organization_id AND r.session_id=s.id ORDER BY r.resource_id);
ALTER TABLE reservation.match_sessions ADD CHECK (NOT active OR (resource_ids IS NOT NULL AND cardinality(resource_ids)>0));
CREATE UNIQUE INDEX active_physical_identity ON reservation.match_sessions(organization_id,resource_ids,period) WHERE active;
CREATE FUNCTION reservation.resource_set(o uuid,a uuid) RETURNS uuid[] LANGUAGE sql STABLE SET search_path=pg_catalog AS $$ SELECT ARRAY(SELECT resource_id FROM venue.area_resources WHERE organization_id=o AND area_id=a ORDER BY resource_id) $$;
CREATE OR REPLACE FUNCTION reservation.available(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE s uuid; BEGIN
 IF side_code IS NULL OR side_code NOT IN ('TEAM_A','TEAM_B','FULL') OR NOT reservation.is_open(o,a,p) OR lower(p)<=clock_timestamp() OR NOT lower_inc(p) OR upper_inc(p) THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM venue.area_resources WHERE organization_id=o AND area_id=a) THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM venue.area_ball_types x JOIN master.ball_types t ON t.id=x.ball_type_id WHERE x.organization_id=o AND x.area_id=a AND t.code=ball) OR NOT EXISTS(SELECT 1 FROM venue.area_match_formats x JOIN master.match_formats t ON t.id=x.format_id WHERE x.organization_id=o AND x.area_id=a AND t.code=fmt) THEN RETURN false; END IF;
 SELECT id INTO s FROM reservation.match_sessions WHERE organization_id=o AND resource_ids=reservation.resource_set(o,a) AND period=p AND active AND ball_type=ball AND match_format=fmt;
 IF EXISTS(SELECT 1 FROM venue.area_resources x JOIN reservation.maintenance_blocks m USING(organization_id,resource_id) WHERE x.organization_id=o AND x.area_id=a AND m.released_at IS NULL AND m.period && p) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM venue.area_resources x JOIN reservation.resource_allocations r USING(organization_id,resource_id) WHERE x.organization_id=o AND x.area_id=a AND r.period && p AND r.session_id IS DISTINCT FROM s) THEN RETURN false; END IF;
 RETURN NOT EXISTS(SELECT 1 FROM reservation.participation_rights r WHERE r.organization_id=o AND r.session_id=s AND (side_code='FULL' OR r.side=right(side_code,1)));
END $$;
CREATE OR REPLACE FUNCTION reservation.acquire_session(p_org uuid,p_session uuid,p_area uuid,p_period tstzrange,p_ball text,p_format text,p_booking uuid,p_sides text[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE n integer; BEGIN
 PERFORM reservation.lock_inventory(p_org);
 IF p_sides IS NULL OR cardinality(p_sides) NOT IN (1,2) OR array_position(p_sides,NULL) IS NOT NULL OR NOT p_sides <@ ARRAY['A','B']::text[] THEN RAISE EXCEPTION 'invalid sides'; END IF;
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 INSERT INTO reservation.match_sessions(organization_id,id,area_id,period,ball_type,match_format,resource_ids) VALUES(p_org,p_session,p_area,p_period,p_ball,p_format,reservation.resource_set(p_org,p_area));
 INSERT INTO reservation.resource_allocations SELECT p_org,p_session,resource_id,p_period FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area ORDER BY resource_id;
 GET DIAGNOSTICS n=ROW_COUNT; IF n=0 THEN RAISE EXCEPTION 'no mapped resources'; END IF;
 INSERT INTO reservation.participation_rights SELECT p_org,p_session,s,p_booking FROM unnest(p_sides) s;
END $$;
CREATE FUNCTION reservation.issue_quote(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE q uuid:=gen_random_uuid(); amount bigint; pv integer; g uuid;
BEGIN
 PERFORM reservation.lock_inventory(o);
 IF NOT EXISTS(SELECT 1 FROM iam.users WHERE id=u AND status='ACTIVE') THEN RAISE EXCEPTION 'inactive customer'; END IF;
 IF NOT reservation.available(o,a,p,ball,fmt,side_code) THEN RAISE EXCEPTION 'unavailable' USING ERRCODE='23P01'; END IF;
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=o AND id=a;
 SELECT version INTO STRICT pv FROM venue.booking_policies WHERE organization_id=o AND ground_id=g AND effective_at<=clock_timestamp() ORDER BY effective_at DESC,version DESC LIMIT 1;
 amount:=venue.resolve_price(o,a,lower(p),upper(p));
 IF side_code='TEAM_A' THEN amount:=amount/2+amount%2; ELSIF side_code='TEAM_B' THEN amount:=amount/2; END IF;
 INSERT INTO reservation.quotes(id,organization_id,area_id,user_id,period,total_minor,expires_at,side,ball_type,match_format,policy_version) VALUES(q,o,a,u,p,amount,least(lower(p),clock_timestamp()+interval '5 minutes'),side_code,ball,fmt,pv);
 RETURN q;
END $$;
CREATE FUNCTION reservation.accept_quote(o uuid,q uuid,u uuid) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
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
 INSERT INTO reservation.booking_price_snapshots(id,organization_id,booking_id,version,total_minor,policy_version) VALUES(gen_random_uuid(),o,b,1,v.total_minor,v.policy_version);
 RETURN b;
END $$;
CREATE OR REPLACE FUNCTION reservation.create_hold(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE q uuid; BEGIN
 PERFORM 1 FROM iam.users WHERE id=u AND status='ACTIVE' FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'inactive customer'; END IF;
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 q:=reservation.issue_quote(o,a,u,p,ball,fmt,side_code); RETURN reservation.accept_quote(o,q,u);
END $$;
CREATE UNIQUE INDEX cancellation_booking_once ON reservation.cancellations(organization_id,booking_id);
CREATE FUNCTION reservation.cancel_paid(o uuid,b uuid,u uuid,reason uuid) RETURNS bigint LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE k reservation.bookings%ROWTYPE; pay uuid; amount bigint; rate integer; g uuid; pv integer; start_at timestamptz; cid uuid:=gen_random_uuid();
BEGIN
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=u FOR UPDATE;
 IF k.status='CANCELLED' THEN SELECT refund_minor INTO STRICT amount FROM reservation.cancellations WHERE organization_id=o AND booking_id=b; RETURN amount; END IF;
 IF k.status<>'CONFIRMED' THEN RAISE EXCEPTION 'confirmed booking required'; END IF;
 SELECT a.ground_id,lower(s.period) INTO STRICT g,start_at FROM reservation.match_sessions s JOIN venue.playing_areas a ON a.organization_id=s.organization_id AND a.id=s.area_id WHERE s.organization_id=o AND s.id=k.session_id;
 IF start_at<=clock_timestamp() THEN RAISE EXCEPTION 'booking started'; END IF;
 SELECT policy_version INTO STRICT pv FROM reservation.booking_price_snapshots WHERE organization_id=o AND booking_id=b ORDER BY version DESC LIMIT 1;
 SELECT r.refund_bps INTO STRICT rate FROM venue.cancellation_rules r JOIN venue.booking_policies p ON p.organization_id=r.organization_id AND p.id=r.policy_id WHERE p.organization_id=o AND p.ground_id=g AND p.version=pv AND r.notice_minutes<=extract(epoch FROM start_at-clock_timestamp())/60 ORDER BY r.notice_minutes DESC LIMIT 1;
 SELECT pa.payment_id INTO STRICT pay FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id WHERE po.organization_id=o AND po.booking_id=b AND po.status='CAPTURED' AND pa.amount_minor=k.total_minor;
 amount:=floor(k.total_minor::numeric*rate/10000)::bigint;
 IF amount>0 THEN PERFORM finance.reserve_refund(o,cid,pay,amount); END IF;
 INSERT INTO reservation.cancellations(id,organization_id,booking_id,reason_id,refund_minor,requested_at) VALUES(cid,o,b,reason,amount,clock_timestamp());
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at) VALUES(gen_random_uuid(),'BOOKING_CANCELLED',cid,jsonb_build_object('organization_id',o,'booking_id',b,'payment_id',pay,'refund_minor',amount),clock_timestamp());
 UPDATE reservation.bookings SET status='CANCELLED' WHERE organization_id=o AND id=b;
 PERFORM reservation.release_rights(o,b); RETURN amount;
END $$;
-- No direct access for application role; privileged migration owner remains trusted.
REVOKE ALL ON ALL TABLES IN SCHEMA reservation FROM PUBLIC,pitchgo_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC,pitchgo_app;
CREATE OR REPLACE FUNCTION venue.guard_mapping() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE o uuid; a uuid; BEGIN
 IF TG_OP='UPDATE' THEN RAISE EXCEPTION 'replace mapping using delete/insert'; END IF;
 IF TG_OP='DELETE' THEN o=OLD.organization_id; a=OLD.area_id; ELSE o=NEW.organization_id; a=NEW.area_id; END IF;
 PERFORM reservation.lock_inventory(o);
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=o AND id=a FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 IF EXISTS(SELECT 1 FROM reservation.match_sessions s JOIN reservation.resource_allocations r ON r.organization_id=s.organization_id AND r.session_id=s.id WHERE s.organization_id=o AND (s.area_id=a OR r.resource_id=ANY(reservation.resource_set(o,a)) OR r.resource_id=CASE WHEN TG_OP='DELETE' THEN OLD.resource_id ELSE NEW.resource_id END)) THEN RAISE EXCEPTION 'mapping frozen while allocations exist'; END IF;
 INSERT INTO venue.resource_mapping_history(id,organization_id,area_id,resource_id,action,changed_at) VALUES(gen_random_uuid(),o,a,CASE WHEN TG_OP='DELETE' THEN OLD.resource_id ELSE NEW.resource_id END,TG_OP,clock_timestamp());
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA venue FROM PUBLIC,pitchgo_app;
