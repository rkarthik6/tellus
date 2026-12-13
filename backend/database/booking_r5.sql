-- Candidate R5: fail closed on malformed historical policies and expose a restricted actor gateway.
CREATE FUNCTION reservation.validate_policy(v jsonb) RETURNS void LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE r jsonb; n integer; rate integer; previous_n integer := -1; previous_rate integer := -1;
BEGIN
 IF v IS NULL OR jsonb_typeof(v) IS DISTINCT FROM 'object' OR v->>'rounding' IS DISTINCT FROM 'floor_minor' OR jsonb_typeof(v->'rules') IS DISTINCT FROM 'array' OR nullif(v->>'ground_id','') IS NULL OR nullif(v->>'policy_id','') IS NULL OR nullif(v->>'effective_at','') IS NULL OR jsonb_typeof(v->'version') IS DISTINCT FROM 'number' OR coalesce((v->>'version')::integer,0)<1 THEN RAISE EXCEPTION 'invalid cancellation policy' USING ERRCODE='23514'; END IF;
 PERFORM (v->>'ground_id')::uuid,(v->>'policy_id')::uuid;
 IF NOT isfinite((v->>'effective_at')::timestamptz) THEN RAISE EXCEPTION 'invalid policy timestamp' USING ERRCODE='23514'; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(v->'rules') LOOP
  IF jsonb_typeof(r->'notice_minutes') IS DISTINCT FROM 'number' OR jsonb_typeof(r->'refund_bps') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'invalid policy rule' USING ERRCODE='23514'; END IF;
  n:=(r->>'notice_minutes')::integer; rate:=(r->>'refund_bps')::integer;
  IF n<=previous_n OR rate NOT BETWEEN 0 AND 10000 OR rate<previous_rate OR (previous_n=-1 AND n<>0) THEN RAISE EXCEPTION 'invalid policy thresholds' USING ERRCODE='23514'; END IF;
  previous_n:=n; previous_rate:=rate;
 END LOOP;
 IF previous_n=-1 THEN RAISE EXCEPTION 'empty cancellation policy' USING ERRCODE='23514'; END IF;
END $$;

CREATE FUNCTION reservation.guard_policy_insert() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 PERFORM reservation.validate_policy(NEW.cancellation_policy);
 IF NEW.policy_version IS DISTINCT FROM (NEW.cancellation_policy->>'version')::integer THEN RAISE EXCEPTION 'policy version mismatch' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER quote_policy_required BEFORE INSERT ON reservation.quotes FOR EACH ROW EXECUTE FUNCTION reservation.guard_policy_insert();
CREATE TRIGGER snapshot_policy_required BEFORE INSERT ON reservation.booking_price_snapshots FOR EACH ROW EXECUTE FUNCTION reservation.guard_policy_insert();
-- Dedicated group has no login. Actor login provisioning is an external trusted administrative operation.
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_booking_executor') THEN
   CREATE ROLE pitchgo_booking_executor NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_booking_executor'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_booking_executor role';
 END IF;
END $$;
REVOKE ALL ON ALL TABLES IN SCHEMA reservation FROM pitchgo_booking_executor;
CREATE FUNCTION reservation.bound_actor() RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid;
BEGIN
 IF session_user !~ '^pitchgo_actor_[0-9a-f]{32}$' OR NOT pg_has_role(session_user,'pitchgo_booking_executor','MEMBER') THEN RAISE EXCEPTION 'untrusted actor' USING ERRCODE='42501'; END IF;
 actor:=substring(session_user from 15)::uuid;
 IF NOT EXISTS(SELECT 1 FROM iam.users WHERE id=actor AND status='ACTIVE') THEN RAISE EXCEPTION 'inactive actor' USING ERRCODE='42501'; END IF;
 RETURN actor;
END $$;
CREATE FUNCTION reservation.actor_issue_quote(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN RETURN reservation.issue_quote(o,a,reservation.bound_actor(),p,ball,fmt,side_code); END $$;
CREATE FUNCTION reservation.actor_accept_quote(o uuid,q uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN
 PERFORM reservation.validate_policy(cancellation_policy) FROM reservation.quotes WHERE organization_id=o AND id=q AND user_id=reservation.bound_actor();
 RETURN reservation.accept_quote(o,q,reservation.bound_actor()); END $$;
CREATE FUNCTION reservation.actor_cancel_paid(o uuid,b uuid,reason uuid) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN RETURN reservation.cancel_paid(o,b,reservation.bound_actor(),reason); END $$;
CREATE FUNCTION reservation.actor_move_booking(o uuid,b uuid,a uuid,p tstzrange,ball text,fmt text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN
 PERFORM 1 FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=reservation.bound_actor();
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 RETURN reservation.move_booking(o,b,a,p,ball,fmt); END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA reservation FROM PUBLIC,pitchgo_app,pitchgo_booking_executor;
GRANT USAGE ON SCHEMA reservation TO pitchgo_booking_executor;
GRANT EXECUTE ON FUNCTION reservation.actor_issue_quote(uuid,uuid,tstzrange,text,text,text),reservation.actor_accept_quote(uuid,uuid),reservation.actor_cancel_paid(uuid,uuid,uuid),reservation.actor_move_booking(uuid,uuid,uuid,tstzrange,text,text) TO pitchgo_booking_executor;
