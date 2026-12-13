-- Internal funding audit primitive. No customer-facing grants.
CREATE FUNCTION reservation.funding_balance(o uuid,b uuid) RETURNS numeric
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE row_data record; total numeric:=0;
BEGIN
 PERFORM reservation.lock_inventory(o);
 PERFORM 1 FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'booking missing'; END IF;
 FOR row_data IN SELECT p.id,p.captured_minor,p.refunded_minor,a.amount_minor AS allocated,q.amount_minor AS ordered
 FROM finance.payment_orders q JOIN finance.payment_allocations a ON a.organization_id=q.organization_id AND a.order_id=q.id
 JOIN finance.payments p ON p.organization_id=a.organization_id AND p.id=a.payment_id
 WHERE q.organization_id=o AND q.booking_id=b AND q.status='CAPTURED' ORDER BY p.id FOR UPDATE OF p
 LOOP
 IF row_data.captured_minor<>row_data.allocated OR row_data.allocated<>row_data.ordered THEN RAISE EXCEPTION 'funding mismatch'; END IF;
 total:=total+row_data.captured_minor-row_data.refunded_minor;
 END LOOP;
 IF EXISTS(SELECT 1 FROM finance.payment_orders q WHERE q.organization_id=o AND q.booking_id=b AND q.status='CAPTURED' AND NOT EXISTS(SELECT 1 FROM finance.payment_allocations a WHERE a.organization_id=o AND a.order_id=q.id)) THEN RAISE EXCEPTION 'unallocated capture'; END IF;
 RETURN total;
END $$;
REVOKE ALL ON FUNCTION reservation.funding_balance(uuid,uuid) FROM PUBLIC,pitchgo_app,pitchgo_booking_executor;
