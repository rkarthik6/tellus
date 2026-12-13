-- Administrative-only candidate workflow. All writers must use these functions.
-- READ COMMITTED required; coarse organization lock serializes inventory operations.
CREATE FUNCTION reservation.lock_inventory(o uuid) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF current_setting('transaction_isolation') <> 'read committed' THEN RAISE EXCEPTION 'READ COMMITTED required'; END IF;
 PERFORM 1 FROM organization.organizations WHERE id=o FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown organization'; END IF;
END $$;
CREATE FUNCTION reservation.guard_maintenance() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'release maintenance instead'; END IF;
 PERFORM reservation.lock_inventory(NEW.organization_id);
 IF TG_OP='UPDATE' AND (NEW.organization_id,NEW.id,NEW.resource_id,NEW.period) IS DISTINCT FROM (OLD.organization_id,OLD.id,OLD.resource_id,OLD.period) THEN RAISE EXCEPTION 'maintenance identity immutable'; END IF;
 IF NEW.released_at IS NULL AND (EXISTS(SELECT 1 FROM reservation.resource_allocations r WHERE r.organization_id=NEW.organization_id AND r.resource_id=NEW.resource_id AND r.period && NEW.period) OR EXISTS(SELECT 1 FROM reservation.maintenance_blocks m WHERE m.organization_id=NEW.organization_id AND m.resource_id=NEW.resource_id AND m.id<>NEW.id AND m.released_at IS NULL AND m.period && NEW.period)) THEN RAISE EXCEPTION 'maintenance conflict' USING ERRCODE='23P01'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER maintenance_guard BEFORE INSERT OR UPDATE OR DELETE ON reservation.maintenance_blocks FOR EACH ROW EXECUTE FUNCTION reservation.guard_maintenance();
CREATE FUNCTION reservation.guard_allocation() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 PERFORM reservation.lock_inventory(NEW.organization_id);
 IF EXISTS(SELECT 1 FROM reservation.maintenance_blocks m WHERE m.organization_id=NEW.organization_id AND m.resource_id=NEW.resource_id AND m.released_at IS NULL AND m.period && NEW.period) THEN RAISE EXCEPTION 'maintenance conflict' USING ERRCODE='23P01'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER allocation_guard BEFORE INSERT OR UPDATE ON reservation.resource_allocations FOR EACH ROW EXECUTE FUNCTION reservation.guard_allocation();
-- Lock organization before area in legacy acquisition too.
CREATE OR REPLACE FUNCTION reservation.acquire_session(p_org uuid,p_session uuid,p_area uuid,p_period tstzrange,p_ball text,p_format text,p_booking uuid,p_sides text[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE n integer; BEGIN
 PERFORM reservation.lock_inventory(p_org);
 IF p_sides IS NULL OR cardinality(p_sides) NOT IN (1,2) OR array_position(p_sides,NULL) IS NOT NULL OR NOT p_sides <@ ARRAY['A','B']::text[] THEN RAISE EXCEPTION 'invalid sides'; END IF;
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 INSERT INTO reservation.match_sessions VALUES(p_org,p_session,p_area,p_period,p_ball,p_format);
 INSERT INTO reservation.resource_allocations SELECT p_org,p_session,resource_id,p_period FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area ORDER BY resource_id;
 GET DIAGNOSTICS n=ROW_COUNT; IF n=0 THEN RAISE EXCEPTION 'no mapped resources'; END IF;
 INSERT INTO reservation.participation_rights SELECT p_org,p_session,s,p_booking FROM unnest(p_sides) s;
END $$;
CREATE FUNCTION reservation.release_rights(o uuid,b uuid) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE s uuid; BEGIN
 PERFORM reservation.lock_inventory(o);
 SELECT session_id INTO STRICT s FROM reservation.bookings WHERE organization_id=o AND id=b;
 DELETE FROM reservation.participation_rights WHERE organization_id=o AND booking_id=b;
 IF NOT EXISTS(SELECT 1 FROM reservation.participation_rights WHERE organization_id=o AND session_id=s) THEN DELETE FROM reservation.resource_allocations WHERE organization_id=o AND session_id=s; END IF;
END $$;
CREATE FUNCTION reservation.expire_holds(o uuid) RETURNS integer LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE r record; n integer:=0; BEGIN
 PERFORM reservation.lock_inventory(o);
 FOR r IN SELECT h.id,b.id AS booking FROM reservation.holds h JOIN reservation.bookings b ON b.organization_id=h.organization_id AND b.quote_id=h.quote_id WHERE h.organization_id=o AND h.status='ACTIVE' AND h.expires_at<=clock_timestamp() AND b.status='PENDING_PAYMENT' LOOP
 UPDATE reservation.holds SET status='EXPIRED' WHERE organization_id=o AND id=r.id;
 UPDATE reservation.bookings SET status='EXPIRED' WHERE organization_id=o AND id=r.booking;
 PERFORM reservation.release_rights(o,r.booking); n:=n+1;
 END LOOP; RETURN n;
END $$;
CREATE UNIQUE INDEX booking_quote_once ON reservation.bookings(organization_id,quote_id) WHERE quote_id IS NOT NULL;
CREATE UNIQUE INDEX hold_quote_once ON reservation.holds(organization_id,quote_id);
CREATE INDEX hold_expiry_scan ON reservation.holds(organization_id,expires_at) WHERE status='ACTIVE';
CREATE INDEX session_lookup ON reservation.match_sessions(organization_id,area_id,period);
CREATE FUNCTION reservation.immutable_snapshot() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN RAISE EXCEPTION 'immutable pricing record'; END $$;
CREATE TRIGGER snapshot_immutable BEFORE UPDATE OR DELETE ON reservation.booking_price_snapshots FOR EACH ROW EXECUTE FUNCTION reservation.immutable_snapshot();
CREATE TRIGGER quote_immutable BEFORE UPDATE OR DELETE ON reservation.quotes FOR EACH ROW EXECUTE FUNCTION reservation.immutable_snapshot();
CREATE FUNCTION reservation.create_hold(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s uuid; b uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); amount bigint; sides text[]; expiry timestamptz; pv integer; g uuid;
BEGIN
 PERFORM 1 FROM iam.users WHERE id=u AND status='ACTIVE' FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'inactive customer'; END IF;
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 IF p IS NULL OR isempty(p) OR lower_inf(p) OR upper_inf(p) OR NOT lower_inc(p) OR upper_inc(p) OR lower(p)<=clock_timestamp() THEN RAISE EXCEPTION 'invalid period'; END IF;
 sides:=CASE side_code WHEN 'TEAM_A' THEN ARRAY['A'] WHEN 'TEAM_B' THEN ARRAY['B'] WHEN 'FULL' THEN ARRAY['A','B'] ELSE NULL END; IF sides IS NULL THEN RAISE EXCEPTION 'invalid side'; END IF;
 IF (SELECT count(*) FROM reservation.holds h JOIN reservation.bookings k ON k.organization_id=h.organization_id AND k.quote_id=h.quote_id WHERE k.user_id=u AND h.status='ACTIVE' AND h.expires_at>clock_timestamp())>=2 THEN RAISE EXCEPTION 'hold limit'; END IF;
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=o AND id=a FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM venue.area_ball_types x JOIN master.ball_types t ON t.id=x.ball_type_id WHERE x.organization_id=o AND x.area_id=a AND t.code=ball) OR NOT EXISTS(SELECT 1 FROM venue.area_match_formats x JOIN master.match_formats t ON t.id=x.format_id WHERE x.organization_id=o AND x.area_id=a AND t.code=fmt) THEN RAISE EXCEPTION 'unsupported match'; END IF;
 SELECT version INTO STRICT pv FROM venue.booking_policies WHERE organization_id=o AND ground_id=g AND effective_at<=clock_timestamp() ORDER BY effective_at DESC,version DESC LIMIT 1;
 amount:=venue.resolve_price(o,a,lower(p),upper(p));
 -- Candidate flat full price, split odd paise to A. Business approval required.
 IF side_code='TEAM_A' THEN amount:=amount/2+amount%2; ELSIF side_code='TEAM_B' THEN amount:=amount/2; END IF;
 SELECT id INTO s FROM reservation.match_sessions m WHERE m.organization_id=o AND m.area_id=a AND m.period=p AND EXISTS(SELECT 1 FROM reservation.resource_allocations r WHERE r.organization_id=o AND r.session_id=m.id);
 IF s IS NULL THEN s:=gen_random_uuid(); PERFORM reservation.acquire_session(o,s,a,p,ball,fmt,b,sides);
 ELSE
 IF NOT EXISTS(SELECT 1 FROM reservation.match_sessions m WHERE m.organization_id=o AND m.id=s AND m.ball_type=ball AND m.match_format=fmt) THEN RAISE EXCEPTION 'incompatible session'; END IF;
 INSERT INTO reservation.participation_rights SELECT o,s,x,b FROM unnest(sides) x;
 END IF;
 expiry:=clock_timestamp()+interval '10 minutes';
 INSERT INTO reservation.quotes(id,organization_id,area_id,user_id,period,total_minor,expires_at,side) VALUES(q,o,a,u,p,amount,expiry,side_code);
 INSERT INTO reservation.bookings(id,organization_id,session_id,user_id,quote_id,status,total_minor,created_at) VALUES(b,o,s,u,q,'PENDING_PAYMENT',amount,clock_timestamp());
 INSERT INTO reservation.holds(id,organization_id,quote_id,session_id,expires_at,status) VALUES(gen_random_uuid(),o,q,s,expiry,'ACTIVE');
 INSERT INTO reservation.booking_price_snapshots(id,organization_id,booking_id,version,total_minor,policy_version) VALUES(gen_random_uuid(),o,b,1,amount,pv);
 RETURN b;
END $$;
CREATE FUNCTION reservation.confirm_capture(o uuid,b uuid,payment uuid,order_id_arg uuid) RETURNS text LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE k reservation.bookings%ROWTYPE; h reservation.holds%ROWTYPE; BEGIN
 PERFORM reservation.lock_inventory(o); PERFORM reservation.expire_holds(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM finance.payment_orders po JOIN finance.payment_allocations pa ON pa.organization_id=po.organization_id AND pa.order_id=po.id JOIN finance.payments fp ON fp.organization_id=pa.organization_id AND fp.id=pa.payment_id WHERE po.organization_id=o AND po.id=order_id_arg AND po.booking_id=b AND po.status='CAPTURED' AND pa.payment_id=payment AND pa.amount_minor=k.total_minor AND po.amount_minor=k.total_minor AND fp.captured_minor=k.total_minor AND fp.refunded_minor=0) THEN RAISE EXCEPTION 'capture evidence missing'; END IF;
 IF k.status='CONFIRMED' THEN RETURN 'CONFIRMED'; END IF;
 SELECT * INTO STRICT h FROM reservation.holds WHERE organization_id=o AND quote_id=k.quote_id FOR UPDATE;
 IF k.status<>'PENDING_PAYMENT' OR h.status<>'ACTIVE' OR h.expires_at<=clock_timestamp() THEN RETURN 'RECONCILIATION_REQUIRED'; END IF;
 UPDATE reservation.bookings SET status='CONFIRMED' WHERE organization_id=o AND id=b;
 UPDATE reservation.holds SET status='CONSUMED' WHERE organization_id=o AND id=h.id;
 RETURN 'CONFIRMED';
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC;
-- Same-price move of a confirmed booking; no payment adjustment is attempted.
CREATE FUNCTION reservation.move_booking(o uuid,b uuid,a uuid,p tstzrange,ball text,fmt text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE k reservation.bookings%ROWTYPE; side_code text; target uuid; ns uuid; BEGIN
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b;
 PERFORM 1 FROM iam.users WHERE id=k.user_id FOR UPDATE;
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 IF k.status<>'CONFIRMED' THEN RAISE EXCEPTION 'confirmed booking required'; END IF;
 IF EXISTS (SELECT 1 FROM reservation.match_sessions m WHERE m.organization_id=o AND m.id=k.session_id AND m.period && p) THEN RAISE EXCEPTION 'overlapping reschedule'; END IF;
 SELECT CASE count(*) WHEN 2 THEN 'FULL' WHEN 1 THEN CASE min(side) WHEN 'A' THEN 'TEAM_A' ELSE 'TEAM_B' END END INTO side_code FROM reservation.participation_rights WHERE organization_id=o AND booking_id=b;
 -- Acquire replacement before release; overlapping moves are conservatively rejected.
 target:=reservation.create_hold(o,a,k.user_id,p,ball,fmt,side_code);
 SELECT session_id INTO STRICT ns FROM reservation.bookings WHERE organization_id=o AND id=target AND total_minor=k.total_minor;
 IF ns=k.session_id THEN RAISE EXCEPTION 'same session'; END IF;
 PERFORM reservation.release_rights(o,b);
 UPDATE reservation.participation_rights SET booking_id=b WHERE organization_id=o AND booking_id=target;
 UPDATE reservation.bookings SET session_id=ns WHERE organization_id=o AND id=b;
 UPDATE reservation.holds SET status='CONSUMED' WHERE organization_id=o AND quote_id=(SELECT quote_id FROM reservation.bookings WHERE organization_id=o AND id=target);
 UPDATE reservation.bookings SET status='CANCELLED' WHERE organization_id=o AND id=target;
 INSERT INTO reservation.reschedules(id,organization_id,booking_id,old_session_id,new_session_id,status) VALUES(gen_random_uuid(),o,b,k.session_id,ns,'COMPLETED');
 RETURN ns;
END $$;
CREATE FUNCTION reservation.manual_hold(o uuid,a uuid,u uuid,p tstzrange,ball text,fmt text,side_code text,staff uuid,label text) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE b uuid; g uuid; BEGIN
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=o AND id=a;
 IF NOT (organization.has_ground_role(staff,o,g,'OWNER') OR organization.has_ground_role(staff,o,g,'GROUND_MANAGER')) THEN RAISE EXCEPTION 'staff unauthorized'; END IF;
 b:=reservation.create_hold(o,a,u,p,ball,fmt,side_code);
 INSERT INTO reservation.manual_booking_details(id,organization_id,booking_id,staff_id,customer_label) VALUES(gen_random_uuid(),o,b,staff,label);
 RETURN b;
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC;
