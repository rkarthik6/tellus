-- Reconstruction increment, not original catalogue. Administrative execution only.
CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE SCHEMA iam; CREATE SCHEMA organization; CREATE SCHEMA master; CREATE SCHEMA venue;
CREATE SCHEMA reservation; CREATE SCHEMA finance; CREATE SCHEMA cricket; CREATE SCHEMA tournament;
CREATE SCHEMA engagement; CREATE SCHEMA communication; CREATE SCHEMA compliance; CREATE SCHEMA operations;
CREATE TABLE organization.organizations (id uuid PRIMARY KEY, name text NOT NULL);
CREATE TABLE venue.grounds (organization_id uuid NOT NULL REFERENCES organization.organizations(id), id uuid NOT NULL, name text NOT NULL, PRIMARY KEY(organization_id,id));
CREATE TABLE venue.inventory_resources (organization_id uuid NOT NULL, ground_id uuid NOT NULL, id uuid NOT NULL, PRIMARY KEY(organization_id,id), UNIQUE(organization_id,ground_id,id), FOREIGN KEY(organization_id,ground_id) REFERENCES venue.grounds);
CREATE TABLE venue.playing_areas (organization_id uuid NOT NULL, ground_id uuid NOT NULL, id uuid NOT NULL, PRIMARY KEY(organization_id,id), UNIQUE(organization_id,ground_id,id), FOREIGN KEY(organization_id,ground_id) REFERENCES venue.grounds);
CREATE TABLE venue.area_resources (organization_id uuid NOT NULL, ground_id uuid NOT NULL, area_id uuid NOT NULL, resource_id uuid NOT NULL, PRIMARY KEY(organization_id,area_id,resource_id), FOREIGN KEY(organization_id,ground_id,area_id) REFERENCES venue.playing_areas(organization_id,ground_id,id), FOREIGN KEY(organization_id,ground_id,resource_id) REFERENCES venue.inventory_resources(organization_id,ground_id,id));
CREATE TABLE reservation.match_sessions (organization_id uuid NOT NULL, id uuid NOT NULL, area_id uuid NOT NULL, period tstzrange NOT NULL CHECK(NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period) AND NOT lower_inf(period) AND NOT upper_inf(period)), ball_type text NOT NULL CHECK(ball_type IN ('TENNIS','LEATHER')), match_format text NOT NULL, PRIMARY KEY(organization_id,id), FOREIGN KEY(organization_id,area_id) REFERENCES venue.playing_areas, UNIQUE(organization_id,id,period));
CREATE TABLE reservation.resource_allocations (organization_id uuid NOT NULL, session_id uuid NOT NULL, resource_id uuid NOT NULL, period tstzrange NOT NULL, PRIMARY KEY(organization_id,session_id,resource_id), FOREIGN KEY(organization_id,session_id,period) REFERENCES reservation.match_sessions(organization_id,id,period), FOREIGN KEY(organization_id,resource_id) REFERENCES venue.inventory_resources, EXCLUDE USING gist (organization_id WITH =, resource_id WITH =, period WITH &&));
CREATE TABLE reservation.participation_rights (organization_id uuid NOT NULL, session_id uuid NOT NULL, side text NOT NULL CHECK(side IN ('A','B')), booking_id uuid NOT NULL, PRIMARY KEY(organization_id,session_id,side), FOREIGN KEY(organization_id,session_id) REFERENCES reservation.match_sessions);
CREATE FUNCTION reservation.acquire_session(p_org uuid,p_session uuid,p_area uuid,p_period tstzrange,p_ball text,p_format text,p_booking uuid,p_sides text[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE n integer;
BEGIN
 IF p_sides IS NULL OR cardinality(p_sides) NOT IN (1,2) OR array_position(p_sides,NULL) IS NOT NULL OR NOT p_sides <@ ARRAY['A','B']::text[] THEN RAISE EXCEPTION 'invalid sides'; END IF;
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 INSERT INTO reservation.match_sessions VALUES(p_org,p_session,p_area,p_period,p_ball,p_format);
 INSERT INTO reservation.resource_allocations SELECT p_org,p_session,resource_id,p_period FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area ORDER BY resource_id;
 GET DIAGNOSTICS n=ROW_COUNT; IF n=0 THEN RAISE EXCEPTION 'no mapped resources'; END IF;
 INSERT INTO reservation.participation_rights SELECT p_org,p_session,s,p_booking FROM unnest(p_sides) AS s;
END $$;
CREATE TABLE finance.payments (organization_id uuid NOT NULL REFERENCES organization.organizations, id uuid NOT NULL, captured_minor bigint NOT NULL CHECK(captured_minor>0), refunded_minor bigint NOT NULL DEFAULT 0 CHECK(refunded_minor>=0 AND refunded_minor<=captured_minor), currency char(3) NOT NULL CHECK(currency='INR'), PRIMARY KEY(organization_id,id));
CREATE TABLE finance.refunds (organization_id uuid NOT NULL, id uuid NOT NULL, payment_id uuid NOT NULL, amount_minor bigint NOT NULL CHECK(amount_minor>0), PRIMARY KEY(organization_id,id), FOREIGN KEY(organization_id,payment_id) REFERENCES finance.payments);
CREATE FUNCTION finance.reserve_refund(p_org uuid,p_id uuid,p_payment uuid,p_amount bigint) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF p_amount IS NULL OR p_amount<=0 THEN RAISE EXCEPTION 'invalid amount'; END IF;
 UPDATE finance.payments SET refunded_minor=refunded_minor+p_amount WHERE organization_id=p_org AND id=p_payment AND p_amount<=captured_minor-refunded_minor;
 IF NOT FOUND THEN RAISE EXCEPTION 'refund exceeds balance'; END IF;
 INSERT INTO finance.refunds VALUES(p_org,p_id,p_payment,p_amount);
END $$;
CREATE TABLE finance.journals (organization_id uuid NOT NULL REFERENCES organization.organizations, id uuid NOT NULL, posted boolean NOT NULL DEFAULT false, PRIMARY KEY(organization_id,id));
CREATE TABLE finance.journal_lines (organization_id uuid NOT NULL, journal_id uuid NOT NULL, id uuid NOT NULL, account_code text NOT NULL, signed_minor bigint NOT NULL CHECK(signed_minor<>0), PRIMARY KEY(organization_id,journal_id,id), FOREIGN KEY(organization_id,journal_id) REFERENCES finance.journals);
CREATE FUNCTION finance.guard_journal() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF TG_OP='INSERT' THEN IF NEW.posted THEN RAISE EXCEPTION 'insert draft only'; END IF; RETURN NEW; END IF;
 IF OLD.posted THEN RAISE EXCEPTION 'posted journal immutable'; END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 IF NEW.organization_id<>OLD.organization_id OR NEW.id<>OLD.id THEN RAISE EXCEPTION 'identity immutable'; END IF;
 IF NEW.posted AND NOT EXISTS (SELECT 1 FROM finance.journal_lines WHERE organization_id=OLD.organization_id AND journal_id=OLD.id GROUP BY journal_id HAVING count(*)>=2 AND sum(signed_minor)=0) THEN RAISE EXCEPTION 'unbalanced journal'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER journal_guard BEFORE INSERT OR UPDATE OR DELETE ON finance.journals FOR EACH ROW EXECUTE FUNCTION finance.guard_journal();
CREATE FUNCTION finance.guard_line() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE o uuid; j uuid; p boolean; BEGIN
 IF TG_OP='UPDATE' AND (NEW.organization_id<>OLD.organization_id OR NEW.journal_id<>OLD.journal_id) THEN RAISE EXCEPTION 'journal identity immutable'; END IF;
 IF TG_OP='DELETE' THEN o=OLD.organization_id; j=OLD.journal_id; ELSE o=NEW.organization_id; j=NEW.journal_id; END IF;
 SELECT posted INTO p FROM finance.journals WHERE organization_id=o AND id=j FOR UPDATE;
 IF NOT FOUND OR p THEN RAISE EXCEPTION 'journal unavailable or posted'; END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
CREATE TRIGGER line_guard BEFORE INSERT OR UPDATE OR DELETE ON finance.journal_lines FOR EACH ROW EXECUTE FUNCTION finance.guard_line();
-- Deny all runtime access until authenticated tenant policies are implemented.
DO $$ DECLARE r record; BEGIN FOR r IN SELECT schemaname,tablename FROM pg_tables WHERE schemaname IN ('organization','venue','reservation','finance') LOOP
 EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY',r.schemaname,r.tablename);
 EXECUTE format('ALTER TABLE %I.%I FORCE ROW LEVEL SECURITY',r.schemaname,r.tablename);
END LOOP; END $$;
REVOKE ALL ON FUNCTION reservation.acquire_session(uuid,uuid,uuid,tstzrange,text,text,uuid,text[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION finance.reserve_refund(uuid,uuid,uuid,bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION finance.guard_journal(),finance.guard_line() FROM PUBLIC;
