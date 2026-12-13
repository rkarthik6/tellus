-- 0020: release an unpaid hold after a failed payment (Checkpoint 5 defect: in database mode a
-- failed simulated payment kept the slot blocked until the 10-minute hold expired).
--
-- reservation.tx_release_hold(b): the actor's own PENDING_PAYMENT booking with an ACTIVE hold
-- becomes hold CANCELLED + booking EXPIRED, and its participation rights are released (the same
-- release expire_holds performs). Both transitions are already allowed by guard_hold_status and
-- guard_booking_status. A payment arriving after release is refused by
-- finance.tx_create_payment_order (55000 'booking not payable'); confirm_paid maps that to
-- HoldNotPayable and the provider path refunds it. The CREATED-order check below is defensive:
-- today Razorpay orders are only persisted at capture time, so it does not fire yet.
-- Idempotent: a booking already released returns false.
--
-- reservation.tx_my_bookings is replaced (same signature) to report PAYMENT_FAILED for a
-- released hold, matching the in-memory simulator's status.
--
-- reservation.tx_quote is replaced (same signature) to sweep lapsed holds first (Checkpoint 5
-- defect: issue_quote does not call expire_holds, so a lapsed hold kept its participation
-- rights; availability, which ignores lapsed holds, showed the side free while quoting it
-- failed with 409 until some later accept/capture/move swept that organization).

CREATE FUNCTION reservation.tx_release_hold(b uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid:=reservation.tx_actor(); o uuid; k reservation.bookings%ROWTYPE; h reservation.holds%ROWTYPE;
BEGIN
 SELECT organization_id INTO o FROM reservation.bookings WHERE id=b AND user_id=actor;
 IF o IS NULL THEN RAISE EXCEPTION 'booking not owned' USING ERRCODE='42501'; END IF;
 PERFORM reservation.lock_inventory(o);
 SELECT * INTO STRICT k FROM reservation.bookings WHERE organization_id=o AND id=b FOR UPDATE;
 SELECT * INTO STRICT h FROM reservation.holds WHERE organization_id=o AND quote_id=k.quote_id FOR UPDATE;
 IF k.status='EXPIRED' AND h.status='CANCELLED' THEN RETURN false; END IF;
 IF k.status<>'PENDING_PAYMENT' OR h.status<>'ACTIVE' THEN RAISE EXCEPTION 'hold not active' USING ERRCODE='55000'; END IF;
 IF EXISTS(SELECT 1 FROM finance.payment_orders WHERE organization_id=o AND booking_id=b AND status='CREATED') THEN
   RAISE EXCEPTION 'payment in progress' USING ERRCODE='55000';
 END IF;
 UPDATE reservation.holds SET status='CANCELLED' WHERE organization_id=o AND id=h.id;
 UPDATE reservation.bookings SET status='EXPIRED' WHERE organization_id=o AND id=b;
 PERFORM reservation.release_rights(o,b);
 RETURN true;
END $$;

CREATE OR REPLACE FUNCTION reservation.tx_my_bookings(p_booking uuid DEFAULT NULL)
RETURNS TABLE(booking_id uuid, organization_id uuid, area_id uuid, quote_id uuid, period tstzrange,
  side text, ball_type text, match_format text, team_name text, status text, hold_expires timestamptz,
  total_minor bigint, revision integer, paid_minor bigint, payment_ids text[], refund_minor bigint,
  created_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT k.id, k.organization_id, s.area_id, k.quote_id, s.period, q.side, s.ball_type, s.match_format, t.team_name,
        CASE WHEN k.status='EXPIRED' AND h.status='CANCELLED' THEN 'PAYMENT_FAILED'
             WHEN k.status='PENDING_PAYMENT' AND (h.status<>'ACTIVE' OR h.expires_at<=clock_timestamp()) THEN 'EXPIRED'
             ELSE k.status END,
        h.expires_at, k.total_minor,
        (SELECT max(v.version) FROM reservation.booking_price_snapshots v WHERE v.organization_id=k.organization_id AND v.booking_id=k.id)
          - 1 + (k.status='CANCELLED')::integer,
        (SELECT sum(pa.amount_minor) FROM finance.payment_orders po JOIN finance.payment_allocations pa
           ON pa.organization_id=po.organization_id AND pa.order_id=po.id
         WHERE po.organization_id=k.organization_id AND po.booking_id=k.id AND po.status='CAPTURED')::bigint,
        (SELECT array_agg(pt.provider_payment_id) FROM finance.payment_orders po JOIN finance.payment_attempts pt
           ON pt.organization_id=po.organization_id AND pt.order_id=po.id
         WHERE po.organization_id=k.organization_id AND po.booking_id=k.id AND pt.status='CAPTURED'),
        (SELECT c.refund_minor FROM reservation.cancellations c WHERE c.organization_id=k.organization_id AND c.booking_id=k.id),
        k.created_at
 FROM reservation.bookings k
 JOIN reservation.match_sessions s ON s.organization_id=k.organization_id AND s.id=k.session_id
 JOIN reservation.quotes q ON q.organization_id=k.organization_id AND q.id=k.quote_id
 LEFT JOIN reservation.holds h ON h.organization_id=k.organization_id AND h.quote_id=k.quote_id
 LEFT JOIN reservation.quote_teams t ON t.organization_id=k.organization_id AND t.quote_id=k.quote_id
 WHERE k.user_id=reservation.tx_actor() AND (p_booking IS NULL OR k.id=p_booking)
 ORDER BY lower(s.period) DESC, k.created_at DESC
 LIMIT 500
$$;

CREATE OR REPLACE FUNCTION reservation.tx_quote(o uuid,a uuid,p tstzrange,ball text,fmt text,side_code text,team text,
  OUT o_quote uuid, OUT o_total bigint, OUT o_expires timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF team IS NULL OR length(btrim(team)) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'invalid team name' USING ERRCODE='22023'; END IF;
 PERFORM reservation.expire_holds(o);
 o_quote:=reservation.issue_quote(o,a,reservation.tx_actor(),p,ball,fmt,side_code);
 INSERT INTO reservation.quote_teams(organization_id,quote_id,team_name) VALUES(o,o_quote,btrim(team));
 SELECT total_minor,expires_at INTO STRICT o_total,o_expires FROM reservation.quotes WHERE organization_id=o AND id=o_quote;
END $$;

ALTER FUNCTION reservation.tx_quote(uuid,uuid,tstzrange,text,text,text,text) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_release_hold(uuid) OWNER TO pitchgo_booking_owner;
ALTER FUNCTION reservation.tx_my_bookings(uuid) OWNER TO pitchgo_booking_owner;
REVOKE ALL ON FUNCTION reservation.tx_release_hold(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION reservation.tx_release_hold(uuid) TO pitchgo_app;
