-- Isolated development only. Existing duplicates must be reconciled, never deleted automatically.
ALTER TABLE finance.refund_events ADD CONSTRAINT uq_refund_delivery UNIQUE (organization_id,refund_id);
CREATE OR REPLACE FUNCTION finance.tx_refund_status(p_event_id text,p_provider_refund_id text,p_status text,p_amount_minor bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r finance.refund_events%ROWTYPE; expected bigint; outcome text; n integer;
BEGIN
 IF p_provider_refund_id IS NULL OR p_provider_refund_id !~ '^rfnd_[A-Za-z0-9]{8,40}$' THEN
   RAISE EXCEPTION 'invalid provider refund id' USING ERRCODE='22023';
 END IF;
 IF p_status IS NULL OR p_status NOT IN ('PROCESSED','FAILED') THEN RAISE EXCEPTION 'invalid refund status' USING ERRCODE='22023'; END IF;
 IF p_amount_minor IS NULL OR p_amount_minor <= 0 THEN RAISE EXCEPTION 'invalid refund amount' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM finance.provider_webhook_inbox WHERE provider='razorpay' AND provider_event_id=p_event_id AND status='RECEIVED' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'webhook event not received' USING ERRCODE='P0002'; END IF;

 SELECT * INTO r FROM finance.refund_events WHERE provider_event_id=p_provider_refund_id;
 IF NOT FOUND THEN
   outcome:='UNKNOWN_REFUND';
 ELSE
   SELECT amount_minor INTO STRICT expected FROM finance.refunds WHERE organization_id=r.organization_id AND id=r.refund_id;
   IF p_amount_minor IS DISTINCT FROM expected THEN
     outcome:='AMOUNT_MISMATCH';
     INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
     VALUES(gen_random_uuid(),'REFUND_MANUAL_REVIEW',r.refund_id,
            jsonb_build_object('organization_id',r.organization_id,'provider_refund_id',p_provider_refund_id,
                               'reason','webhook amount '||p_amount_minor||' differs from '||expected),clock_timestamp());
   ELSIF r.status=p_status THEN
     outcome:='UNCHANGED';
   ELSIF r.status<>'PENDING' THEN
     outcome:='ALREADY_FINAL';            -- e.g. a late refund.failed after processed: keep the first final state
   ELSE
     -- Guarded update: a concurrent webhook for the same refund may have finalised it first.
     UPDATE finance.refund_events SET status=p_status WHERE organization_id=r.organization_id AND id=r.id AND status='PENDING';
     GET DIAGNOSTICS n = ROW_COUNT;
     outcome:=CASE WHEN n=1 THEN p_status ELSE 'ALREADY_FINAL' END;
     IF n=1 AND p_status='FAILED' THEN
       INSERT INTO operations.outbox_events(id,event_type,aggregate_id,payload,created_at)
       VALUES(gen_random_uuid(),'REFUND_MANUAL_REVIEW',r.refund_id,
              jsonb_build_object('organization_id',r.organization_id,'provider_refund_id',p_provider_refund_id,
                                 'reason','provider reported refund failed'),clock_timestamp());
     END IF;
   END IF;
 END IF;
 UPDATE finance.provider_webhook_inbox
    SET status=CASE WHEN outcome IN ('PROCESSED','FAILED') THEN 'PROCESSED' ELSE 'IGNORED' END,
        processed_at=clock_timestamp(), attempts=attempts+1
  WHERE provider='razorpay' AND provider_event_id=p_event_id;
 RETURN outcome;
END $$;

