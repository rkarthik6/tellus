-- Administrative-only. Keep organization serialization until verified finer locks.
ALTER TABLE reservation.match_sessions ADD COLUMN active boolean NOT NULL DEFAULT true;
UPDATE reservation.match_sessions s SET active=EXISTS(SELECT 1 FROM reservation.resource_allocations r WHERE r.organization_id=s.organization_id AND r.session_id=s.id);
CREATE UNIQUE INDEX active_session_identity ON reservation.match_sessions(organization_id,area_id,period) WHERE active;
CREATE UNIQUE INDEX capture_payment_once ON finance.payment_allocations(organization_id,payment_id);
CREATE UNIQUE INDEX capture_order_once ON finance.payment_allocations(organization_id,order_id);
CREATE UNIQUE INDEX late_capture_once ON operations.outbox_events((payload->>'organization_id'),aggregate_id) WHERE event_type='BOOKING_CAPTURE_RECONCILE';
CREATE FUNCTION reservation.guard_booking_status() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF TG_OP='INSERT' THEN IF NEW.status<>'PENDING_PAYMENT' THEN RAISE EXCEPTION 'initial booking status'; END IF;
 ELSIF NEW.status<>OLD.status AND NOT ((OLD.status='PENDING_PAYMENT' AND NEW.status IN ('CONFIRMED','EXPIRED','CANCELLED')) OR (OLD.status='CONFIRMED' AND NEW.status IN ('CANCELLED','COMPLETED'))) THEN RAISE EXCEPTION 'invalid booking transition'; END IF;
 IF TG_OP='INSERT' OR NEW.status<>OLD.status THEN INSERT INTO reservation.booking_status_history(id,organization_id,booking_id,status,changed_at) VALUES(gen_random_uuid(),NEW.organization_id,NEW.id,NEW.status,clock_timestamp()); END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER booking_status_guard AFTER INSERT OR UPDATE OF status ON reservation.bookings FOR EACH ROW EXECUTE FUNCTION reservation.guard_booking_status();
ALTER TABLE reservation.bookings ADD CHECK(status IN ('PENDING_PAYMENT','CONFIRMED','EXPIRED','CANCELLED','COMPLETED'));
ALTER TABLE reservation.holds ADD CHECK(status IN ('ACTIVE','EXPIRED','CONSUMED','CANCELLED'));
CREATE FUNCTION reservation.guard_hold_status() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF NEW.expires_at IS DISTINCT FROM OLD.expires_at OR (NEW.status<>OLD.status AND (OLD.status<>'ACTIVE' OR NEW.status NOT IN ('EXPIRED','CONSUMED','CANCELLED'))) THEN RAISE EXCEPTION 'invalid hold transition'; END IF; RETURN NEW;
END $$;
CREATE TRIGGER hold_status_guard BEFORE UPDATE ON reservation.holds FOR EACH ROW EXECUTE FUNCTION reservation.guard_hold_status();
CREATE FUNCTION reservation.is_open(o uuid,a uuid,p tstzrange) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p IS NULL OR isempty(p) OR lower_inf(p) OR upper_inf(p) THEN false ELSE
 (lower(p) AT TIME ZONE 'Asia/Kolkata')::date=(upper(p) AT TIME ZONE 'Asia/Kolkata')::date AND
 CASE WHEN EXISTS(SELECT 1 FROM venue.special_hours h WHERE h.organization_id=o AND h.area_id=a AND h.local_date=(lower(p) AT TIME ZONE 'Asia/Kolkata')::date)
 THEN EXISTS(SELECT 1 FROM venue.special_hours h WHERE h.organization_id=o AND h.area_id=a AND h.local_date=(lower(p) AT TIME ZONE 'Asia/Kolkata')::date AND NOT h.closed AND h.opens_at<=(lower(p) AT TIME ZONE 'Asia/Kolkata')::time AND h.closes_at>=(upper(p) AT TIME ZONE 'Asia/Kolkata')::time)
 ELSE EXISTS(SELECT 1 FROM venue.operating_hours h WHERE h.organization_id=o AND h.area_id=a AND h.weekday=extract(dow FROM lower(p) AT TIME ZONE 'Asia/Kolkata') AND h.opens_at<=(lower(p) AT TIME ZONE 'Asia/Kolkata')::time AND h.closes_at>=(upper(p) AT TIME ZONE 'Asia/Kolkata')::time) END END
$$;
CREATE FUNCTION reservation.available(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE s uuid; BEGIN
 IF side_code IS NULL OR side_code NOT IN ('TEAM_A','TEAM_B','FULL') OR NOT reservation.is_open(o,a,p) OR lower(p)<=clock_timestamp() OR NOT lower_inc(p) OR upper_inc(p) THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM venue.area_resources WHERE organization_id=o AND area_id=a) THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM venue.area_ball_types x JOIN master.ball_types t ON t.id=x.ball_type_id WHERE x.organization_id=o AND x.area_id=a AND t.code=ball) OR NOT EXISTS(SELECT 1 FROM venue.area_match_formats x JOIN master.match_formats t ON t.id=x.format_id WHERE x.organization_id=o AND x.area_id=a AND t.code=fmt) THEN RETURN false; END IF;
 SELECT id INTO s FROM reservation.match_sessions WHERE organization_id=o AND area_id=a AND period=p AND active AND ball_type=ball AND match_format=fmt;
 IF EXISTS(SELECT 1 FROM venue.area_resources x JOIN reservation.maintenance_blocks m USING(organization_id,resource_id) WHERE x.organization_id=o AND x.area_id=a AND m.released_at IS NULL AND m.period && p) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM venue.area_resources x JOIN reservation.resource_allocations r USING(organization_id,resource_id) WHERE x.organization_id=o AND x.area_id=a AND r.period && p AND r.session_id IS DISTINCT FROM s) THEN RETURN false; END IF;
 RETURN NOT EXISTS(SELECT 1 FROM reservation.participation_rights r WHERE r.organization_id=o AND r.session_id=s AND (side_code='FULL' OR r.side=right(side_code,1)));
END $$;
CREATE OR REPLACE FUNCTION reservation.acquire_session(p_org uuid,p_session uuid,p_area uuid,p_period tstzrange,p_ball text,p_format text,p_booking uuid,p_sides text[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE n integer; BEGIN
 PERFORM reservation.lock_inventory(p_org);
 IF p_sides IS NULL OR cardinality(p_sides) NOT IN (1,2) OR array_position(p_sides,NULL) IS NOT NULL OR NOT p_sides <@ ARRAY['A','B']::text[] THEN RAISE EXCEPTION 'invalid sides'; END IF;
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 INSERT INTO reservation.match_sessions(organization_id,id,area_id,period,ball_type,match_format) VALUES(p_org,p_session,p_area,p_period,p_ball,p_format);
 INSERT INTO reservation.resource_allocations SELECT p_org,p_session,resource_id,p_period FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area ORDER BY resource_id;
 GET DIAGNOSTICS n=ROW_COUNT; IF n=0 THEN RAISE EXCEPTION 'no mapped resources'; END IF;
 INSERT INTO reservation.participation_rights SELECT p_org,p_session,s,p_booking FROM unnest(p_sides) s;
END $$;
CREATE OR REPLACE FUNCTION reservation.release_rights(o uuid,b uuid) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE s uuid; BEGIN
 PERFORM reservation.lock_inventory(o);
 SELECT session_id INTO STRICT s FROM reservation.bookings WHERE organization_id=o AND id=b;
 DELETE FROM reservation.participation_rights WHERE organization_id=o AND booking_id=b;
 IF NOT EXISTS(SELECT 1 FROM reservation.participation_rights WHERE organization_id=o AND session_id=s) THEN UPDATE reservation.match_sessions SET active=false WHERE organization_id=o AND id=s; DELETE FROM reservation.resource_allocations WHERE organization_id=o AND session_id=s; END IF;
END $$;
CREATE OR REPLACE FUNCTION reservation.create_hold(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s uuid; b uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); amount bigint; sides text[]; expiry timestamptz; pv integer; g uuid;
BEGIN
 PERFORM 1 FROM iam.users WHERE id=u AND status='ACTIVE' FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'inactive customer'; END IF;
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 IF p IS NULL OR isempty(p) OR lower_inf(p) OR upper_inf(p) OR NOT lower_inc(p) OR upper_inc(p) OR lower(p)<=clock_timestamp() THEN RAISE EXCEPTION 'invalid period'; END IF;
 sides:=CASE side_code WHEN 'TEAM_A' THEN ARRAY['A'] WHEN 'TEAM_B' THEN ARRAY['B'] WHEN 'FULL' THEN ARRAY['A','B'] ELSE NULL END; IF sides IS NULL THEN RAISE EXCEPTION 'invalid side'; END IF;
 IF (SELECT count(*) FROM reservation.holds h JOIN reservation.bookings k ON k.organization_id=h.organization_id AND k.quote_id=h.quote_id WHERE k.user_id=u AND h.status='ACTIVE' AND h.expires_at>clock_timestamp())>=2 THEN RAISE EXCEPTION 'hold limit'; END IF;
 IF NOT reservation.available(o,a,p,ball,fmt,side_code) THEN RAISE EXCEPTION 'unavailable' USING ERRCODE='23P01'; END IF;
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=o AND id=a FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM venue.area_ball_types x JOIN master.ball_types t ON t.id=x.ball_type_id WHERE x.organization_id=o AND x.area_id=a AND t.code=ball) OR NOT EXISTS(SELECT 1 FROM venue.area_match_formats x JOIN master.match_formats t ON t.id=x.format_id WHERE x.organization_id=o AND x.area_id=a AND t.code=fmt) THEN RAISE EXCEPTION 'unsupported match'; END IF;
 SELECT version INTO STRICT pv FROM venue.booking_policies WHERE organization_id=o AND ground_id=g AND effective_at<=clock_timestamp() ORDER BY effective_at DESC,version DESC LIMIT 1;
 amount:=venue.resolve_price(o,a,lower(p),upper(p));
 -- Candidate flat full price, split odd paise to A. Business approval required.
 IF side_code='TEAM_A' THEN amount:=amount/2+amount%2; ELSIF side_code='TEAM_B' THEN amount:=amount/2; END IF;
 SELECT id INTO s FROM reservation.match_sessions m WHERE m.organization_id=o AND m.area_id=a AND m.period=p AND m.active;
 IF s IS NULL THEN s:=gen_random_uuid(); PERFORM reservation.acquire_session(o,s,a,p,ball,fmt,b,sides);
 ELSE
 IF NOT EXISTS(SELECT 1 FROM reservation.match_sessions m WHERE m.organization_id=o AND m.id=s AND m.ball_type=ball AND m.match_format=fmt) THEN RAISE EXCEPTION 'incompatible session'; END IF;
 INSERT INTO reservation.participation_rights SELECT o,s,x,b FROM unnest(sides) x;
 END IF;
 expiry:=least(lower(p),clock_timestamp()+interval '10 minutes');
 INSERT INTO reservation.quotes(id,organization_id,area_id,user_id,period,total_minor,expires_at,side) VALUES(q,o,a,u,p,amount,expiry,side_code);
 INSERT INTO reservation.bookings(id,organization_id,session_id,user_id,quote_id,status,total_minor,created_at) VALUES(b,o,s,u,q,'PENDING_PAYMENT',amount,clock_timestamp());
 INSERT INTO reservation.holds(id,organization_id,quote_id,session_id,expires_at,status) VALUES(gen_random_uuid(),o,q,s,expiry,'ACTIVE');
 INSERT INTO reservation.booking_price_snapshots(id,organization_id,booking_id,version,total_minor,policy_version) VALUES(gen_random_uuid(),o,b,1,amount,pv);
 RETURN b;
END $$;
CREATE OR REPLACE FUNCTION reservation.confirm_capture(o uuid,b uuid,payment uuid,order_id_arg uuid) RETURNS text LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE k reservation.bookings%ROWTYPE; h reservation.holds%ROWTYPE; BEGIN
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id JOIN finance.payments fp ON fp.organization_id=pa.organization_id AND fp.id=pa.payment_id WHERE po.organization_id=o AND po.id=order_id_arg AND po.booking_id=b AND po.status='CAPTURED' AND pa.payment_id=payment AND pa.amount_minor=k.total_minor AND po.amount_minor=k.total_minor AND fp.captured_minor=k.total_minor AND fp.refunded_minor=0) THEN RAISE EXCEPTION 'capture evidence missing'; END IF;
 IF k.status='CONFIRMED' THEN RETURN 'CONFIRMED'; END IF;
 SELECT * INTO STRICT h FROM reservation.holds WHERE organization_id=o AND quote_id=k.quote_id FOR UPDATE;
 IF k.status<>'PENDING_PAYMENT' OR h.status<>'ACTIVE' OR h.expires_at<=clock_timestamp() THEN INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at) VALUES(gen_random_uuid(),'BOOKING_CAPTURE_RECONCILE',payment,jsonb_build_object('organization_id',o,'booking_id',b,'order_id',order_id_arg),clock_timestamp()) ON CONFLICT DO NOTHING; RETURN 'RECONCILIATION_REQUIRED'; END IF;
 UPDATE reservation.bookings SET status='CONFIRMED' WHERE organization_id=o AND id=b;
 UPDATE reservation.holds SET status='CONSUMED' WHERE organization_id=o AND id=h.id;
 RETURN 'CONFIRMED';
END $$;
-- Cancellation only for unpaid holds; paid cancellation requires financial policy integration.
CREATE FUNCTION reservation.cancel_unpaid(o uuid,b uuid) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 UPDATE reservation.bookings SET status='CANCELLED' WHERE organization_id=o AND id=b AND status='PENDING_PAYMENT';
 IF NOT FOUND THEN RAISE EXCEPTION 'active unpaid booking required'; END IF;
 UPDATE reservation.holds SET status='CANCELLED' WHERE organization_id=o AND quote_id=(SELECT quote_id FROM reservation.bookings WHERE organization_id=o AND id=b);
 PERFORM reservation.release_rights(o,b);
END $$;
-- Match mapping lock order to booking (organization then area).
CREATE OR REPLACE FUNCTION venue.guard_mapping() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE o uuid; a uuid; BEGIN
 IF TG_OP='UPDATE' THEN RAISE EXCEPTION 'replace mapping using delete/insert'; END IF;
 IF TG_OP='DELETE' THEN o=OLD.organization_id; a=OLD.area_id; ELSE o=NEW.organization_id; a=NEW.area_id; END IF;
 PERFORM reservation.lock_inventory(o);
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=o AND id=a FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 IF EXISTS(SELECT 1 FROM reservation.match_sessions s JOIN reservation.resource_allocations r ON r.organization_id=s.organization_id AND r.session_id=s.id WHERE s.organization_id=o AND s.area_id=a) THEN RAISE EXCEPTION 'mapping frozen while allocations exist'; END IF;
 INSERT INTO venue.resource_mapping_history(id,organization_id,area_id,resource_id,action,changed_at) VALUES(gen_random_uuid(),o,a,CASE WHEN TG_OP='DELETE' THEN OLD.resource_id ELSE NEW.resource_id END,TG_OP,clock_timestamp());
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION venue.replace_mapping(p_org uuid,p_area uuid,p_resources uuid[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE g uuid; BEGIN
 IF p_resources IS NULL OR cardinality(p_resources)=0 OR array_position(p_resources,NULL) IS NOT NULL OR cardinality(p_resources)<>(SELECT count(DISTINCT x) FROM unnest(p_resources) x) THEN RAISE EXCEPTION 'invalid resources'; END IF;
 PERFORM reservation.lock_inventory(p_org);
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 DELETE FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area;
 INSERT INTO venue.area_resources(organization_id,ground_id,area_id,resource_id) SELECT p_org,g,p_area,x FROM unnest(p_resources) x ORDER BY x;
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC;
