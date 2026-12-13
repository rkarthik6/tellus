-- R9 (P1a): transaction-scoped actor gateways for the customer API, run by a dedicated
-- non-superuser owner, plus the payment-provider webhook inbox.
--
-- Security model (architecture-review Phase 1 item 12):
--  * The API connects as the single runtime role pitchgo_app and, inside each transaction,
--    runs set_config('app.actor_id', <user uuid>, true). The tx_* gateways derive the actor
--    from that setting and refuse missing, malformed or inactive actors.
--  * The gateways are SECURITY DEFINER and owned by pitchgo_booking_owner, a NOLOGIN role
--    with no superuser and no BYPASSRLS. Before r9 the workflow functions only worked when
--    run by the migration superuser, which bypasses RLS; that is why r6 revoked them.
--  * The owner receives EXECUTE on the inner workflow functions instead of owning them:
--    granting is the smaller change. The inner functions keep their invoker semantics and
--    stay revoked from PUBLIC, pitchgo_app and the executor role.
--  * The owner receives explicit table privileges plus RLS policies scoped TO the owner only.
--    Policies are row-unrestricted on purpose: availability and double-booking checks must
--    see every customer's rows. Per-customer ownership is enforced inside the gateways.
--  * iam.users, organization.organizations, venue.playing_areas, finance.payment_orders and
--    finance.payment_allocations are lock-only: the workflow takes
--    SELECT ... FOR UPDATE on them, which needs an UPDATE privilege and an UPDATE policy.
--    WITH CHECK (false) makes any actual UPDATE through the owner fail.
--  * Accepted risk: a compromised API process can set any actor id. The per-customer
--    login-role design (r5) was rejected because it cannot work with connection pooling
--    (architecture-review P4).

DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_booking_owner') THEN
   CREATE ROLE pitchgo_booking_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_booking_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
   RAISE EXCEPTION 'unsafe existing pitchgo_booking_owner role';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname='pitchgo_booking_owner') THEN
   RAISE EXCEPTION 'pitchgo_booking_owner must have no members';
 END IF;
END $$;

GRANT USAGE ON SCHEMA reservation,venue,master,finance,operations,iam,organization TO pitchgo_booking_owner;

-- Reference data: read only.
GRANT SELECT ON venue.area_resources,venue.area_ball_types,venue.area_match_formats,
  venue.operating_hours,venue.special_hours,venue.price_rules,venue.booking_policies,venue.cancellation_rules,
  master.ball_types,master.match_formats,reservation.maintenance_blocks TO pitchgo_booking_owner;
CREATE POLICY booking_owner_read ON venue.area_resources FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.area_ball_types FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.area_match_formats FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.operating_hours FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.special_hours FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.price_rules FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.booking_policies FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON venue.cancellation_rules FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON master.ball_types FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON master.match_formats FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_read ON reservation.maintenance_blocks FOR SELECT TO pitchgo_booking_owner USING (true);

-- Lock-only rows: SELECT ... FOR UPDATE is allowed, any real UPDATE fails WITH CHECK.
GRANT SELECT, UPDATE(status) ON iam.users TO pitchgo_booking_owner;
GRANT SELECT, UPDATE(name) ON organization.organizations TO pitchgo_booking_owner;
CREATE POLICY booking_owner_read ON iam.users FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON iam.users FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);
CREATE POLICY booking_owner_read ON organization.organizations FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON organization.organizations FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);
-- acquire_session locks the playing area; single_funded_payment, funding_balance and
-- reserve_funded_refund lock joined payment orders and allocations (FOR UPDATE without OF).
GRANT SELECT, UPDATE(ground_id) ON venue.playing_areas TO pitchgo_booking_owner;
GRANT SELECT, UPDATE(status) ON finance.payment_orders TO pitchgo_booking_owner;
GRANT SELECT, UPDATE(amount_minor) ON finance.payment_allocations TO pitchgo_booking_owner;
CREATE POLICY booking_owner_read ON venue.playing_areas FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON venue.playing_areas FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);
CREATE POLICY booking_owner_read ON finance.payment_orders FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON finance.payment_orders FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);
CREATE POLICY booking_owner_read ON finance.payment_allocations FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON finance.payment_allocations FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);

-- Workflow state the gateways create and change.
GRANT SELECT, INSERT ON reservation.quotes,reservation.booking_price_snapshots,reservation.cancellations,
  reservation.reschedules,reservation.booking_status_history,finance.refunds TO pitchgo_booking_owner;
GRANT SELECT, INSERT, UPDATE ON reservation.holds,reservation.bookings,reservation.match_sessions TO pitchgo_booking_owner;
GRANT SELECT, INSERT, UPDATE, DELETE ON reservation.participation_rights,reservation.resource_allocations TO pitchgo_booking_owner;
GRANT SELECT, UPDATE(refunded_minor) ON finance.payments TO pitchgo_booking_owner;
GRANT INSERT ON operations.outbox_events TO pitchgo_booking_owner;
CREATE POLICY booking_owner_rw ON reservation.quotes FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.booking_price_snapshots FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.cancellations FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.reschedules FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.booking_status_history FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.holds FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.bookings FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.match_sessions FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.participation_rights FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON reservation.resource_allocations FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_rw ON finance.refunds FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_read ON finance.payments FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_refund ON finance.payments FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (true);
CREATE POLICY booking_owner_insert ON operations.outbox_events FOR INSERT TO pitchgo_booking_owner WITH CHECK (true);

-- Inner workflow functions: EXECUTE for the owner only (see header).
GRANT EXECUTE ON FUNCTION
  reservation.issue_quote(uuid,uuid,uuid,tstzrange,text,text,text),
  reservation.accept_quote(uuid,uuid,uuid),
  reservation.cancel_paid(uuid,uuid,uuid,uuid),
  reservation.move_booking(uuid,uuid,uuid,tstzrange,text,text),
  reservation.available(uuid,uuid,tstzrange,text,text,text),
  reservation.is_open(uuid,uuid,tstzrange),
  reservation.resource_set(uuid,uuid),
  reservation.lock_inventory(uuid),
  reservation.expire_holds(uuid),
  reservation.release_rights(uuid,uuid),
  reservation.acquire_session(uuid,uuid,uuid,tstzrange,text,text,uuid,text[]),
  reservation.cancellation_terms(uuid,uuid),
  reservation.validate_policy(jsonb),
  reservation.single_funded_payment(uuid,uuid,bigint),
  finance.reserve_refund(uuid,uuid,uuid,bigint),
  venue.resolve_price(uuid,uuid,timestamp with time zone,timestamp with time zone)
TO pitchgo_booking_owner;

CREATE FUNCTION reservation.tx_actor() RETURNS uuid LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE raw text:=current_setting('app.actor_id',true); actor uuid;
BEGIN
 IF raw IS NULL OR raw !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN
   RAISE EXCEPTION 'actor required' USING ERRCODE='42501';
 END IF;
 actor:=raw::uuid;
 IF NOT EXISTS(SELECT 1 FROM iam.users WHERE id=actor AND status='ACTIVE') THEN
   RAISE EXCEPTION 'inactive actor' USING ERRCODE='42501';
 END IF;
 RETURN actor;
END $$;

CREATE FUNCTION reservation.tx_issue_quote(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN RETURN reservation.issue_quote(o,a,reservation.tx_actor(),p,ball,fmt,side_code); END $$;

CREATE FUNCTION reservation.tx_accept_quote(o uuid,q uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor();
BEGIN
 PERFORM reservation.validate_policy(cancellation_policy) FROM reservation.quotes WHERE organization_id=o AND id=q AND user_id=actor;
 IF NOT FOUND THEN RAISE EXCEPTION 'quote not owned' USING ERRCODE='42501'; END IF;
 RETURN reservation.accept_quote(o,q,actor);
END $$;

CREATE FUNCTION reservation.tx_cancel_paid(o uuid,b uuid,reason uuid) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor();
BEGIN
 PERFORM 1 FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=actor;
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 RETURN reservation.cancel_paid(o,b,actor,reason);
END $$;

CREATE FUNCTION reservation.tx_move_booking(o uuid,b uuid,a uuid,p tstzrange,ball text,fmt text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM 1 FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=reservation.tx_actor();
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 RETURN reservation.move_booking(o,b,a,p,ball,fmt);
END $$;

-- Payment-provider webhook inbox (plan §5a). Stores ids and a payload hash, never the payload.
CREATE TABLE finance.provider_webhook_inbox (
  provider text NOT NULL CHECK (provider IN ('razorpay','cashfree','simulated')),
  provider_event_id text NOT NULL CHECK (length(provider_event_id) BETWEEN 1 AND 128),
  event_type text NOT NULL CHECK (event_type ~ '^[a-z_.]{1,64}$'),
  payload_sha256 text NOT NULL CHECK (payload_sha256 ~ '^[0-9a-f]{64}$'),
  received_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  processed_at timestamptz,
  status text NOT NULL DEFAULT 'RECEIVED' CHECK (status IN ('RECEIVED','PROCESSED','IGNORED','FAILED')),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  PRIMARY KEY (provider, provider_event_id)
);
ALTER TABLE finance.provider_webhook_inbox ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.provider_webhook_inbox FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.provider_webhook_inbox FROM PUBLIC, pitchgo_app;
GRANT SELECT, INSERT, UPDATE ON finance.provider_webhook_inbox TO pitchgo_booking_owner;
CREATE POLICY booking_owner_rw ON finance.provider_webhook_inbox FOR ALL TO pitchgo_booking_owner USING (true) WITH CHECK (true);

CREATE FUNCTION finance.tx_inbox_receive(p_provider text,p_event_id text,p_event_type text,p_payload_sha256 text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO finance.provider_webhook_inbox(provider,provider_event_id,event_type,payload_sha256)
 VALUES(p_provider,p_event_id,p_event_type,p_payload_sha256)
 ON CONFLICT (provider,provider_event_id) DO NOTHING;
 RETURN FOUND;
END $$;

ALTER FUNCTION reservation.tx_actor() OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_issue_quote(uuid,uuid,tstzrange,text,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_accept_quote(uuid,uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_cancel_paid(uuid,uuid,uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_move_booking(uuid,uuid,uuid,tstzrange,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_inbox_receive(text,text,text,text) OWNER TO pitchgo_booking_owner;

REVOKE ALL ON FUNCTION reservation.tx_actor(),
  reservation.tx_issue_quote(uuid,uuid,tstzrange,text,text,text),reservation.tx_accept_quote(uuid,uuid),
  reservation.tx_cancel_paid(uuid,uuid,uuid),reservation.tx_move_booking(uuid,uuid,uuid,tstzrange,text,text),
  finance.tx_inbox_receive(text,text,text,text)
FROM PUBLIC;
GRANT USAGE ON SCHEMA reservation, finance TO pitchgo_app;
GRANT EXECUTE ON FUNCTION
  reservation.tx_issue_quote(uuid,uuid,tstzrange,text,text,text),reservation.tx_accept_quote(uuid,uuid),
  reservation.tx_cancel_paid(uuid,uuid,uuid),reservation.tx_move_booking(uuid,uuid,uuid,tstzrange,text,text),
  finance.tx_inbox_receive(text,text,text,text)
TO pitchgo_app;
