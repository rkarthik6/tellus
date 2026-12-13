-- R11 (plan §5b/P2): provider refund delivery for refunds the booking workflow already reserved.
--
-- Source of truth: every reservation.cancel_paid / move_booking / reserve_funded_refund refund
-- writes finance.refunds (id = event aggregate_id) and, in the same transaction, an
-- operations.outbox_events row (BOOKING_CANCELLED, RESCHEDULE_REFUND_RESERVED or
-- BOOKING_REFUND_RESERVED) carrying payment_id and refund_minor. The refund worker turns each
-- such event into exactly one provider refund.
--
-- "Delivered" means a finance.refund_events row exists for the refund. The outbox's own
-- published_at is left alone so other consumers (notifications) can still use it.
--
--  * finance.tx_refund_next() -> one pending refund, row-locked (FOR UPDATE SKIP LOCKED) for the
--    caller's transaction. Refunds that need no provider call are settled inline and skipped:
--    simulated payments (status SIMULATED) and payments with no provider capture (SKIPPED).
--  * finance.tx_refund_done(event, provider_refund_id, status) records the provider's refund
--    (status PENDING or PROCESSED, as Razorpay reports it).
--  * finance.tx_refund_abandon(event, reason) records a refund the provider refused permanently
--    (status MANUAL_REVIEW) so it stops retrying and someone can act on it.
--
-- No actor: this is a system worker. pitchgo_app may call the three functions; amounts and
-- payment ids always come from the database, never from the caller. Accepted risk: a
-- compromised API process could mark a refund delivered without sending it; every such row is
-- visible in finance.refund_events.

GRANT SELECT, UPDATE(published_at) ON operations.outbox_events TO pitchgo_booking_owner;
CREATE POLICY booking_owner_read ON operations.outbox_events FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_lock ON operations.outbox_events FOR UPDATE TO pitchgo_booking_owner USING (true) WITH CHECK (false);
GRANT SELECT, INSERT ON finance.refund_events TO pitchgo_booking_owner;
CREATE POLICY booking_owner_read ON finance.refund_events FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_insert ON finance.refund_events FOR INSERT TO pitchgo_booking_owner WITH CHECK (true);

CREATE INDEX ix_refund_events_refund ON finance.refund_events(organization_id, refund_id);
CREATE INDEX ix_outbox_events_refunds ON operations.outbox_events(created_at)
  WHERE event_type IN ('BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED');

CREATE FUNCTION finance.tx_refund_event(e uuid) RETURNS operations.outbox_events
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE ev operations.outbox_events%ROWTYPE;
BEGIN
 SELECT * INTO ev FROM operations.outbox_events WHERE id=e
   AND event_type IN ('BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED') FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'refund event not found' USING ERRCODE='P0002'; END IF;
 IF EXISTS(SELECT 1 FROM finance.refund_events WHERE organization_id=(ev.payload->>'organization_id')::uuid AND refund_id=ev.aggregate_id) THEN
   RAISE EXCEPTION 'refund already delivered' USING ERRCODE='55000';
 END IF;
 RETURN ev;
END $$;

CREATE FUNCTION finance.tx_refund_record(ev operations.outbox_events,p_provider_event_id text,p_status text) RETURNS void
LANGUAGE sql SET search_path=pg_catalog AS $$
 INSERT INTO finance.refund_events(id,organization_id,refund_id,provider_event_id,status,occurred_at)
 VALUES(gen_random_uuid(),(ev.payload->>'organization_id')::uuid,ev.aggregate_id,p_provider_event_id,p_status,clock_timestamp());
$$;

CREATE FUNCTION finance.tx_refund_next()
RETURNS TABLE(event_id uuid,organization_id uuid,refund_id uuid,provider text,provider_payment_id text,amount_minor bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ev operations.outbox_events%ROWTYPE; o uuid; amount bigint; pid text;
BEGIN
 LOOP
  SELECT * INTO ev FROM operations.outbox_events e
   WHERE e.event_type IN ('BOOKING_CANCELLED','RESCHEDULE_REFUND_RESERVED','BOOKING_REFUND_RESERVED')
     AND (e.payload->>'refund_minor')::bigint > 0
     AND NOT EXISTS(SELECT 1 FROM finance.refund_events r
                    WHERE r.organization_id=(e.payload->>'organization_id')::uuid AND r.refund_id=e.aggregate_id)
   ORDER BY e.created_at, e.id
   FOR UPDATE SKIP LOCKED LIMIT 1;
  IF NOT FOUND THEN RETURN; END IF;
  o:=(ev.payload->>'organization_id')::uuid;
  -- The reserved refund is authoritative for the amount; the event payload must agree with it.
  SELECT f.amount_minor INTO amount FROM finance.refunds f
   WHERE f.organization_id=o AND f.id=ev.aggregate_id AND f.payment_id=(ev.payload->>'payment_id')::uuid;
  IF NOT FOUND OR amount<>(ev.payload->>'refund_minor')::bigint THEN
    PERFORM finance.tx_refund_record(ev,'manual_'||ev.id,'MANUAL_REVIEW');
    CONTINUE;
  END IF;
  SELECT a.provider_payment_id INTO pid FROM finance.payment_allocations al
   JOIN finance.payment_attempts a ON a.organization_id=al.organization_id AND a.order_id=al.order_id AND a.status='CAPTURED'
   WHERE al.organization_id=o AND al.payment_id=(ev.payload->>'payment_id')::uuid;
  IF pid IS NULL THEN
    PERFORM finance.tx_refund_record(ev,'skip_'||ev.id,'SKIPPED');          -- no provider capture (fixtures, legacy)
  ELSIF finance.tx_provider_id_ok('simulated','payment',pid) THEN
    PERFORM finance.tx_refund_record(ev,'simrfnd_'||ev.id,'SIMULATED');     -- demo simulator: nothing to send
  ELSIF finance.tx_provider_id_ok('razorpay','payment',pid) THEN
    event_id:=ev.id; organization_id:=o; refund_id:=ev.aggregate_id;
    provider:='razorpay'; provider_payment_id:=pid; amount_minor:=amount;
    RETURN NEXT; RETURN;
  ELSE
    PERFORM finance.tx_refund_record(ev,'manual_'||ev.id,'MANUAL_REVIEW');
  END IF;
 END LOOP;
END $$;

CREATE FUNCTION finance.tx_refund_done(e uuid,p_provider_refund_id text,p_status text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ev operations.outbox_events%ROWTYPE;
BEGIN
 IF p_provider_refund_id IS NULL OR p_provider_refund_id !~ '^rfnd_[A-Za-z0-9]{8,40}$' THEN
   RAISE EXCEPTION 'invalid provider refund id' USING ERRCODE='22023';
 END IF;
 IF p_status NOT IN ('PENDING','PROCESSED') THEN RAISE EXCEPTION 'invalid refund status' USING ERRCODE='22023'; END IF;
 ev:=finance.tx_refund_event(e);
 PERFORM finance.tx_refund_record(ev,p_provider_refund_id,p_status);
END $$;

CREATE FUNCTION finance.tx_refund_abandon(e uuid,reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ev operations.outbox_events%ROWTYPE;
BEGIN
 ev:=finance.tx_refund_event(e);
 PERFORM finance.tx_refund_record(ev,'manual_'||ev.id,'MANUAL_REVIEW');
 INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
 VALUES(gen_random_uuid(),'REFUND_MANUAL_REVIEW',ev.aggregate_id,
        jsonb_build_object('organization_id',ev.payload->>'organization_id','event_id',ev.id,'reason',left(coalesce(reason,''),200)),
        clock_timestamp());
END $$;

ALTER FUNCTION finance.tx_refund_event(uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_refund_record(operations.outbox_events,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_refund_next() OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_refund_done(uuid,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_refund_abandon(uuid,text) OWNER TO pitchgo_booking_owner;
REVOKE ALL ON FUNCTION finance.tx_refund_event(uuid),finance.tx_refund_record(operations.outbox_events,text,text),
  finance.tx_refund_next(),finance.tx_refund_done(uuid,text,text),finance.tx_refund_abandon(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION finance.tx_refund_next(),finance.tx_refund_done(uuid,text,text),finance.tx_refund_abandon(uuid,text)
TO pitchgo_app;
