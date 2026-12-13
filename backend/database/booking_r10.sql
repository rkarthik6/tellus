-- R10 (P1a, plan §5a): payment-order and capture gateways for the customer API.
--
-- Same security model as r9: SECURITY DEFINER functions owned by pitchgo_booking_owner,
-- actor taken from app.actor_id (reservation.tx_actor), EXECUTE granted to pitchgo_app only.
--
--  * finance.tx_create_payment_order(o, booking, provider, provider_order_id) -> order uuid
--      Records the provider order for a PENDING_PAYMENT booking owned by the actor. The amount
--      is the quote total, never a caller value. One open order per booking: repeating the call
--      with the same provider_order_id returns the same order; a different id is refused.
--  * finance.tx_record_capture(o, order, provider, provider_payment_id, amount_minor) -> text
--      Records a captured provider payment (payments + payment_attempts + payment_allocations,
--      order CREATED -> CAPTURED) and then calls reservation.confirm_capture. Returns its result:
--      'CONFIRMED', 'RECONCILIATION_REQUIRED' (hold expired: caller refunds) or
--      'ALREADY_CANCELLED'; or 'DUPLICATE_PAYMENT' when the order was already captured by a
--      different payment (caller refunds that payment). Replaying the same provider_payment_id
--      is idempotent. The caller must verify the payment with the provider first (signature and
--      server-side fetch); this function trusts provider_payment_id and amount_minor.
--  * provider is 'razorpay' or 'simulated' (demo simulator). Ids are checked against the
--    provider's format so a simulated id can never pass as a Razorpay one.
--
-- payment_orders stays lock-only for the owner except one narrow transition: an extra UPDATE
-- policy allows CREATED -> CAPTURED and nothing else.

GRANT SELECT, INSERT ON finance.payments, finance.payment_attempts, finance.payment_allocations TO pitchgo_booking_owner;
GRANT INSERT ON finance.payment_orders TO pitchgo_booking_owner;
CREATE POLICY booking_owner_insert ON finance.payments FOR INSERT TO pitchgo_booking_owner WITH CHECK (true);
CREATE POLICY booking_owner_read ON finance.payment_attempts FOR SELECT TO pitchgo_booking_owner USING (true);
CREATE POLICY booking_owner_insert ON finance.payment_attempts FOR INSERT TO pitchgo_booking_owner WITH CHECK (true);
CREATE POLICY booking_owner_insert ON finance.payment_allocations FOR INSERT TO pitchgo_booking_owner WITH CHECK (true);
CREATE POLICY booking_owner_insert ON finance.payment_orders FOR INSERT TO pitchgo_booking_owner WITH CHECK (status='CREATED');
CREATE POLICY booking_owner_capture ON finance.payment_orders FOR UPDATE TO pitchgo_booking_owner
  USING (status='CREATED') WITH CHECK (status='CAPTURED');
GRANT EXECUTE ON FUNCTION reservation.confirm_capture(uuid,uuid,uuid,uuid) TO pitchgo_booking_owner;

CREATE FUNCTION finance.tx_provider_id_ok(p_provider text,kind text,id text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE
  WHEN p_provider='razorpay' AND kind='order' THEN id ~ '^order_[A-Za-z0-9]{8,40}$'
  WHEN p_provider='razorpay' AND kind='payment' THEN id ~ '^pay_[A-Za-z0-9]{8,40}$'
  WHEN p_provider='simulated' AND kind='order' THEN id ~ '^simorder_[A-Za-z0-9_-]{8,64}$'
  WHEN p_provider='simulated' AND kind='payment' THEN id ~ '^simpay_[A-Za-z0-9_-]{8,64}$'
  ELSE false END
$$;

CREATE FUNCTION finance.tx_create_payment_order(o uuid,b uuid,p_provider text,p_provider_order_id text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor(); k reservation.bookings%ROWTYPE; total bigint; existing finance.payment_orders%ROWTYPE; id_out uuid;
BEGIN
 IF NOT finance.tx_provider_id_ok(p_provider,'order',p_provider_order_id) THEN
   RAISE EXCEPTION 'invalid provider order id' USING ERRCODE='22023';
 END IF;
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO k FROM reservation.bookings WHERE organization_id=o AND id=b AND user_id=actor FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 IF k.status<>'PENDING_PAYMENT' THEN RAISE EXCEPTION 'booking not payable' USING ERRCODE='55000'; END IF;
 SELECT * INTO existing FROM finance.payment_orders WHERE organization_id=o AND booking_id=b AND status IN ('CREATED','CAPTURED') FOR UPDATE;
 IF FOUND THEN
   IF existing.status='CREATED' AND existing.provider_order_id=p_provider_order_id THEN RETURN existing.id; END IF;
   RAISE EXCEPTION 'booking already has a payment order' USING ERRCODE='55000';
 END IF;
 SELECT total_minor INTO STRICT total FROM reservation.quotes WHERE organization_id=o AND id=k.quote_id;
 id_out:=gen_random_uuid();
 INSERT INTO finance.payment_orders(id,organization_id,booking_id,amount_minor,provider_order_id,status)
 VALUES(id_out,o,b,total,p_provider_order_id,'CREATED');
 RETURN id_out;
END $$;

CREATE FUNCTION finance.tx_record_capture(o uuid,order_id_arg uuid,p_provider text,p_provider_payment_id text,p_amount_minor bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor(); po finance.payment_orders%ROWTYPE; prior finance.payment_attempts%ROWTYPE; b uuid; pay uuid;
BEGIN
 IF NOT finance.tx_provider_id_ok(p_provider,'payment',p_provider_payment_id) THEN
   RAISE EXCEPTION 'invalid provider payment id' USING ERRCODE='22023';
 END IF;
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO po FROM finance.payment_orders WHERE organization_id=o AND id=order_id_arg FOR UPDATE;
 IF NOT FOUND OR NOT finance.tx_provider_id_ok(p_provider,'order',po.provider_order_id) THEN
   RAISE EXCEPTION 'payment order not found' USING ERRCODE='42501';
 END IF;
 SELECT id INTO b FROM reservation.bookings WHERE organization_id=o AND id=po.booking_id AND user_id=actor;
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 IF p_amount_minor IS DISTINCT FROM po.amount_minor THEN RAISE EXCEPTION 'amount mismatch' USING ERRCODE='22023'; END IF;

 SELECT * INTO prior FROM finance.payment_attempts WHERE provider_payment_id=p_provider_payment_id;
 IF FOUND THEN
   IF prior.organization_id<>o OR prior.order_id<>order_id_arg THEN
     RAISE EXCEPTION 'provider payment id belongs to another order' USING ERRCODE='42501';
   END IF;
   IF prior.status='DUPLICATE' THEN RETURN 'DUPLICATE_PAYMENT'; END IF;
   SELECT payment_id INTO STRICT pay FROM finance.payment_allocations WHERE organization_id=o AND order_id=order_id_arg;
   RETURN reservation.confirm_capture(o,b,pay,order_id_arg);
 END IF;

 IF po.status<>'CREATED' THEN
   INSERT INTO finance.payment_attempts(id,organization_id,order_id,provider_payment_id,status,amount_minor)
   VALUES(gen_random_uuid(),o,order_id_arg,p_provider_payment_id,'DUPLICATE',p_amount_minor);
   RETURN 'DUPLICATE_PAYMENT';
 END IF;

 pay:=gen_random_uuid();
 INSERT INTO finance.payments(organization_id,id,captured_minor,refunded_minor,currency) VALUES(o,pay,p_amount_minor,0,'INR');
 INSERT INTO finance.payment_attempts(id,organization_id,order_id,provider_payment_id,status,amount_minor)
 VALUES(gen_random_uuid(),o,order_id_arg,p_provider_payment_id,'CAPTURED',p_amount_minor);
 INSERT INTO finance.payment_allocations(id,organization_id,payment_id,order_id,amount_minor)
 VALUES(gen_random_uuid(),o,pay,order_id_arg,p_amount_minor);
 UPDATE finance.payment_orders SET status='CAPTURED' WHERE organization_id=o AND id=order_id_arg;
 RETURN reservation.confirm_capture(o,b,pay,order_id_arg);
END $$;

ALTER FUNCTION finance.tx_provider_id_ok(text,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_create_payment_order(uuid,uuid,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION finance.tx_record_capture(uuid,uuid,text,text,bigint) OWNER TO pitchgo_booking_owner;
REVOKE ALL ON FUNCTION finance.tx_provider_id_ok(text,text,text),
  finance.tx_create_payment_order(uuid,uuid,text,text),
  finance.tx_record_capture(uuid,uuid,text,text,bigint)
FROM PUBLIC;
GRANT EXECUTE ON FUNCTION finance.tx_create_payment_order(uuid,uuid,text,text),
  finance.tx_record_capture(uuid,uuid,text,text,bigint)
TO pitchgo_app;
