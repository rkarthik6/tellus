-- Development accounting. No provider calls, payouts or production grants.
CREATE TABLE finance.ledger_periods (
    organization_id uuid NOT NULL REFERENCES organization.organizations,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    recognize_on_completion boolean NOT NULL,
    opened_by name NOT NULL DEFAULT session_user,
    opened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    closed_by name,
    closed_at timestamptz,
    PRIMARY KEY (organization_id, starts_on),
    CHECK (starts_on < ends_on),
    CHECK ((closed_by IS NULL) = (closed_at IS NULL)),
    EXCLUDE USING gist (organization_id WITH =, daterange(starts_on, ends_on, '[)') WITH &&)
);
ALTER TABLE finance.ledger_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.ledger_periods FORCE ROW LEVEL SECURITY;

ALTER TABLE finance.journals
    ADD COLUMN ledger_event text,
    ADD COLUMN entry_date date,
    ADD COLUMN source_payment_id uuid,
    ADD COLUMN maker_role name,
    ADD COLUMN checker_role name,
    ADD CONSTRAINT ledger_event_unique UNIQUE (organization_id, ledger_event),
    ADD CONSTRAINT ledger_payment_fk FOREIGN KEY (organization_id, source_payment_id) REFERENCES finance.payments,
    ADD CONSTRAINT ledger_metadata_check CHECK (
        (ledger_event IS NULL AND entry_date IS NULL AND source_payment_id IS NULL AND maker_role IS NULL AND checker_role IS NULL)
        OR (ledger_event IS NOT NULL AND entry_date IS NOT NULL
            AND (checker_role IS NULL OR (maker_role IS NOT NULL AND checker_role <> maker_role)))
    );
CREATE INDEX ledger_report_date ON finance.journals (organization_id, entry_date, id)
    WHERE posted AND ledger_event IS NOT NULL;
CREATE INDEX ledger_payment_events ON finance.journals (organization_id, source_payment_id)
    WHERE posted AND source_payment_id IS NOT NULL;

CREATE FUNCTION finance.ledger_seed_accounts(o uuid) RETURNS void
LANGUAGE sql SET search_path=pg_catalog AS $$
    INSERT INTO finance.accounts (organization_id, id, code, name, account_type)
    SELECT o, gen_random_uuid(), chart.code, chart.label, chart.kind
    FROM (VALUES ('GATEWAY_CLEARING','Gateway clearing','ASSET'),
                 ('BANK','Bank','ASSET'),
                 ('CUSTOMER_ADVANCE','Customer advance','LIABILITY'),
                 ('OWNER_PAYABLE','Owner payable','LIABILITY'),
                 ('REFUND_PAYABLE','Refund payable','LIABILITY'),
                 ('COMMISSION_REVENUE','Commission revenue','REVENUE'),
                 ('GATEWAY_FEE','Gateway fees','EXPENSE'),
                 ('RECONCILIATION_EXPENSE','Reconciliation expense','EXPENSE'),
                 ('RETAINED_EARNINGS','Retained earnings','EQUITY')) AS chart(code,label,kind)
    ON CONFLICT (organization_id,code) DO NOTHING
$$;

CREATE FUNCTION finance.ledger_open_period(o uuid, first_day date, end_day date, recognize boolean) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    PERFORM finance.ledger_seed_accounts(o);
    INSERT INTO finance.ledger_periods (organization_id, starts_on, ends_on, recognize_on_completion)
    VALUES (o, first_day, end_day, recognize);
END $$;

CREATE FUNCTION finance.ledger_close_period(o uuid, first_day date) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    UPDATE finance.ledger_periods SET closed_by=session_user, closed_at=clock_timestamp()
    WHERE organization_id=o AND starts_on=first_day AND closed_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'open ledger period not found' USING ERRCODE='55000'; END IF;
END $$;

CREATE FUNCTION finance.ledger_open_at(o uuid, effective date) RETURNS finance.ledger_periods
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE selected finance.ledger_periods;
BEGIN
    SELECT * INTO selected FROM finance.ledger_periods
    WHERE organization_id=o AND effective >= starts_on AND effective < ends_on AND closed_at IS NULL
    FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ledger period unavailable' USING ERRCODE='55000'; END IF;
    RETURN selected;
END $$;

CREATE FUNCTION finance.ledger_guard_post() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF NEW.posted AND NOT OLD.posted AND NEW.ledger_event IS NOT NULL THEN
        PERFORM finance.ledger_open_at(NEW.organization_id, NEW.entry_date);
        IF NEW.ledger_event LIKE 'manual:%'
           AND (NEW.maker_role IS NULL OR NEW.checker_role IS DISTINCT FROM session_user
                OR NEW.maker_role = NEW.checker_role) THEN
            RAISE EXCEPTION 'independent checker required' USING ERRCODE='42501';
        END IF;
        IF EXISTS (
            SELECT 1 FROM finance.journal_lines l
            WHERE (l.organization_id,l.journal_id)=(NEW.organization_id,NEW.id)
              AND NOT EXISTS (SELECT 1 FROM finance.accounts a WHERE (a.organization_id,a.code)=(l.organization_id,l.account_code))
        ) THEN RAISE EXCEPTION 'unknown tenant ledger account' USING ERRCODE='23503'; END IF;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER ledger_post_guard BEFORE UPDATE ON finance.journals
FOR EACH ROW EXECUTE FUNCTION finance.ledger_guard_post();

CREATE FUNCTION finance.ledger_write(o uuid, event_key text, effective date, lines jsonb,
                                     source_payment uuid, maker name) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE entry uuid; previous finance.journals; existing_lines jsonb;
BEGIN
    IF event_key IS NULL OR btrim(event_key)='' OR effective IS NULL
       OR jsonb_typeof(lines) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'invalid ledger event' USING ERRCODE='22023';
    END IF;
    -- The uniqueness arbiter serializes concurrent retries before any lines are inserted.
    INSERT INTO finance.journals (organization_id,id,ledger_event,entry_date,source_payment_id,maker_role)
    VALUES (o,gen_random_uuid(),event_key,effective,source_payment,maker)
    ON CONFLICT (organization_id,ledger_event) DO NOTHING RETURNING id INTO entry;
    IF entry IS NULL THEN
        SELECT * INTO STRICT previous FROM finance.journals WHERE organization_id=o AND ledger_event=event_key;
        SELECT jsonb_object_agg(account_code,signed_minor) INTO existing_lines FROM finance.journal_lines
        WHERE organization_id=o AND journal_id=previous.id;
        IF (previous.entry_date,previous.source_payment_id,previous.maker_role,existing_lines)
           IS DISTINCT FROM (effective,source_payment,maker,lines) THEN
            RAISE EXCEPTION 'conflicting ledger event replay' USING ERRCODE='22023';
        END IF;
        RETURN previous.id;
    END IF;
    PERFORM finance.ledger_open_at(o,effective);
    IF EXISTS (SELECT 1 FROM jsonb_each(lines) AS l WHERE jsonb_typeof(l.value) <> 'number') THEN
        RAISE EXCEPTION 'ledger amounts must be integer minor units' USING ERRCODE='22023';
    END IF;
    INSERT INTO finance.journal_lines (organization_id,journal_id,id,account_code,signed_minor)
    SELECT o,entry,gen_random_uuid(),l.key,l.value::bigint FROM jsonb_each_text(lines) AS l;
    IF NOT EXISTS (
        SELECT 1 FROM finance.journal_lines WHERE organization_id=o AND journal_id=entry
        GROUP BY journal_id HAVING count(*)>=2 AND sum(signed_minor)=0
    ) THEN RAISE EXCEPTION 'unbalanced ledger entry' USING ERRCODE='22023'; END IF;
    IF maker IS NULL THEN
        UPDATE finance.journals SET posted=true WHERE organization_id=o AND id=entry;
    END IF;
    RETURN entry;
END $$;

CREATE FUNCTION finance.ledger_submit_adjustment(o uuid, request_id uuid, effective date, lines jsonb) RETURNS uuid
LANGUAGE sql SET search_path=pg_catalog AS $$
    SELECT finance.ledger_write(o,'manual:'||request_id,effective,lines,NULL,session_user)
$$;

CREATE FUNCTION finance.ledger_approve_adjustment(o uuid, entry uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    UPDATE finance.journals SET checker_role=session_user, posted=true
    WHERE organization_id=o AND id=entry AND ledger_event LIKE 'manual:%'
      AND NOT posted AND maker_role<>session_user;
    IF NOT FOUND THEN RAISE EXCEPTION 'draft missing or independent checker required' USING ERRCODE='42501'; END IF;
END $$;

CREATE FUNCTION finance.ledger_capture_hook() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM finance.ledger_periods WHERE organization_id=NEW.organization_id) THEN
        IF NEW.amount_minor <= 0 OR NOT EXISTS (
            SELECT 1 FROM finance.payments WHERE organization_id=NEW.organization_id AND id=NEW.payment_id
              AND currency='INR' AND captured_minor=NEW.amount_minor
        ) THEN RAISE EXCEPTION 'capture allocation mismatch' USING ERRCODE='22023'; END IF;
        PERFORM finance.ledger_write(NEW.organization_id,'capture:'||NEW.payment_id,
            (clock_timestamp() AT TIME ZONE 'UTC')::date,
            jsonb_build_object('GATEWAY_CLEARING',NEW.amount_minor,'CUSTOMER_ADVANCE',-NEW.amount_minor),
            NEW.payment_id,NULL);
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER ledger_capture AFTER INSERT ON finance.payment_allocations
FOR EACH ROW EXECUTE FUNCTION finance.ledger_capture_hook();

CREATE FUNCTION finance.ledger_recognize_completion(o uuid, payment uuid, rule uuid, effective date) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE gross bigint; fee bigint; rate integer; lines jsonb; entry uuid;
BEGIN
    SELECT id INTO entry FROM finance.journals WHERE organization_id=o AND ledger_event='completion:'||payment;
    IF FOUND THEN RAISE EXCEPTION 'completion already posted' USING ERRCODE='23505'; END IF;
    IF NOT (finance.ledger_open_at(o,effective)).recognize_on_completion THEN
        RAISE EXCEPTION 'completion recognition disabled' USING ERRCODE='55000';
    END IF;
    SELECT p.captured_minor INTO gross FROM finance.payments p
    JOIN finance.payment_allocations a ON (a.organization_id,a.payment_id)=(p.organization_id,p.id)
    JOIN finance.payment_orders po ON (po.organization_id,po.id)=(a.organization_id,a.order_id)
    JOIN reservation.bookings b ON (b.organization_id,b.id)=(po.organization_id,po.booking_id)
    WHERE p.organization_id=o AND p.id=payment AND p.refunded_minor=0 AND b.status='COMPLETED'
      AND EXISTS (SELECT 1 FROM finance.journals j WHERE j.organization_id=o
                  AND j.ledger_event='capture:'||payment AND j.posted AND j.entry_date<=effective)
    FOR UPDATE OF p;
    IF NOT FOUND THEN RAISE EXCEPTION 'completion requires an eligible captured payment' USING ERRCODE='55000'; END IF;
    SELECT rate_bps INTO rate FROM finance.commission_rules WHERE organization_id=o AND id=rule
      AND effective_at<=effective::timestamp AT TIME ZONE 'UTC'
      AND (expires_at IS NULL OR expires_at>effective::timestamp AT TIME ZONE 'UTC');
    IF NOT FOUND THEN RAISE EXCEPTION 'effective tenant commission rule required' USING ERRCODE='22023'; END IF;
    fee := trunc((gross::numeric * rate + 5000) / 10000)::bigint;
    lines := jsonb_build_object('CUSTOMER_ADVANCE',gross);
    IF fee > 0 THEN lines := lines || jsonb_build_object('COMMISSION_REVENUE',-fee); END IF;
    IF gross > fee THEN lines := lines || jsonb_build_object('OWNER_PAYABLE',fee-gross); END IF;
    RETURN finance.ledger_write(o,'completion:'||payment,effective,lines,payment,NULL);
END $$;

CREATE FUNCTION finance.ledger_refund_hook() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE p finance.payments; amount bigint; prior bigint; fee bigint; recognized boolean; component bigint; lines jsonb;
BEGIN
    IF NEW.status IS DISTINCT FROM 'PROCESSED' THEN RETURN NEW; END IF;
    IF TG_OP='UPDATE' AND OLD.status IS NOT DISTINCT FROM 'PROCESSED' THEN RETURN NEW; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM finance.ledger_periods WHERE organization_id=NEW.organization_id
    ) THEN RETURN NEW; END IF;
    SELECT r.amount_minor INTO STRICT amount FROM finance.refunds r
    WHERE r.organization_id=NEW.organization_id AND r.id=NEW.refund_id;
    SELECT pay.* INTO STRICT p FROM finance.payments pay JOIN finance.refunds r
      ON (pay.organization_id,pay.id)=(r.organization_id,r.payment_id)
    WHERE r.organization_id=NEW.organization_id AND r.id=NEW.refund_id FOR UPDATE OF pay;
    IF NOT EXISTS (SELECT 1 FROM finance.journals WHERE organization_id=NEW.organization_id
                   AND ledger_event='capture:'||p.id AND posted) THEN
        RAISE EXCEPTION 'refund requires a posted capture' USING ERRCODE='55000';
    END IF;
    SELECT coalesce(sum(l.signed_minor),0) INTO prior
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=NEW.organization_id AND j.source_payment_id=p.id AND j.posted
      AND j.ledger_event LIKE 'refund:%' AND l.account_code='GATEWAY_CLEARING';
    prior := -prior;
    IF amount>p.captured_minor-prior THEN RAISE EXCEPTION 'refund exceeds posted capture' USING ERRCODE='22023'; END IF;
    SELECT j.posted, coalesce(-l.signed_minor,0) INTO recognized, fee
    FROM finance.journals j LEFT JOIN finance.journal_lines l ON
         (l.organization_id,l.journal_id,l.account_code)=(j.organization_id,j.id,'COMMISSION_REVENUE')
    WHERE j.organization_id=NEW.organization_id AND j.ledger_event='completion:'||p.id AND j.posted;
    lines := jsonb_build_object('GATEWAY_CLEARING',-amount);
    IF recognized THEN
        component := trunc((prior+amount)::numeric*fee/p.captured_minor)::bigint
                     - trunc(prior::numeric*fee/p.captured_minor)::bigint;
        IF component>0 THEN lines := lines || jsonb_build_object('COMMISSION_REVENUE',component); END IF;
        IF amount>component THEN lines := lines || jsonb_build_object('OWNER_PAYABLE',amount-component); END IF;
    ELSE
        lines := lines || jsonb_build_object('CUSTOMER_ADVANCE',amount);
    END IF;
    PERFORM finance.ledger_write(NEW.organization_id,'refund:'||NEW.refund_id,
        (clock_timestamp() AT TIME ZONE 'UTC')::date,lines,p.id,NULL);
    RETURN NEW;
END $$;
CREATE TRIGGER ledger_refund AFTER INSERT OR UPDATE OF status ON finance.refund_events
FOR EACH ROW EXECUTE FUNCTION finance.ledger_refund_hook()
;

CREATE FUNCTION finance.ledger_general_ledger(o uuid, first_day date, end_day date, account text DEFAULT NULL)
RETURNS TABLE (entry_date date, journal_id uuid, event text, account_code text, signed_minor bigint)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT j.entry_date,j.id,j.ledger_event,l.account_code,l.signed_minor
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=o AND j.posted AND j.ledger_event IS NOT NULL
      AND j.entry_date>=first_day AND j.entry_date<end_day AND (account IS NULL OR l.account_code=account)
    ORDER BY j.entry_date,j.id,l.account_code,l.id
$$;

CREATE FUNCTION finance.ledger_trial_balance(o uuid, first_day date, end_day date)
RETURNS TABLE (account_code text, debit_minor numeric, credit_minor numeric, net_minor numeric)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT g.account_code, sum(greatest(g.signed_minor,0)),sum(greatest(-g.signed_minor::numeric,0)),sum(g.signed_minor)
    FROM finance.ledger_general_ledger(o,first_day,end_day) g GROUP BY g.account_code ORDER BY g.account_code
$$;

CREATE FUNCTION finance.ledger_summary(o uuid, first_day date, end_day date)
RETURNS TABLE (account_type text, net_debit_minor numeric)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT a.account_type,sum(b.net_minor) FROM finance.ledger_trial_balance(o,first_day,end_day) b
    JOIN finance.accounts a ON a.organization_id=o AND a.code=b.account_code
    GROUP BY a.account_type ORDER BY a.account_type
$$;

-- Correction entries remain independent of the original immutable posting.
CREATE FUNCTION finance.ledger_submit_reversal(o uuid, original uuid, effective date) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE lines jsonb;
BEGIN
    SELECT jsonb_object_agg(l.account_code,-l.signed_minor::numeric) INTO lines
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=o AND j.id=original AND j.posted AND j.ledger_event LIKE 'manual:%'
      AND j.ledger_event NOT LIKE 'manual:reversal:%';
    IF lines IS NULL THEN RAISE EXCEPTION 'posted manual entry not found' USING ERRCODE='P0002'; END IF;
    RETURN finance.ledger_write(o,'manual:reversal:'||original,effective,lines,NULL,session_user);
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_ledger_owner') THEN
        CREATE ROLE pitchgo_ledger_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_ledger_owner'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls OR rolinherit))
       OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid
                  WHERE r.rolname='pitchgo_ledger_owner') THEN
        RAISE EXCEPTION 'unsafe ledger gateway role';
    END IF;
END
$$;
GRANT USAGE ON SCHEMA finance TO pitchgo_ledger_owner;
GRANT SELECT ON finance.accounts,finance.refunds TO pitchgo_ledger_owner;
GRANT SELECT,UPDATE (id) ON finance.payments TO pitchgo_ledger_owner;
GRANT SELECT,UPDATE (starts_on) ON finance.ledger_periods TO pitchgo_ledger_owner;
GRANT SELECT,INSERT,UPDATE (posted) ON finance.journals TO pitchgo_ledger_owner;
GRANT SELECT,INSERT ON finance.journal_lines TO pitchgo_ledger_owner;
CREATE POLICY ledger_owner_accounts ON finance.accounts FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_refunds ON finance.refunds FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_payments ON finance.payments FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_lock_payments ON finance.payments FOR UPDATE TO pitchgo_ledger_owner USING (true) WITH CHECK (false);
CREATE POLICY ledger_owner_periods ON finance.ledger_periods FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_lock_periods ON finance.ledger_periods FOR UPDATE TO pitchgo_ledger_owner USING (true) WITH CHECK (false);
CREATE POLICY ledger_owner_journals ON finance.journals TO pitchgo_ledger_owner
    USING (ledger_event IS NOT NULL) WITH CHECK (ledger_event IS NOT NULL);
CREATE POLICY ledger_owner_lines ON finance.journal_lines TO pitchgo_ledger_owner
    USING (EXISTS (SELECT 1 FROM finance.journals j WHERE (j.organization_id,j.id)=(journal_lines.organization_id,journal_lines.journal_id)))
    WITH CHECK (EXISTS (SELECT 1 FROM finance.journals j
                       WHERE (j.organization_id,j.id)=(journal_lines.organization_id,journal_lines.journal_id)));

ALTER FUNCTION finance.ledger_capture_hook() OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_refund_hook() OWNER TO pitchgo_ledger_owner;

DO $$
DECLARE signature regprocedure;
BEGIN
    FOR signature IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='finance' AND p.proname LIKE 'ledger\_%' ESCAPE '\'
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',signature);
    END LOOP;
END
$$;
GRANT EXECUTE ON FUNCTION finance.ledger_write(uuid,text,date,jsonb,uuid,name),
    finance.ledger_open_at(uuid,date) TO pitchgo_ledger_owner;

-- Direct SQL access is tenant-scoped to the authenticated PostgreSQL login.
CREATE TABLE finance.ledger_access (
    organization_id uuid NOT NULL REFERENCES organization.organizations,
    login_role name NOT NULL,
    capability text NOT NULL CHECK (capability IN ('REPORT','MAKE','CHECK')),
    PRIMARY KEY (organization_id, login_role, capability)
);
ALTER TABLE finance.ledger_access ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.ledger_access FORCE ROW LEVEL SECURITY;
GRANT SELECT ON finance.ledger_access TO pitchgo_ledger_owner;
CREATE POLICY ledger_owner_access ON finance.ledger_access FOR SELECT TO pitchgo_ledger_owner USING (true);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_ledger_client') THEN
        CREATE ROLE pitchgo_ledger_client NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_ledger_client'
        AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
        RAISE EXCEPTION 'unsafe ledger client role';
    END IF;
END $$;

CREATE FUNCTION finance.ledger_require(o uuid, action text) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM finance.ledger_access
                   WHERE organization_id=o AND login_role=session_user AND capability=action) THEN
        RAISE EXCEPTION 'tenant ledger permission required' USING ERRCODE='42501';
    END IF;
END $$;
ALTER FUNCTION finance.ledger_require(uuid,text) OWNER TO pitchgo_ledger_owner;
REVOKE ALL ON FUNCTION finance.ledger_require(uuid,text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION finance.ledger_submit_adjustment(o uuid, request_id uuid, effective date, lines jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    PERFORM finance.ledger_require(o,'MAKE');
    RETURN finance.ledger_write(o,'manual:'||request_id,effective,lines,NULL,session_user);
END $$;
CREATE OR REPLACE FUNCTION finance.ledger_approve_adjustment(o uuid, entry uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    PERFORM finance.ledger_require(o,'CHECK');
    UPDATE finance.journals SET checker_role=session_user, posted=true
    WHERE organization_id=o AND id=entry AND ledger_event LIKE 'manual:%' AND NOT posted AND maker_role<>session_user;
    IF NOT FOUND THEN RAISE EXCEPTION 'draft missing or independent checker required' USING ERRCODE='42501'; END IF;
END $$;
CREATE OR REPLACE FUNCTION finance.ledger_submit_reversal(o uuid, original uuid, effective date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE lines jsonb;
BEGIN
    PERFORM finance.ledger_require(o,'MAKE');
    SELECT jsonb_object_agg(l.account_code,-l.signed_minor::numeric) INTO lines
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=o AND j.id=original AND j.posted AND j.ledger_event LIKE 'manual:%'
      AND j.ledger_event NOT LIKE 'manual:reversal:%';
    IF lines IS NULL THEN RAISE EXCEPTION 'posted manual entry not found' USING ERRCODE='P0002'; END IF;
    RETURN finance.ledger_write(o,'manual:reversal:'||original,effective,lines,NULL,session_user);
END $$;
CREATE OR REPLACE FUNCTION finance.ledger_general_ledger(o uuid, first_day date, end_day date, account text DEFAULT NULL)
RETURNS TABLE (entry_date date, journal_id uuid, event text, account_code text, signed_minor bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    PERFORM finance.ledger_require(o,'REPORT');
    IF first_day IS NULL OR end_day IS NULL OR end_day <= first_day THEN
        RAISE EXCEPTION 'invalid reporting dates' USING ERRCODE='22023';
    END IF;
    RETURN QUERY
    SELECT j.entry_date,j.id,j.ledger_event,l.account_code,l.signed_minor
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=o AND j.posted AND j.ledger_event IS NOT NULL
      AND j.entry_date>=first_day AND j.entry_date<end_day AND (account IS NULL OR l.account_code=account)
    ORDER BY j.entry_date,j.id,l.account_code,l.id;
END $$;
ALTER FUNCTION finance.ledger_summary(uuid,date,date) SECURITY DEFINER;
ALTER FUNCTION finance.ledger_summary(uuid,date,date) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_trial_balance(uuid,date,date) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_general_ledger(uuid,date,date,text) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_submit_adjustment(uuid,uuid,date,jsonb) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_approve_adjustment(uuid,uuid) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION finance.ledger_submit_reversal(uuid,uuid,date) OWNER TO pitchgo_ledger_owner;
GRANT UPDATE (checker_role) ON finance.journals TO pitchgo_ledger_owner;
GRANT USAGE ON SCHEMA finance TO pitchgo_ledger_client;
GRANT EXECUTE ON FUNCTION finance.ledger_general_ledger(uuid,date,date,text),
    finance.ledger_trial_balance(uuid,date,date),finance.ledger_summary(uuid,date,date),
    finance.ledger_submit_adjustment(uuid,uuid,date,jsonb),finance.ledger_approve_adjustment(uuid,uuid),
    finance.ledger_submit_reversal(uuid,uuid,date) TO pitchgo_ledger_client;

