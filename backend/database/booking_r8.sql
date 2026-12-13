-- Internal multi-capture refund reservation; no public execution grants.
CREATE FUNCTION reservation.reserve_funded_refund(o uuid,b uuid,amount bigint,expected bigint) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE item record; remaining bigint:=amount; portion bigint; rid uuid;
BEGIN
 IF amount IS NULL OR expected IS NULL OR amount<=0 OR amount>expected THEN RAISE EXCEPTION 'invalid refund amount'; END IF;
 IF reservation.funding_balance(o,b)<>expected THEN RAISE EXCEPTION 'funding mismatch'; END IF;
 FOR item IN SELECT p.id,p.captured_minor-p.refunded_minor AS available FROM finance.payment_orders q
 JOIN finance.payment_allocations a ON a.organization_id=q.organization_id AND a.order_id=q.id
 JOIN finance.payments p ON p.organization_id=a.organization_id AND p.id=a.payment_id
 WHERE q.organization_id=o AND q.booking_id=b AND q.status='CAPTURED' ORDER BY p.id FOR UPDATE OF p
 LOOP
  EXIT WHEN remaining=0;
  portion:=least(remaining,item.available);
  IF portion>0 THEN
   rid:=gen_random_uuid();
   PERFORM finance.reserve_refund(o,rid,item.id,portion);
   INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
   VALUES(gen_random_uuid(),'BOOKING_REFUND_RESERVED',rid,jsonb_build_object('organization_id',o,'booking_id',b,'payment_id',item.id,'refund_minor',portion),clock_timestamp());
   remaining:=remaining-portion;
  END IF;
 END LOOP;
 IF remaining<>0 THEN RAISE EXCEPTION 'insufficient refundable balance'; END IF;
END $$;
REVOKE ALL ON FUNCTION reservation.reserve_funded_refund(uuid,uuid,bigint,bigint) FROM PUBLIC,pitchgo_app,pitchgo_booking_executor;
