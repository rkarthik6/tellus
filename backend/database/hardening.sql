-- Administrative migration; no application grants. Existing invalid data fails migration.
ALTER TABLE iam.users ADD CONSTRAINT user_status_valid CHECK(status IN ('ACTIVE','INACTIVE','SUSPENDED','DELETED'));
ALTER TABLE iam.users ADD CONSTRAINT user_identity_nonblank CHECK(btrim(firebase_uid)<>'' AND btrim(display_name)<>'');
ALTER TABLE iam.sessions ADD CONSTRAINT session_digest_nonblank CHECK(btrim(token_digest)<>'');
ALTER TABLE organization.members ADD CONSTRAINT member_status_valid CHECK(status IN ('ACTIVE','INACTIVE','SUSPENDED'));
ALTER TABLE organization.settings ADD CONSTRAINT india_settings CHECK(currency='INR' AND timezone='Asia/Kolkata');
ALTER TABLE venue.operating_hours ADD CONSTRAINT operating_interval CHECK(opens_at<closes_at);
ALTER TABLE venue.special_hours ADD CONSTRAINT special_interval CHECK((closed AND opens_at IS NULL AND closes_at IS NULL) OR (NOT closed AND opens_at IS NOT NULL AND closes_at IS NOT NULL AND opens_at<closes_at));
ALTER TABLE venue.price_rules ADD CONSTRAINT price_interval CHECK(starts_at<ends_at);
ALTER TABLE venue.price_rules ADD CONSTRAINT price_priority_overlap EXCLUDE USING gist(organization_id WITH =,area_id WITH =,priority WITH =,tstzrange(starts_at,ends_at,'[)') WITH &&);
ALTER TABLE venue.operating_hours ADD CONSTRAINT operating_overlap EXCLUDE USING gist(organization_id WITH =,area_id WITH =,weekday WITH =,int8range((extract(epoch from opens_at)*1000000)::bigint,(extract(epoch from closes_at)*1000000)::bigint,'[)') WITH &&);
CREATE FUNCTION iam.guard_user_status() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF NEW.status=OLD.status THEN RETURN NEW; END IF;
 IF NOT ((OLD.status='ACTIVE' AND NEW.status IN ('INACTIVE','SUSPENDED','DELETED')) OR (OLD.status IN ('INACTIVE','SUSPENDED') AND NEW.status IN ('ACTIVE','DELETED'))) THEN RAISE EXCEPTION 'invalid user transition'; END IF;
 INSERT INTO iam.account_status_history(id,user_id,previous_status,new_status,changed_at) VALUES(gen_random_uuid(),OLD.id,OLD.status,NEW.status,clock_timestamp());
 IF NEW.status<>'ACTIVE' THEN UPDATE iam.sessions SET revoked_at=clock_timestamp() WHERE user_id=OLD.id AND revoked_at IS NULL; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER user_status_guard BEFORE UPDATE OF status ON iam.users FOR EACH ROW EXECUTE FUNCTION iam.guard_user_status();
CREATE FUNCTION organization.guard_member_status() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF NEW.status<>OLD.status AND NOT ((OLD.status='ACTIVE' AND NEW.status IN ('INACTIVE','SUSPENDED')) OR (OLD.status IN ('INACTIVE','SUSPENDED') AND NEW.status='ACTIVE')) THEN RAISE EXCEPTION 'invalid membership transition'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER member_status_guard BEFORE UPDATE OF status ON organization.members FOR EACH ROW EXECUTE FUNCTION organization.guard_member_status();
-- Authorization predicate for trusted backend use only; never trust caller-supplied identity at API boundary.
CREATE FUNCTION organization.has_ground_role(p_user uuid,p_org uuid,p_ground uuid,p_role text) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM iam.users u JOIN organization.members m ON m.user_id=u.id JOIN organization.member_roles mr ON mr.organization_id=m.organization_id AND mr.member_id=m.id JOIN iam.roles r ON r.id=mr.role_id JOIN venue.grounds g ON g.organization_id=m.organization_id AND g.id=p_ground WHERE u.id=p_user AND u.status='ACTIVE' AND m.organization_id=p_org AND m.status='ACTIVE' AND r.code=p_role AND (r.code='OWNER' OR (r.code IN ('GROUND_MANAGER','GROUND_STAFF') AND EXISTS(SELECT 1 FROM organization.ground_assignments a WHERE a.organization_id=m.organization_id AND a.member_id=m.id AND a.ground_id=g.id))))
$$;
-- Serialize mapping changes with acquire_session's area row lock. Freeze mapping while any allocation exists (conservative until lifecycle implemented).
CREATE FUNCTION venue.guard_mapping() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE o uuid; a uuid; BEGIN
 IF TG_OP='UPDATE' THEN RAISE EXCEPTION 'replace mapping using delete/insert'; END IF;
 IF TG_OP='DELETE' THEN o=OLD.organization_id; a=OLD.area_id; ELSE o=NEW.organization_id; a=NEW.area_id; END IF;
 PERFORM 1 FROM venue.playing_areas WHERE organization_id=o AND id=a FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown area'; END IF;
 IF EXISTS(SELECT 1 FROM reservation.match_sessions s JOIN reservation.resource_allocations r ON r.organization_id=s.organization_id AND r.session_id=s.id WHERE s.organization_id=o AND s.area_id=a) THEN RAISE EXCEPTION 'mapping frozen while allocations exist'; END IF;
 INSERT INTO venue.resource_mapping_history(id,organization_id,area_id,resource_id,action,changed_at) VALUES(gen_random_uuid(),o,a,CASE WHEN TG_OP='DELETE' THEN OLD.resource_id ELSE NEW.resource_id END,TG_OP,clock_timestamp());
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
CREATE TRIGGER mapping_guard BEFORE INSERT OR UPDATE OR DELETE ON venue.area_resources FOR EACH ROW EXECUTE FUNCTION venue.guard_mapping();
CREATE FUNCTION venue.replace_mapping(p_org uuid,p_area uuid,p_resources uuid[]) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$ DECLARE g uuid; BEGIN
 IF p_resources IS NULL OR cardinality(p_resources)=0 OR array_position(p_resources,NULL) IS NOT NULL OR cardinality(p_resources)<>(SELECT count(DISTINCT x) FROM unnest(p_resources) x) THEN RAISE EXCEPTION 'invalid resources'; END IF;
 SELECT ground_id INTO STRICT g FROM venue.playing_areas WHERE organization_id=p_org AND id=p_area FOR UPDATE;
 DELETE FROM venue.area_resources WHERE organization_id=p_org AND area_id=p_area;
 INSERT INTO venue.area_resources(organization_id,ground_id,area_id,resource_id) SELECT p_org,g,p_area,x FROM unnest(p_resources) x ORDER BY x;
END $$;
-- Candidate price lookup: a single rule must cover the entire requested interval. No client price accepted.
CREATE FUNCTION venue.resolve_price(p_org uuid,p_area uuid,p_start timestamptz,p_end timestamptz) RETURNS bigint LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$ DECLARE v bigint; BEGIN
 IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end THEN RAISE EXCEPTION 'invalid interval'; END IF;
 SELECT amount_minor INTO v FROM venue.price_rules WHERE organization_id=p_org AND area_id=p_area AND starts_at<=p_start AND ends_at>=p_end ORDER BY priority DESC LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'no covering price'; END IF; RETURN v;
END $$;
REVOKE ALL ON FUNCTION iam.guard_user_status(),organization.guard_member_status(),organization.has_ground_role(uuid,uuid,uuid,text),venue.guard_mapping(),venue.replace_mapping(uuid,uuid,uuid[]),venue.resolve_price(uuid,uuid,timestamptz,timestamptz) FROM PUBLIC;
INSERT INTO master.countries(id,code,name) VALUES('42e26e06-fb1b-5e58-bd03-eaa973b12d5b','IN','India') ON CONFLICT(code) DO NOTHING;
INSERT INTO master.ball_types(id,code,name) VALUES('20ca5df6-396a-5ea2-8bb9-99b363c521d2','TENNIS','Tennis') ON CONFLICT(code) DO NOTHING;
INSERT INTO master.ball_types(id,code,name) VALUES('873a55f5-a580-53dc-96fe-bda0c5a75294','LEATHER','Leather') ON CONFLICT(code) DO NOTHING;
INSERT INTO master.match_formats(id,code,name,overs) VALUES('6270907e-2e57-5bf1-95ef-fad0640847af','T20','Twenty overs',20) ON CONFLICT(code) DO NOTHING;
INSERT INTO master.match_formats(id,code,name,overs) VALUES('47067f9b-2792-507c-85a0-4efd1249962f','T10','Ten overs',10) ON CONFLICT(code) DO NOTHING;
INSERT INTO master.currencies(id,code,minor_digits) VALUES('c58a35df-9e70-53ec-adc7-b48649cc3530','INR',2) ON CONFLICT(code) DO NOTHING;
INSERT INTO master.languages(id,code,name) VALUES('af9ea862-2464-5358-bf0b-ada316dc3e94','en','English') ON CONFLICT(code) DO NOTHING;
INSERT INTO master.languages(id,code,name) VALUES('5c2d455a-285a-58b9-9c0c-5c0c3a7232e0','ta','Tamil') ON CONFLICT(code) DO NOTHING;
INSERT INTO master.languages(id,code,name) VALUES('60bbc0da-d5a5-5006-a9e8-5034969a8cc8','hi','Hindi') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('a3f44327-2936-56cb-be8c-94b1f3f63da1','CUSTOMER','Customer') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('0cc6db3e-ff1c-564d-bf93-8aecdc233813','TEAM_CAPTAIN','Team Captain') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('958b64c6-2700-578d-8070-12f5f8a96d7d','SCORER','Scorer') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('0e3d8e1f-50aa-5f07-a545-b88589096bc7','OWNER','Owner') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('4e2fc447-28bf-54ad-ade4-b2885a4829c9','GROUND_MANAGER','Ground Manager') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('1709ac07-f783-5cbd-914e-e424574630e5','GROUND_STAFF','Ground Staff') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('bdbb7510-5043-5bd9-bc66-1b50805ec22f','FINANCE_ADMIN','Finance Admin') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('29f1f3f4-c593-5c35-a0f2-c13c7b53df4f','SUPPORT_ADMIN','Support Admin') ON CONFLICT(code) DO NOTHING;
INSERT INTO iam.roles(id,code,name) VALUES('e04e0224-5d4b-511b-80b6-eded11091888','SUPER_ADMIN','Super Admin') ON CONFLICT(code) DO NOTHING;
