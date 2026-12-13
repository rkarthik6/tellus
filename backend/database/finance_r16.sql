-- Finance Increment 4: commission, GST, invoices and notes (migration 0032_finance_tax_invoice).
-- Development and isolated testing only:
--  * No commission rate, GST rate or withholding rate is seeded. Every rate is configuration
--    proposed by one login and approved by another.
--  * Engines are off until a DBA records an approval reference in finance.policy_switches.
--  * Statutory invoicing and e-invoicing cannot be switched on: CHECK constraints lock them off
--    until a reviewed migration lifts them. Every document produced here is a SPECIMEN.
--  * All amounts are integer paise. Divisions use exact numeric and round half up.
-- Also corrects two Checkpoint 3 ledger defects (section 9): entry dates now use India time, and
-- refund postings are idempotent.

-- 1. Roles.
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_tax_owner') THEN
  CREATE ROLE pitchgo_tax_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_finance_config') THEN
  CREATE ROLE pitchgo_finance_config NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
 END IF;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN ('pitchgo_tax_owner','pitchgo_finance_config')
            AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
  RAISE EXCEPTION 'unsafe finance tax role';
 END IF;
END $$;

-- 2. Policy switches. Off by default; statutory issuance and e-invoicing cannot be enabled.
CREATE TABLE finance.policy_switches (
  code text PRIMARY KEY CHECK (code IN ('COMMISSION_ENGINE','GST_ENGINE','TCS_COLLECTION','TDS_DEDUCTION','STATUTORY_INVOICING','E_INVOICING')),
  enabled boolean NOT NULL DEFAULT false,
  approval_reference text,
  changed_by name NOT NULL DEFAULT session_user,
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (NOT enabled OR length(btrim(COALESCE(approval_reference, ''))) > 0),
  CONSTRAINT statutory_issuance_locked CHECK (NOT (enabled AND code IN ('STATUTORY_INVOICING','E_INVOICING')))
);
INSERT INTO finance.policy_switches(code) VALUES
 ('COMMISSION_ENGINE'),('GST_ENGINE'),('TCS_COLLECTION'),('TDS_DEDUCTION'),('STATUTORY_INVOICING'),('E_INVOICING');

CREATE FUNCTION finance.fin_switch_stamp() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 NEW.changed_by := session_user; NEW.changed_at := clock_timestamp();
 RETURN NEW;
END $$;
CREATE TRIGGER policy_switch_stamp BEFORE UPDATE ON finance.policy_switches FOR EACH ROW EXECUTE FUNCTION finance.fin_switch_stamp();

CREATE FUNCTION finance.fin_switch(p_code text) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE((SELECT enabled FROM finance.policy_switches WHERE code=p_code), false)
$$;

-- 3. Exact arithmetic helpers.
CREATE FUNCTION finance.fin_round_half_up(n numeric, d numeric) RETURNS bigint
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
BEGIN
 IF d <= 0 OR n < 0 THEN RAISE EXCEPTION 'invalid rounding operands' USING ERRCODE='22023'; END IF;
 RETURN floor((n * 2 + d) / (d * 2))::bigint;
END $$;

-- Splits an amount into taxable value and CGST/SGST/IGST.
--  mode EXCLUSIVE: amount is the taxable value; tax is added on top.
--  mode INCLUSIVE: amount already includes tax.
--  regime INTRA: CGST and SGST at half the rate each, rounded once and doubled, so they are equal.
--  regime INTER: IGST at the full rate.  regime NONE: no tax (unregistered or composition supplier).
CREATE FUNCTION finance.fin_tax_split(p_amount bigint, p_rate_bps integer, p_mode text, p_regime text)
RETURNS TABLE (taxable_minor bigint, cgst_minor bigint, sgst_minor bigint, igst_minor bigint)
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE half bigint; whole bigint;
BEGIN
 IF p_amount IS NULL OR p_amount < 0 OR p_rate_bps IS NULL OR p_rate_bps < 0 OR p_rate_bps > 10000
    OR p_mode NOT IN ('INCLUSIVE','EXCLUSIVE') OR p_regime NOT IN ('INTRA','INTER','NONE') THEN
  RAISE EXCEPTION 'invalid tax split input' USING ERRCODE='22023';
 END IF;
 IF p_regime = 'NONE' OR p_rate_bps = 0 THEN
  RETURN QUERY SELECT p_amount, 0::bigint, 0::bigint, 0::bigint; RETURN;
 END IF;
 IF p_regime = 'INTRA' THEN
  half := CASE p_mode WHEN 'EXCLUSIVE' THEN finance.fin_round_half_up(p_amount::numeric * p_rate_bps, 20000)
                      ELSE finance.fin_round_half_up(p_amount::numeric * p_rate_bps, 2 * (10000 + p_rate_bps::numeric)) END;
  RETURN QUERY SELECT CASE p_mode WHEN 'EXCLUSIVE' THEN p_amount ELSE p_amount - 2 * half END, half, half, 0::bigint;
 ELSE
  whole := CASE p_mode WHEN 'EXCLUSIVE' THEN finance.fin_round_half_up(p_amount::numeric * p_rate_bps, 10000)
                      ELSE finance.fin_round_half_up(p_amount::numeric * p_rate_bps, 10000 + p_rate_bps::numeric) END;
  RETURN QUERY SELECT CASE p_mode WHEN 'EXCLUSIVE' THEN p_amount ELSE p_amount - whole END, 0::bigint, 0::bigint, whole;
 END IF;
END $$;

-- Start of an India calendar day as an instant; lets date filters use timestamptz indexes.
CREATE FUNCTION finance.fin_ist_start(d date) RETURNS timestamptz LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
 SELECT d::timestamp AT TIME ZONE 'Asia/Kolkata'
$$;

CREATE FUNCTION finance.fin_ist_date(t timestamptz) RETURNS date LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT (t AT TIME ZONE 'Asia/Kolkata')::date
$$;

-- Indian financial year (1 April - 31 March), e.g. 2026-27.
CREATE FUNCTION finance.fin_financial_year(d date) RETURNS text LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
 SELECT CASE WHEN extract(month FROM d) >= 4
   THEN extract(year FROM d)::int || '-' || lpad(((extract(year FROM d)::int + 1) % 100)::text, 2, '0')
   ELSE (extract(year FROM d)::int - 1) || '-' || lpad((extract(year FROM d)::int % 100)::text, 2, '0') END
$$;

-- GSTIN: 2-digit state code, PAN (5 letters, 4 digits, 1 letter), entity number, 'Z', check character.
-- Check character: base-36 Luhn variant over the first 14 characters (factors 1,2,1,2,...).
CREATE FUNCTION finance.gstin_valid(p text) RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE chars constant text := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'; total int := 0; v int; i int;
BEGIN
 IF p IS NULL OR p !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' THEN RETURN false; END IF;
 IF substr(p,1,2)::int NOT BETWEEN 1 AND 38 AND substr(p,1,2) NOT IN ('97','99') THEN RETURN false; END IF;
 FOR i IN 1..14 LOOP
  v := (position(substr(p,i,1) IN chars) - 1) * CASE WHEN i % 2 = 0 THEN 2 ELSE 1 END;
  total := total + v / 36 + v % 36;
 END LOOP;
 RETURN substr(chars, ((36 - total % 36) % 36) + 1, 1) = substr(p,15,1);
END $$;

-- 4. Tax registrations and the platform's own profile.
-- GST state codes (first two digits of a GSTIN) for states in master data. Reference data, not a rate.
ALTER TABLE master.states ADD COLUMN gst_state_code char(2) CHECK (gst_state_code ~ '^[0-9]{2}$');
CREATE UNIQUE INDEX states_gst_state_code ON master.states(gst_state_code) WHERE gst_state_code IS NOT NULL;
UPDATE master.states SET gst_state_code = v.gst FROM (VALUES ('KA','29'),('TN','33'),('TG','36')) v(code,gst)
WHERE states.code = v.code AND states.gst_state_code IS NULL;

CREATE TABLE organization.tax_registrations (
  organization_id uuid NOT NULL REFERENCES organization.organizations,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  registration_type text NOT NULL CHECK (registration_type IN ('REGULAR','COMPOSITION','UNREGISTERED')),
  gstin text CHECK (gstin IS NULL OR finance.gstin_valid(gstin)),
  legal_name text NOT NULL CHECK (length(btrim(legal_name)) BETWEEN 1 AND 200),
  address_line text NOT NULL CHECK (length(btrim(address_line)) BETWEEN 1 AND 300),
  state_id uuid NOT NULL REFERENCES master.states,
  -- How this supplier's booking prices are stated. Applies to customer booking invoices.
  pricing_mode text NOT NULL DEFAULT 'INCLUSIVE' CHECK (pricing_mode IN ('INCLUSIVE','EXCLUSIVE')),
  supply_tax_category_id uuid REFERENCES master.tax_categories,
  invoice_series text NOT NULL DEFAULT 'INV' CHECK (invoice_series ~ '^[A-Z]{2,4}$'),
  effective_from date NOT NULL,
  effective_to date,
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (organization_id, id),
  CHECK ((registration_type = 'UNREGISTERED') = (gstin IS NULL)),
  CHECK (registration_type = 'UNREGISTERED' OR supply_tax_category_id IS NOT NULL),
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  EXCLUDE USING gist (organization_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX tax_registrations_gstin ON organization.tax_registrations(gstin) WHERE gstin IS NOT NULL;

CREATE TABLE finance.platform_tax_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  legal_name text NOT NULL CHECK (length(btrim(legal_name)) BETWEEN 1 AND 200),
  gstin text NOT NULL CHECK (finance.gstin_valid(gstin)),
  address_line text NOT NULL CHECK (length(btrim(address_line)) BETWEEN 1 AND 300),
  state_id uuid NOT NULL REFERENCES master.states,
  invoice_series text NOT NULL DEFAULT 'PGC' CHECK (invoice_series ~ '^[A-Z]{2,4}$'),
  effective_from date NOT NULL,
  effective_to date,
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  EXCLUDE USING gist (daterange(effective_from, effective_to, '[)') WITH &&)
);

-- The GSTIN's state code must be the registration's state.
CREATE FUNCTION finance.fin_check_gstin_state() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE code char(2);
BEGIN
 IF NEW.gstin IS NOT NULL THEN
  SELECT gst_state_code INTO code FROM master.states WHERE id = NEW.state_id;
  IF code IS NULL OR substr(NEW.gstin,1,2) <> code THEN
   RAISE EXCEPTION 'GSTIN state code does not match the registered state' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tax_registration_state BEFORE INSERT OR UPDATE ON organization.tax_registrations
FOR EACH ROW EXECUTE FUNCTION finance.fin_check_gstin_state();
CREATE TRIGGER platform_profile_state BEFORE INSERT OR UPDATE ON finance.platform_tax_profiles
FOR EACH ROW EXECUTE FUNCTION finance.fin_check_gstin_state();

-- Registrations and profiles are append-only except closing an open period on a future date.
CREATE FUNCTION finance.fin_guard_dated() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'dated tax configuration is append-only' USING ERRCODE='55000'; END IF;
 IF OLD.effective_to IS NOT NULL OR NEW.effective_to IS NULL
    OR NEW.effective_to <= finance.fin_ist_date(clock_timestamp())
    OR (to_jsonb(NEW) - 'effective_to') IS DISTINCT FROM (to_jsonb(OLD) - 'effective_to') THEN
  RAISE EXCEPTION 'only an open period can be closed, from tomorrow onwards' USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tax_registration_guard BEFORE UPDATE OR DELETE ON organization.tax_registrations
FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_dated();
CREATE TRIGGER platform_profile_guard BEFORE UPDATE OR DELETE ON finance.platform_tax_profiles
FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_dated();

-- 5. Approved configuration: GST rates, withholding rates, commission agreements, place of supply.
-- master.tax_categories.rate_bps predates this increment and is not read by the engine.
CREATE TABLE finance.tax_rate_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tax_category_id uuid NOT NULL REFERENCES master.tax_categories,
  sac_code text NOT NULL CHECK (sac_code ~ '^[0-9]{4,8}$'),
  rate_bps integer NOT NULL CHECK (rate_bps BETWEEN 0 AND 10000),
  effective_from date NOT NULL,
  effective_to date,
  legal_reference text NOT NULL CHECK (length(btrim(legal_reference)) > 0),
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  approved_by name,
  approved_at timestamptz,
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CHECK ((approved_by IS NULL) = (approved_at IS NULL)),
  CHECK (approved_by IS NULL OR approved_by <> created_by),
  EXCLUDE USING gist (tax_category_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);

CREATE TABLE finance.withholding_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL CHECK (code IN ('GST_TCS','INCOME_TAX_TDS')),
  rate_bps integer NOT NULL CHECK (rate_bps BETWEEN 0 AND 10000),
  effective_from date NOT NULL,
  effective_to date,
  legal_reference text NOT NULL CHECK (length(btrim(legal_reference)) > 0),
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  approved_by name,
  approved_at timestamptz,
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CHECK ((approved_by IS NULL) = (approved_at IS NULL)),
  CHECK (approved_by IS NULL OR approved_by <> created_by),
  EXCLUDE USING gist (code WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);

-- One global agreement (organization_id NULL) and at most one per organization; terms live in versions.
CREATE TABLE finance.commission_agreements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid REFERENCES organization.organizations,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE UNIQUE INDEX commission_agreement_global ON finance.commission_agreements((true)) WHERE organization_id IS NULL;
CREATE UNIQUE INDEX commission_agreement_org ON finance.commission_agreements(organization_id) WHERE organization_id IS NOT NULL;

CREATE TABLE finance.commission_agreement_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agreement_id uuid NOT NULL REFERENCES finance.commission_agreements,
  version integer NOT NULL CHECK (version > 0),
  basis text NOT NULL CHECK (basis IN ('PERCENT','FIXED')),
  rate_bps integer CHECK (rate_bps BETWEEN 0 AND 10000),
  fixed_minor bigint CHECK (fixed_minor >= 0),
  -- PERCENT applies to the booking's GROSS amount or its TAXABLE value (gross less GST).
  base text NOT NULL DEFAULT 'TAXABLE' CHECK (base IN ('GROSS','TAXABLE')),
  -- GST the platform charges the owner on its commission. NULL: none charged.
  commission_tax_category_id uuid REFERENCES master.tax_categories,
  effective_from timestamptz NOT NULL,
  effective_to timestamptz,
  created_by name NOT NULL DEFAULT session_user,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  approved_by name,
  approved_at timestamptz,
  UNIQUE (agreement_id, version),
  CHECK ((basis = 'PERCENT') = (rate_bps IS NOT NULL) AND (basis = 'FIXED') = (fixed_minor IS NOT NULL)),
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CHECK ((approved_by IS NULL) = (approved_at IS NULL)),
  CHECK (approved_by IS NULL OR approved_by <> created_by),
  EXCLUDE USING gist (agreement_id WITH =, tstzrange(effective_from, effective_to, '[)') WITH &&)
);

CREATE TABLE finance.place_of_supply_rules (
  supply_kind text PRIMARY KEY CHECK (supply_kind IN ('GROUND_BOOKING','PLATFORM_COMMISSION')),
  rule text NOT NULL CHECK (rule IN ('PROPERTY_LOCATION','RECIPIENT_LOCATION')),
  legal_reference text NOT NULL,
  proposed_by name NOT NULL DEFAULT session_user,
  approved_by name,
  approved_at timestamptz,
  CHECK ((approved_by IS NULL) = (approved_at IS NULL)),
  CHECK (approved_by IS NULL OR approved_by <> proposed_by)
);
-- Proposed, not approved: the engine refuses to tax a supply until a reviewer approves its rule.
INSERT INTO finance.place_of_supply_rules(supply_kind, rule, legal_reference) VALUES
 ('GROUND_BOOKING', 'PROPERTY_LOCATION', 'Proposed: IGST Act 2017 s.12(3), services directly in relation to immovable property. Needs tax advisor approval.'),
 ('PLATFORM_COMMISSION', 'RECIPIENT_LOCATION', 'Proposed: IGST Act 2017 s.12(2), location of the recipient (the ground owner). Needs tax advisor approval.');

-- Approval rows: only approved_by/approved_at may change, once; effective_to may be set once to a future time.
CREATE FUNCTION finance.fin_guard_approved() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE old_j jsonb := to_jsonb(OLD) - 'approved_by' - 'approved_at' - 'effective_to';
        new_j jsonb := to_jsonb(NEW) - 'approved_by' - 'approved_at' - 'effective_to';
        today date := finance.fin_ist_date(clock_timestamp());
BEGIN
 IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'approved configuration is append-only' USING ERRCODE='55000'; END IF;
 IF old_j IS DISTINCT FROM new_j THEN RAISE EXCEPTION 'approved configuration is append-only' USING ERRCODE='55000'; END IF;
 IF OLD.approved_by IS NOT NULL AND (NEW.approved_by, NEW.approved_at) IS DISTINCT FROM (OLD.approved_by, OLD.approved_at) THEN
  RAISE EXCEPTION 'approval cannot be changed' USING ERRCODE='55000';
 END IF;
 IF (to_jsonb(NEW)->'effective_to') IS DISTINCT FROM (to_jsonb(OLD)->'effective_to') THEN
  IF OLD.approved_by IS NULL OR (to_jsonb(OLD)->>'effective_to') IS NOT NULL OR (to_jsonb(NEW)->>'effective_to') IS NULL THEN
   RAISE EXCEPTION 'only an approved open version can be closed' USING ERRCODE='55000';
  END IF;
  -- Closing never rewrites history: the end must be in the future.
  IF (TG_TABLE_NAME = 'commission_agreement_versions' AND (to_jsonb(NEW)->>'effective_to')::timestamptz <= clock_timestamp())
     OR (TG_TABLE_NAME <> 'commission_agreement_versions' AND (to_jsonb(NEW)->>'effective_to')::date <= today) THEN
   RAISE EXCEPTION 'a version can only be closed from a future time' USING ERRCODE='55000';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tax_rate_guard BEFORE UPDATE OR DELETE ON finance.tax_rate_versions FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_approved();
CREATE TRIGGER withholding_guard BEFORE UPDATE OR DELETE ON finance.withholding_rates FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_approved();
CREATE TRIGGER commission_version_guard BEFORE UPDATE OR DELETE ON finance.commission_agreement_versions FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_approved();
CREATE FUNCTION finance.fin_guard_pos_rule() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP = 'DELETE' OR OLD.approved_by IS NOT NULL
    OR (NEW.supply_kind, NEW.rule, NEW.proposed_by) IS DISTINCT FROM (OLD.supply_kind, OLD.rule, OLD.proposed_by) THEN
  RAISE EXCEPTION 'place-of-supply rules change only by approval or a reviewed migration' USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER place_of_supply_guard BEFORE UPDATE OR DELETE ON finance.place_of_supply_rules FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_pos_rule();

-- Proposal and approval. The approver is the authenticated login and must differ from the proposer.
CREATE FUNCTION finance.fin_propose_tax_rate(p_category_code text, p_sac text, p_rate_bps integer, p_from date, p_to date, p_reference text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE category uuid; new_id uuid;
BEGIN
 SELECT id INTO category FROM master.tax_categories WHERE code = p_category_code;
 IF category IS NULL THEN RAISE EXCEPTION 'unknown tax category' USING ERRCODE='22023'; END IF;
 INSERT INTO finance.tax_rate_versions(tax_category_id, sac_code, rate_bps, effective_from, effective_to, legal_reference, created_by)
 VALUES (category, p_sac, p_rate_bps, p_from, p_to, p_reference, session_user) RETURNING id INTO new_id;
 RETURN new_id;
END $$;

CREATE FUNCTION finance.fin_propose_withholding(p_code text, p_rate_bps integer, p_from date, p_to date, p_reference text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE new_id uuid;
BEGIN
 INSERT INTO finance.withholding_rates(code, rate_bps, effective_from, effective_to, legal_reference, created_by)
 VALUES (p_code, p_rate_bps, p_from, p_to, p_reference, session_user) RETURNING id INTO new_id;
 RETURN new_id;
END $$;

-- p_organization NULL proposes a version of the global agreement.
CREATE FUNCTION finance.fin_propose_commission(p_organization uuid, p_basis text, p_rate_bps integer, p_fixed_minor bigint,
  p_base text, p_tax_category_code text, p_from timestamptz, p_to timestamptz)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE agreement uuid; next_version int; category uuid; new_id uuid;
BEGIN
 IF p_tax_category_code IS NOT NULL THEN
  SELECT id INTO category FROM master.tax_categories WHERE code = p_tax_category_code;
  IF category IS NULL THEN RAISE EXCEPTION 'unknown tax category' USING ERRCODE='22023'; END IF;
 END IF;
 INSERT INTO finance.commission_agreements(organization_id, name, created_by)
 VALUES (p_organization, CASE WHEN p_organization IS NULL THEN 'Global commission' ELSE 'Organization commission' END, session_user)
 ON CONFLICT DO NOTHING;
 SELECT id INTO STRICT agreement FROM finance.commission_agreements WHERE organization_id IS NOT DISTINCT FROM p_organization;
 -- Serialise version numbering per agreement.
 PERFORM 1 FROM finance.commission_agreements WHERE id = agreement FOR UPDATE;
 SELECT COALESCE(max(version), 0) + 1 INTO next_version FROM finance.commission_agreement_versions WHERE agreement_id = agreement;
 INSERT INTO finance.commission_agreement_versions(agreement_id, version, basis, rate_bps, fixed_minor, base,
   commission_tax_category_id, effective_from, effective_to, created_by)
 VALUES (agreement, next_version, p_basis, p_rate_bps, p_fixed_minor, COALESCE(p_base, 'TAXABLE'), category, p_from, p_to, session_user)
 RETURNING id INTO new_id;
 RETURN new_id;
END $$;

CREATE FUNCTION finance.fin_approve_config(p_kind text, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE maker name;
BEGIN
 IF p_kind = 'TAX_RATE' THEN SELECT created_by INTO maker FROM finance.tax_rate_versions WHERE id = p_id AND approved_by IS NULL;
 ELSIF p_kind = 'WITHHOLDING' THEN SELECT created_by INTO maker FROM finance.withholding_rates WHERE id = p_id AND approved_by IS NULL;
 ELSIF p_kind = 'COMMISSION' THEN SELECT created_by INTO maker FROM finance.commission_agreement_versions WHERE id = p_id AND approved_by IS NULL;
 ELSE RAISE EXCEPTION 'unknown configuration kind' USING ERRCODE='22023';
 END IF;
 IF maker IS NULL THEN RAISE EXCEPTION 'pending configuration not found' USING ERRCODE='P0002'; END IF;
 IF maker = session_user THEN RAISE EXCEPTION 'independent approver required' USING ERRCODE='42501'; END IF;
 IF p_kind = 'TAX_RATE' THEN UPDATE finance.tax_rate_versions SET approved_by=session_user, approved_at=clock_timestamp() WHERE id=p_id;
 ELSIF p_kind = 'WITHHOLDING' THEN UPDATE finance.withholding_rates SET approved_by=session_user, approved_at=clock_timestamp() WHERE id=p_id;
 ELSE UPDATE finance.commission_agreement_versions SET approved_by=session_user, approved_at=clock_timestamp() WHERE id=p_id;
 END IF;
END $$;

CREATE FUNCTION finance.fin_approve_place_of_supply(p_kind text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 UPDATE finance.place_of_supply_rules SET approved_by=session_user, approved_at=clock_timestamp()
 WHERE supply_kind = p_kind AND approved_by IS NULL AND proposed_by <> session_user;
 IF NOT FOUND THEN RAISE EXCEPTION 'pending rule missing or independent approver required' USING ERRCODE='42501'; END IF;
END $$;

-- Effective, approved configuration as of a booking. Approval must precede the booking, so later
-- approvals can never change an earlier booking's terms.
CREATE FUNCTION finance.fin_tax_rate_at(p_category uuid, p_day date, p_booked_at timestamptz) RETURNS finance.tax_rate_versions
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT * FROM finance.tax_rate_versions
 WHERE tax_category_id = p_category AND approved_at <= p_booked_at
   AND p_day >= effective_from AND (effective_to IS NULL OR p_day < effective_to)
$$;

CREATE FUNCTION finance.fin_withholding_at(p_code text, p_day date, p_booked_at timestamptz) RETURNS finance.withholding_rates
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT * FROM finance.withholding_rates
 WHERE code = p_code AND approved_at <= p_booked_at
   AND p_day >= effective_from AND (effective_to IS NULL OR p_day < effective_to)
$$;

-- The organization's own agreement wins over the global agreement when it has an effective version.
CREATE FUNCTION finance.fin_commission_at(p_organization uuid, p_booked_at timestamptz) RETURNS finance.commission_agreement_versions
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT v.* FROM finance.commission_agreement_versions v JOIN finance.commission_agreements a ON a.id = v.agreement_id
 WHERE (a.organization_id = p_organization OR a.organization_id IS NULL)
   AND v.approved_at <= p_booked_at AND p_booked_at >= v.effective_from AND (v.effective_to IS NULL OR p_booked_at < v.effective_to)
 ORDER BY (a.organization_id IS NULL), v.version DESC
 LIMIT 1
$$;

CREATE FUNCTION finance.fin_registration_at(p_organization uuid, p_day date, p_booked_at timestamptz) RETURNS organization.tax_registrations
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT * FROM organization.tax_registrations
 WHERE organization_id = p_organization AND created_at <= p_booked_at
   AND p_day >= effective_from AND (effective_to IS NULL OR p_day < effective_to)
$$;

CREATE FUNCTION finance.fin_platform_at(p_day date) RETURNS finance.platform_tax_profiles
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT * FROM finance.platform_tax_profiles WHERE p_day >= effective_from AND (effective_to IS NULL OR p_day < effective_to)
$$;

CREATE FUNCTION finance.fin_state_code(p_state uuid) RETURNS char(2) LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT gst_state_code FROM master.states WHERE id = p_state
$$;

-- 6. Immutable booking financial snapshot, plus the existing commission and tax-line entities.
CREATE TABLE finance.booking_financial_snapshots (
  organization_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  booking_id uuid NOT NULL,
  payment_id uuid NOT NULL,
  booked_at timestamptz NOT NULL,
  supply_date date NOT NULL,
  computed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  computed_by name NOT NULL DEFAULT session_user,
  currency char(3) NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  gross_minor bigint NOT NULL CHECK (gross_minor > 0),
  pricing_mode text NOT NULL CHECK (pricing_mode IN ('INCLUSIVE','EXCLUSIVE')),
  supplier_registration_id uuid NOT NULL,
  supplier_registration_type text NOT NULL,
  supplier_state_code char(2) NOT NULL,
  place_of_supply_code char(2) NOT NULL,
  supply_regime text NOT NULL CHECK (supply_regime IN ('INTRA','INTER','NONE')),
  supply_rate_version_id uuid REFERENCES finance.tax_rate_versions,
  supply_rate_bps integer NOT NULL CHECK (supply_rate_bps BETWEEN 0 AND 10000),
  taxable_minor bigint NOT NULL CHECK (taxable_minor >= 0),
  cgst_minor bigint NOT NULL CHECK (cgst_minor >= 0),
  sgst_minor bigint NOT NULL CHECK (sgst_minor >= 0),
  igst_minor bigint NOT NULL CHECK (igst_minor >= 0),
  commission_version_id uuid NOT NULL REFERENCES finance.commission_agreement_versions,
  commission_basis text NOT NULL,
  commission_base_minor bigint NOT NULL CHECK (commission_base_minor >= 0),
  commission_minor bigint NOT NULL CHECK (commission_minor >= 0),
  platform_profile_id uuid REFERENCES finance.platform_tax_profiles,
  commission_regime text NOT NULL CHECK (commission_regime IN ('INTRA','INTER','NONE')),
  commission_rate_version_id uuid REFERENCES finance.tax_rate_versions,
  commission_rate_bps integer NOT NULL CHECK (commission_rate_bps BETWEEN 0 AND 10000),
  commission_cgst_minor bigint NOT NULL CHECK (commission_cgst_minor >= 0),
  commission_sgst_minor bigint NOT NULL CHECK (commission_sgst_minor >= 0),
  commission_igst_minor bigint NOT NULL CHECK (commission_igst_minor >= 0),
  tcs_rate_id uuid REFERENCES finance.withholding_rates,
  tcs_minor bigint NOT NULL CHECK (tcs_minor >= 0),
  tds_rate_id uuid REFERENCES finance.withholding_rates,
  tds_minor bigint NOT NULL CHECK (tds_minor >= 0),
  owner_net_minor bigint NOT NULL CHECK (owner_net_minor >= 0),
  policy jsonb NOT NULL,
  PRIMARY KEY (organization_id, id),
  UNIQUE (organization_id, booking_id),
  FOREIGN KEY (organization_id, booking_id) REFERENCES reservation.bookings,
  FOREIGN KEY (organization_id, payment_id) REFERENCES finance.payments,
  FOREIGN KEY (organization_id, supplier_registration_id) REFERENCES organization.tax_registrations,
  CHECK (taxable_minor + cgst_minor + sgst_minor + igst_minor = gross_minor),
  CHECK (cgst_minor = sgst_minor),
  CHECK (gross_minor - commission_minor - commission_cgst_minor - commission_sgst_minor - commission_igst_minor
         - tcs_minor - tds_minor = owner_net_minor)
);
CREATE INDEX booking_snapshots_supply_date ON finance.booking_financial_snapshots(organization_id, supply_date);

ALTER TABLE finance.commissions ALTER COLUMN rule_id DROP NOT NULL;
ALTER TABLE finance.commissions
  ADD COLUMN snapshot_id uuid,
  ADD COLUMN agreement_version_id uuid REFERENCES finance.commission_agreement_versions,
  ADD CONSTRAINT commission_source CHECK (rule_id IS NOT NULL OR agreement_version_id IS NOT NULL),
  ADD CONSTRAINT commission_snapshot_fk FOREIGN KEY (organization_id, snapshot_id) REFERENCES finance.booking_financial_snapshots;

ALTER TABLE finance.tax_lines
  ADD COLUMN snapshot_id uuid,
  ADD COLUMN subject text CHECK (subject IN ('SUPPLY','COMMISSION')),
  ADD COLUMN component text CHECK (component IN ('CGST','SGST','IGST')),
  ADD COLUMN rate_bps integer CHECK (rate_bps BETWEEN 0 AND 10000),
  ADD COLUMN rate_version_id uuid REFERENCES finance.tax_rate_versions,
  ADD CONSTRAINT tax_line_snapshot_fk FOREIGN KEY (organization_id, snapshot_id) REFERENCES finance.booking_financial_snapshots,
  ADD CONSTRAINT tax_line_snapshot_shape CHECK (snapshot_id IS NULL OR (subject IS NOT NULL AND component IS NOT NULL AND rate_bps IS NOT NULL));
CREATE UNIQUE INDEX tax_lines_snapshot_component ON finance.tax_lines(organization_id, snapshot_id, subject, component) WHERE snapshot_id IS NOT NULL;
CREATE INDEX tax_lines_snapshot ON finance.tax_lines(organization_id, snapshot_id) WHERE snapshot_id IS NOT NULL;

-- 7. Documents: invoices, credit and debit notes, numbering, audit trail.
CREATE TABLE finance.document_sequences (
  supplier_key text NOT NULL,
  document_type text NOT NULL CHECK (document_type IN ('INVOICE','CREDIT_NOTE','DEBIT_NOTE')),
  financial_year text NOT NULL CHECK (financial_year ~ '^[0-9]{4}-[0-9]{2}$'),
  last_number integer NOT NULL CHECK (last_number > 0),
  PRIMARY KEY (supplier_key, document_type, financial_year)
);

ALTER TABLE finance.invoices
  ADD COLUMN document_kind text CHECK (document_kind IN ('CUSTOMER_BOOKING','PLATFORM_COMMISSION')),
  ADD COLUMN snapshot_id uuid,
  ADD COLUMN supplier_key text,
  ADD COLUMN financial_year text,
  ADD COLUMN sequence_number integer CHECK (sequence_number > 0),
  ADD COLUMN supplier_legal_name text,
  ADD COLUMN supplier_gstin text,
  ADD COLUMN supplier_address text,
  ADD COLUMN supplier_state_code char(2),
  ADD COLUMN recipient_name text,
  ADD COLUMN recipient_gstin text,
  ADD COLUMN recipient_state_code char(2),
  ADD COLUMN place_of_supply_code char(2),
  ADD COLUMN tax_regime text CHECK (tax_regime IN ('INTRA','INTER','NONE')),
  ADD COLUMN pricing_mode text CHECK (pricing_mode IN ('INCLUSIVE','EXCLUSIVE')),
  ADD COLUMN taxable_minor bigint CHECK (taxable_minor >= 0),
  ADD COLUMN cgst_minor bigint CHECK (cgst_minor >= 0),
  ADD COLUMN sgst_minor bigint CHECK (sgst_minor >= 0),
  ADD COLUMN igst_minor bigint CHECK (igst_minor >= 0),
  ADD COLUMN rate_bps integer CHECK (rate_bps BETWEEN 0 AND 10000),
  ADD COLUMN statutory boolean NOT NULL DEFAULT false,
  ADD COLUMN issued_by name,
  ADD CONSTRAINT invoice_snapshot_fk FOREIGN KEY (organization_id, snapshot_id) REFERENCES finance.booking_financial_snapshots,
  -- Duplicate prevention: one invoice of each kind per booking.
  ADD CONSTRAINT invoice_once_per_booking UNIQUE (organization_id, booking_id, document_kind),
  ADD CONSTRAINT invoice_issued_shape CHECK (document_kind IS NULL OR (
     snapshot_id IS NOT NULL AND supplier_key IS NOT NULL AND financial_year IS NOT NULL AND sequence_number IS NOT NULL
     AND supplier_legal_name IS NOT NULL AND supplier_state_code IS NOT NULL AND recipient_name IS NOT NULL
     AND place_of_supply_code IS NOT NULL AND tax_regime IS NOT NULL AND pricing_mode IS NOT NULL AND rate_bps IS NOT NULL
     AND taxable_minor + cgst_minor + sgst_minor + igst_minor = total_minor AND cgst_minor = sgst_minor
     AND length(invoice_number) <= 16)),
  ADD CONSTRAINT invoice_not_statutory CHECK (NOT statutory);
-- Numbers are unique per supplier (the owner and the platform each run their own series inside one
-- organization's documents). The original per-organization rule still applies to pre-0032 rows.
ALTER TABLE finance.invoices DROP CONSTRAINT invoices_organization_id_invoice_number_key;
CREATE UNIQUE INDEX invoices_legacy_number ON finance.invoices(organization_id, invoice_number) WHERE supplier_key IS NULL;
CREATE UNIQUE INDEX invoices_supplier_number ON finance.invoices(supplier_key, invoice_number) WHERE supplier_key IS NOT NULL;
CREATE UNIQUE INDEX invoices_supplier_sequence ON finance.invoices(supplier_key, document_kind, financial_year, sequence_number) WHERE supplier_key IS NOT NULL;
CREATE INDEX invoices_report ON finance.invoices(organization_id, issued_at, id);
CREATE INDEX invoices_kind_report ON finance.invoices(organization_id, document_kind, issued_at, id);

ALTER TABLE finance.invoice_lines
  ADD COLUMN line_number integer CHECK (line_number > 0),
  ADD COLUMN sac_code text,
  ADD COLUMN taxable_minor bigint CHECK (taxable_minor >= 0),
  ADD COLUMN rate_bps integer CHECK (rate_bps BETWEEN 0 AND 10000),
  ADD COLUMN cgst_minor bigint CHECK (cgst_minor >= 0),
  ADD COLUMN sgst_minor bigint CHECK (sgst_minor >= 0),
  ADD COLUMN igst_minor bigint CHECK (igst_minor >= 0),
  ADD CONSTRAINT invoice_line_shape CHECK (line_number IS NULL OR taxable_minor + cgst_minor + sgst_minor + igst_minor = amount_minor);
CREATE UNIQUE INDEX invoice_lines_number ON finance.invoice_lines(organization_id, invoice_id, line_number) WHERE line_number IS NOT NULL;

-- finance.credit_notes holds credit and debit notes. A credit note may come from a refund or be raised manually.
ALTER TABLE finance.credit_notes ALTER COLUMN refund_id DROP NOT NULL;
ALTER TABLE finance.credit_notes ALTER COLUMN note_number DROP NOT NULL;
ALTER TABLE finance.credit_notes
  ADD COLUMN note_type text NOT NULL DEFAULT 'CREDIT' CHECK (note_type IN ('CREDIT','DEBIT')),
  ADD COLUMN status text NOT NULL DEFAULT 'ISSUED' CHECK (status IN ('DRAFT','ISSUED')),
  ADD COLUMN request_id uuid,
  ADD COLUMN reason text CHECK (reason IS NULL OR length(btrim(reason)) BETWEEN 1 AND 300),
  ADD COLUMN supplier_key text,
  ADD COLUMN financial_year text,
  ADD COLUMN sequence_number integer CHECK (sequence_number > 0),
  ADD COLUMN taxable_minor bigint CHECK (taxable_minor >= 0),
  ADD COLUMN cgst_minor bigint CHECK (cgst_minor >= 0),
  ADD COLUMN sgst_minor bigint CHECK (sgst_minor >= 0),
  ADD COLUMN igst_minor bigint CHECK (igst_minor >= 0),
  ADD COLUMN issued_at timestamptz,
  ADD COLUMN maker_role name,
  ADD COLUMN checker_role name,
  ADD COLUMN statutory boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT note_not_statutory CHECK (NOT statutory),
  ADD CONSTRAINT note_debit_has_no_refund CHECK (note_type = 'CREDIT' OR refund_id IS NULL),
  ADD CONSTRAINT note_issued_shape CHECK (status = 'DRAFT' OR (note_number IS NOT NULL AND issued_at IS NOT NULL)),
  ADD CONSTRAINT note_amount_shape CHECK (taxable_minor IS NULL OR (taxable_minor + cgst_minor + sgst_minor + igst_minor = amount_minor AND amount_minor > 0)),
  ADD CONSTRAINT note_manual_checker CHECK (refund_id IS NOT NULL OR status = 'DRAFT' OR (checker_role IS NOT NULL AND checker_role <> maker_role)),
  -- Duplicate prevention: one note per refund per invoice; one note per manual request.
  ADD CONSTRAINT note_once_per_refund UNIQUE (organization_id, invoice_id, refund_id),
  ADD CONSTRAINT note_once_per_request UNIQUE (organization_id, request_id);
ALTER TABLE finance.credit_notes DROP CONSTRAINT credit_notes_organization_id_note_number_key;
CREATE UNIQUE INDEX credit_notes_legacy_number ON finance.credit_notes(organization_id, note_number) WHERE supplier_key IS NULL;
CREATE UNIQUE INDEX credit_notes_supplier_number ON finance.credit_notes(supplier_key, note_number) WHERE supplier_key IS NOT NULL AND note_number IS NOT NULL;
CREATE INDEX credit_notes_report ON finance.credit_notes(organization_id, issued_at, id) WHERE status = 'ISSUED';

-- Append-only financial audit trail for documents and snapshots.
CREATE TABLE finance.document_events (
  organization_id uuid NOT NULL REFERENCES organization.organizations,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  document_type text NOT NULL CHECK (document_type IN ('SNAPSHOT','INVOICE','CREDIT_NOTE','DEBIT_NOTE')),
  document_id uuid NOT NULL,
  action text NOT NULL CHECK (action IN ('COMPUTED','ISSUED','DRAFTED','APPROVED','DOWNLOADED','VIEWED')),
  actor_kind text NOT NULL CHECK (actor_kind IN ('SYSTEM','DATABASE_LOGIN','ADMIN','OWNER','CUSTOMER')),
  actor_id uuid,
  actor_login name NOT NULL DEFAULT session_user,
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  PRIMARY KEY (organization_id, id)
);
CREATE INDEX document_events_document ON finance.document_events(organization_id, document_id, occurred_at);

CREATE FUNCTION finance.fin_immutable() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN RAISE EXCEPTION 'immutable financial record: %', TG_TABLE_NAME USING ERRCODE='55000'; END $$;
CREATE TRIGGER snapshot_immutable BEFORE UPDATE OR DELETE ON finance.booking_financial_snapshots FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER commissions_immutable BEFORE UPDATE OR DELETE ON finance.commissions FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER tax_lines_immutable BEFORE UPDATE OR DELETE ON finance.tax_lines FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER invoices_immutable BEFORE UPDATE OR DELETE ON finance.invoices FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER invoice_lines_immutable BEFORE UPDATE OR DELETE ON finance.invoice_lines FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER document_events_immutable BEFORE UPDATE OR DELETE ON finance.document_events FOR EACH ROW EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER document_events_no_truncate BEFORE TRUNCATE ON finance.document_events FOR EACH STATEMENT EXECUTE FUNCTION finance.fin_immutable();
CREATE TRIGGER invoices_no_truncate BEFORE TRUNCATE ON finance.invoices FOR EACH STATEMENT EXECUTE FUNCTION finance.fin_immutable();
-- Notes: a DRAFT becomes ISSUED once (number, issue time, checker); nothing else changes and nothing is deleted.
CREATE FUNCTION finance.fin_guard_note() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP = 'DELETE' OR OLD.status <> 'DRAFT' OR NEW.status <> 'ISSUED'
    OR (to_jsonb(NEW) - ARRAY['status','note_number','sequence_number','financial_year','supplier_key','issued_at','checker_role'])
       IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['status','note_number','sequence_number','financial_year','supplier_key','issued_at','checker_role']) THEN
  RAISE EXCEPTION 'immutable financial record: credit_notes' USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER credit_notes_guard BEFORE UPDATE OR DELETE ON finance.credit_notes FOR EACH ROW EXECUTE FUNCTION finance.fin_guard_note();

CREATE FUNCTION finance.fin_log(p_org uuid, p_type text, p_document uuid, p_action text, p_actor_kind text, p_actor uuid, p_details jsonb)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 INSERT INTO finance.document_events(organization_id, document_type, document_id, action, actor_kind, actor_id, details)
 VALUES (p_org, p_type, p_document, p_action, p_actor_kind, p_actor, COALESCE(p_details, '{}'::jsonb))
$$;

-- Gapless per supplier, document type and financial year. The row lock serialises concurrent
-- issuers; a rolled-back issue rolls the counter back with it.
CREATE FUNCTION finance.fin_next_number(p_supplier text, p_type text, p_fy text) RETURNS integer
LANGUAGE sql SET search_path=pg_catalog AS $$
 INSERT INTO finance.document_sequences AS s (supplier_key, document_type, financial_year, last_number)
 VALUES (p_supplier, p_type, p_fy, 1)
 ON CONFLICT (supplier_key, document_type, financial_year) DO UPDATE SET last_number = s.last_number + 1
 RETURNING last_number
$$;

-- "INV/2627/000042": series, short financial year, six-digit sequence. GST allows at most 16 characters.
CREATE FUNCTION finance.fin_document_number(p_series text, p_fy text, p_number integer) RETURNS text
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
 SELECT p_series || '/' || substr(p_fy,3,2) || substr(p_fy,6,2) || '/' || lpad(p_number::text, 6, '0')
$$;

-- 8. Calculation and issuance.
CREATE FUNCTION finance.fin_snapshot_booking(p_org uuid, p_booking uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 existing uuid; b reservation.bookings; pay uuid; captured bigint; booked_day date; ground_state char(2);
 reg organization.tax_registrations; reg_state char(2); rate finance.tax_rate_versions; rate_bps int := 0;
 regime text := 'NONE'; t record; cv finance.commission_agreement_versions; base_amount bigint; commission bigint;
 pp finance.platform_tax_profiles; pp_state char(2); crate finance.tax_rate_versions; crate_bps int := 0; cregime text := 'NONE';
 ct record; tcs finance.withholding_rates; tds finance.withholding_rates; tcs_amt bigint := 0; tds_amt bigint := 0;
 owner_net bigint; snap uuid;
BEGIN
 SELECT id INTO existing FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND booking_id = p_booking;
 IF existing IS NOT NULL THEN RETURN existing; END IF;
 IF NOT (finance.fin_switch('COMMISSION_ENGINE') AND finance.fin_switch('GST_ENGINE')) THEN
  RAISE EXCEPTION 'commission and GST engines are not approved' USING ERRCODE='55000';
 END IF;
 -- Serialise concurrent snapshot attempts for the booking (advisory lock below; the owner role has no UPDATE on bookings).
 SELECT * INTO b FROM reservation.bookings WHERE organization_id = p_org AND id = p_booking;
 IF NOT FOUND THEN RAISE EXCEPTION 'booking not found' USING ERRCODE='P0002'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('finance.snapshot:' || p_booking::text, 0));
 SELECT id INTO existing FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND booking_id = p_booking;
 IF existing IS NOT NULL THEN RETURN existing; END IF;
 IF b.status NOT IN ('CONFIRMED','COMPLETED','CANCELLED') THEN
  RAISE EXCEPTION 'booking has not been paid' USING ERRCODE='55000';
 END IF;
 SELECT p.id, p.captured_minor INTO pay, captured FROM finance.payment_orders po
 JOIN finance.payment_allocations a ON (a.organization_id, a.order_id) = (po.organization_id, po.id)
 JOIN finance.payments p ON (p.organization_id, p.id) = (a.organization_id, a.payment_id)
 WHERE po.organization_id = p_org AND po.booking_id = p_booking;
 IF pay IS NULL OR captured <> b.total_minor THEN
  RAISE EXCEPTION 'captured payment must equal the booking total' USING ERRCODE='55000';
 END IF;
 booked_day := finance.fin_ist_date(b.created_at);

 SELECT st.gst_state_code INTO ground_state FROM reservation.match_sessions s
 JOIN venue.playing_areas pa ON (pa.organization_id, pa.id) = (s.organization_id, s.area_id)
 JOIN venue.ground_addresses ga ON (ga.organization_id, ga.ground_id) = (pa.organization_id, pa.ground_id)
 JOIN master.cities c ON c.id = ga.city_id JOIN master.states st ON st.id = c.state_id
 WHERE s.organization_id = p_org AND s.id = b.session_id;
 IF ground_state IS NULL THEN RAISE EXCEPTION 'ground address with a GST state is required' USING ERRCODE='55000'; END IF;

 reg := finance.fin_registration_at(p_org, booked_day, b.created_at);
 IF reg.id IS NULL THEN RAISE EXCEPTION 'supplier tax registration required' USING ERRCODE='55000'; END IF;
 IF reg.pricing_mode = 'EXCLUSIVE' THEN
  -- The quote engine does not yet add GST on top of the ground price; refuse rather than mis-tax.
  RAISE EXCEPTION 'tax-exclusive booking prices are not integrated with quotes' USING ERRCODE='0A000';
 END IF;
 reg_state := finance.fin_state_code(reg.state_id);
 IF reg.registration_type = 'REGULAR' THEN
  IF NOT EXISTS (SELECT 1 FROM finance.place_of_supply_rules WHERE supply_kind='GROUND_BOOKING' AND approved_by IS NOT NULL AND rule='PROPERTY_LOCATION') THEN
   RAISE EXCEPTION 'ground booking place-of-supply rule is not approved' USING ERRCODE='55000';
  END IF;
  rate := finance.fin_tax_rate_at(reg.supply_tax_category_id, booked_day, b.created_at);
  IF rate.id IS NULL THEN RAISE EXCEPTION 'approved GST rate required for the supply category' USING ERRCODE='55000'; END IF;
  rate_bps := rate.rate_bps;
  regime := CASE WHEN reg_state = ground_state THEN 'INTRA' ELSE 'INTER' END;
 END IF;
 SELECT * INTO t FROM finance.fin_tax_split(b.total_minor, rate_bps, 'INCLUSIVE', regime);

 cv := finance.fin_commission_at(p_org, b.created_at);
 IF cv.id IS NULL THEN RAISE EXCEPTION 'approved commission agreement required' USING ERRCODE='55000'; END IF;
 base_amount := CASE cv.base WHEN 'GROSS' THEN b.total_minor ELSE t.taxable_minor END;
 commission := CASE cv.basis WHEN 'PERCENT' THEN finance.fin_round_half_up(base_amount::numeric * cv.rate_bps, 10000) ELSE cv.fixed_minor END;
 IF commission > base_amount THEN RAISE EXCEPTION 'commission exceeds its base' USING ERRCODE='22023'; END IF;

 IF commission > 0 AND cv.commission_tax_category_id IS NOT NULL THEN
  pp := finance.fin_platform_at(booked_day);
  IF pp.id IS NULL THEN RAISE EXCEPTION 'platform tax profile required' USING ERRCODE='55000'; END IF;
  IF NOT EXISTS (SELECT 1 FROM finance.place_of_supply_rules WHERE supply_kind='PLATFORM_COMMISSION' AND approved_by IS NOT NULL AND rule='RECIPIENT_LOCATION') THEN
   RAISE EXCEPTION 'commission place-of-supply rule is not approved' USING ERRCODE='55000';
  END IF;
  crate := finance.fin_tax_rate_at(cv.commission_tax_category_id, booked_day, b.created_at);
  IF crate.id IS NULL THEN RAISE EXCEPTION 'approved GST rate required for commission' USING ERRCODE='55000'; END IF;
  crate_bps := crate.rate_bps;
  pp_state := finance.fin_state_code(pp.state_id);
  cregime := CASE WHEN pp_state = reg_state THEN 'INTRA' ELSE 'INTER' END;
 ELSIF commission > 0 THEN
  pp := finance.fin_platform_at(booked_day);
 END IF;
 SELECT * INTO ct FROM finance.fin_tax_split(commission, crate_bps, 'EXCLUSIVE', cregime);

 IF finance.fin_switch('TCS_COLLECTION') AND reg.registration_type = 'REGULAR' THEN
  tcs := finance.fin_withholding_at('GST_TCS', booked_day, b.created_at);
  IF tcs.id IS NULL THEN RAISE EXCEPTION 'approved TCS rate required' USING ERRCODE='55000'; END IF;
  tcs_amt := finance.fin_round_half_up(t.taxable_minor::numeric * tcs.rate_bps, 10000);
 END IF;
 IF finance.fin_switch('TDS_DEDUCTION') THEN
  tds := finance.fin_withholding_at('INCOME_TAX_TDS', booked_day, b.created_at);
  IF tds.id IS NULL THEN RAISE EXCEPTION 'approved TDS rate required' USING ERRCODE='55000'; END IF;
  tds_amt := finance.fin_round_half_up(b.total_minor::numeric * tds.rate_bps, 10000);
 END IF;
 owner_net := b.total_minor - commission - ct.cgst_minor - ct.sgst_minor - ct.igst_minor - tcs_amt - tds_amt;
 IF owner_net < 0 THEN RAISE EXCEPTION 'deductions exceed the booking amount' USING ERRCODE='22023'; END IF;

 INSERT INTO finance.booking_financial_snapshots(organization_id, booking_id, payment_id, booked_at, supply_date, gross_minor,
   pricing_mode, supplier_registration_id, supplier_registration_type, supplier_state_code, place_of_supply_code, supply_regime,
   supply_rate_version_id, supply_rate_bps, taxable_minor, cgst_minor, sgst_minor, igst_minor,
   commission_version_id, commission_basis, commission_base_minor, commission_minor, platform_profile_id, commission_regime,
   commission_rate_version_id, commission_rate_bps, commission_cgst_minor, commission_sgst_minor, commission_igst_minor,
   tcs_rate_id, tcs_minor, tds_rate_id, tds_minor, owner_net_minor, policy)
 VALUES (p_org, p_booking, pay, b.created_at, booked_day, b.total_minor,
   reg.pricing_mode, reg.id, reg.registration_type, reg_state, ground_state, regime,
   rate.id, rate_bps, t.taxable_minor, t.cgst_minor, t.sgst_minor, t.igst_minor,
   cv.id, cv.basis, base_amount, commission, pp.id, cregime,
   crate.id, crate_bps, ct.cgst_minor, ct.sgst_minor, ct.igst_minor,
   tcs.id, tcs_amt, tds.id, tds_amt, owner_net,
   (SELECT jsonb_object_agg(code, enabled) FROM finance.policy_switches))
 RETURNING id INTO snap;

 INSERT INTO finance.commissions(id, organization_id, booking_id, rule_id, amount_minor, snapshot_id, agreement_version_id)
 VALUES (gen_random_uuid(), p_org, p_booking, NULL, commission, snap, cv.id);
 INSERT INTO finance.tax_lines(id, organization_id, booking_id, tax_category_id, taxable_minor, tax_minor, snapshot_id, subject, component, rate_bps, rate_version_id)
 SELECT gen_random_uuid(), p_org, p_booking, x.category, x.taxable, x.tax, snap, x.subject, x.component, x.rate, x.version
 FROM (VALUES
   (reg.supply_tax_category_id, t.taxable_minor, t.cgst_minor, 'SUPPLY', 'CGST', rate_bps / 2, rate.id),
   (reg.supply_tax_category_id, t.taxable_minor, t.sgst_minor, 'SUPPLY', 'SGST', rate_bps / 2, rate.id),
   (reg.supply_tax_category_id, t.taxable_minor, t.igst_minor, 'SUPPLY', 'IGST', rate_bps, rate.id),
   (cv.commission_tax_category_id, commission, ct.cgst_minor, 'COMMISSION', 'CGST', crate_bps / 2, crate.id),
   (cv.commission_tax_category_id, commission, ct.sgst_minor, 'COMMISSION', 'SGST', crate_bps / 2, crate.id),
   (cv.commission_tax_category_id, commission, ct.igst_minor, 'COMMISSION', 'IGST', crate_bps, crate.id)
 ) x(category, taxable, tax, subject, component, rate, version)
 WHERE x.tax > 0;
 PERFORM finance.fin_log(p_org, 'SNAPSHOT', snap, 'COMPUTED', 'DATABASE_LOGIN', NULL,
   jsonb_build_object('bookingId', p_booking, 'commissionMinor', commission, 'ownerNetMinor', owner_net));
 RETURN snap;
END $$;

-- Customer booking invoice, issued by the ground owner (the supplier) to the customer.
CREATE FUNCTION finance.fin_issue_booking_invoice(p_org uuid, p_booking uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s finance.booking_financial_snapshots; snap_id uuid; reg organization.tax_registrations; inv uuid; fy text; n int; customer text; sac text;
BEGIN
 SELECT id INTO inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = p_booking AND document_kind = 'CUSTOMER_BOOKING';
 IF inv IS NOT NULL THEN RETURN inv; END IF;
 -- Snapshot first, in its own statement: a row it inserts is invisible to a query that was already running.
 snap_id := finance.fin_snapshot_booking(p_org, p_booking);
 SELECT * INTO s FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND id = snap_id;
 PERFORM pg_advisory_xact_lock(hashtextextended('finance.invoice:CUSTOMER_BOOKING:' || p_booking::text, 0));
 SELECT id INTO inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = p_booking AND document_kind = 'CUSTOMER_BOOKING';
 IF inv IS NOT NULL THEN RETURN inv; END IF;
 SELECT * INTO STRICT reg FROM organization.tax_registrations WHERE organization_id = p_org AND id = s.supplier_registration_id;
 SELECT u.display_name INTO customer FROM reservation.bookings b JOIN iam.users u ON u.id = b.user_id WHERE b.organization_id = p_org AND b.id = p_booking;
 SELECT sac_code INTO sac FROM finance.tax_rate_versions WHERE id = s.supply_rate_version_id;
 fy := finance.fin_financial_year(s.supply_date);
 n := finance.fin_next_number('ORG:' || p_org, 'INVOICE', fy);
 inv := gen_random_uuid();
 INSERT INTO finance.invoices(id, organization_id, booking_id, invoice_number, total_minor, issued_at, document_kind, snapshot_id,
   supplier_key, financial_year, sequence_number, supplier_legal_name, supplier_gstin, supplier_address, supplier_state_code,
   recipient_name, recipient_gstin, recipient_state_code, place_of_supply_code, tax_regime, pricing_mode,
   taxable_minor, cgst_minor, sgst_minor, igst_minor, rate_bps, issued_by)
 VALUES (inv, p_org, p_booking, finance.fin_document_number(reg.invoice_series, fy, n), s.gross_minor, clock_timestamp(), 'CUSTOMER_BOOKING', s.id,
   'ORG:' || p_org, fy, n, reg.legal_name, reg.gstin, reg.address_line, s.supplier_state_code,
   COALESCE(customer, 'Customer'), NULL, s.place_of_supply_code, s.place_of_supply_code, s.supply_regime, s.pricing_mode,
   s.taxable_minor, s.cgst_minor, s.sgst_minor, s.igst_minor, s.supply_rate_bps, session_user);
 INSERT INTO finance.invoice_lines(id, organization_id, invoice_id, description, amount_minor, line_number, sac_code, taxable_minor, rate_bps, cgst_minor, sgst_minor, igst_minor)
 VALUES (gen_random_uuid(), p_org, inv, 'Cricket ground booking (full ground)', s.gross_minor, 1, sac, s.taxable_minor, s.supply_rate_bps, s.cgst_minor, s.sgst_minor, s.igst_minor);
 PERFORM finance.fin_log(p_org, 'INVOICE', inv, 'ISSUED', 'DATABASE_LOGIN', NULL, jsonb_build_object('kind', 'CUSTOMER_BOOKING', 'bookingId', p_booking));
 RETURN inv;
END $$;

-- Platform commission invoice, issued by the platform to the ground owner. NULL when no commission.
CREATE FUNCTION finance.fin_issue_commission_invoice(p_org uuid, p_booking uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s finance.booking_financial_snapshots; snap_id uuid; reg organization.tax_registrations; pp finance.platform_tax_profiles;
        inv uuid; fy text; n int; sac text; total bigint; key text;
BEGIN
 SELECT id INTO inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = p_booking AND document_kind = 'PLATFORM_COMMISSION';
 IF inv IS NOT NULL THEN RETURN inv; END IF;
 -- Snapshot first, in its own statement: a row it inserts is invisible to a query that was already running.
 snap_id := finance.fin_snapshot_booking(p_org, p_booking);
 SELECT * INTO s FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND id = snap_id;
 IF s.commission_minor = 0 THEN RETURN NULL; END IF;
 IF s.platform_profile_id IS NULL THEN RAISE EXCEPTION 'platform tax profile required' USING ERRCODE='55000'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('finance.invoice:PLATFORM_COMMISSION:' || p_booking::text, 0));
 SELECT id INTO inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = p_booking AND document_kind = 'PLATFORM_COMMISSION';
 IF inv IS NOT NULL THEN RETURN inv; END IF;
 SELECT * INTO STRICT reg FROM organization.tax_registrations WHERE organization_id = p_org AND id = s.supplier_registration_id;
 SELECT * INTO STRICT pp FROM finance.platform_tax_profiles WHERE id = s.platform_profile_id;
 SELECT sac_code INTO sac FROM finance.tax_rate_versions WHERE id = s.commission_rate_version_id;
 total := s.commission_minor + s.commission_cgst_minor + s.commission_sgst_minor + s.commission_igst_minor;
 key := 'PLATFORM:' || pp.gstin;
 fy := finance.fin_financial_year(finance.fin_ist_date(clock_timestamp()));
 n := finance.fin_next_number(key, 'INVOICE', fy);
 inv := gen_random_uuid();
 INSERT INTO finance.invoices(id, organization_id, booking_id, invoice_number, total_minor, issued_at, document_kind, snapshot_id,
   supplier_key, financial_year, sequence_number, supplier_legal_name, supplier_gstin, supplier_address, supplier_state_code,
   recipient_name, recipient_gstin, recipient_state_code, place_of_supply_code, tax_regime, pricing_mode,
   taxable_minor, cgst_minor, sgst_minor, igst_minor, rate_bps, issued_by)
 VALUES (inv, p_org, p_booking, finance.fin_document_number(pp.invoice_series, fy, n), total, clock_timestamp(), 'PLATFORM_COMMISSION', s.id,
   key, fy, n, pp.legal_name, pp.gstin, pp.address_line, finance.fin_state_code(pp.state_id),
   reg.legal_name, reg.gstin, s.supplier_state_code, s.supplier_state_code, s.commission_regime, 'EXCLUSIVE',
   s.commission_minor, s.commission_cgst_minor, s.commission_sgst_minor, s.commission_igst_minor, s.commission_rate_bps, session_user);
 INSERT INTO finance.invoice_lines(id, organization_id, invoice_id, description, amount_minor, line_number, sac_code, taxable_minor, rate_bps, cgst_minor, sgst_minor, igst_minor)
 VALUES (gen_random_uuid(), p_org, inv, 'Platform commission for booking ' || left(p_booking::text, 8), total, 1, sac,
   s.commission_minor, s.commission_rate_bps, s.commission_cgst_minor, s.commission_sgst_minor, s.commission_igst_minor);
 PERFORM finance.fin_log(p_org, 'INVOICE', inv, 'ISSUED', 'DATABASE_LOGIN', NULL, jsonb_build_object('kind', 'PLATFORM_COMMISSION', 'bookingId', p_booking));
 RETURN inv;
END $$;

-- Tax components of a note. Credit notes reverse the invoice proportionally on a cumulative basis,
-- so all credits together can never exceed the invoice and a full credit reverses it exactly.
CREATE FUNCTION finance.fin_note_split(p_inv finance.invoices, p_type text, p_amount bigint, p_prior_credit bigint)
RETURNS TABLE (taxable_minor bigint, cgst_minor bigint, sgst_minor bigint, igst_minor bigint)
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE c bigint; s bigint; i bigint;
BEGIN
 IF p_type = 'DEBIT' THEN
  RETURN QUERY SELECT * FROM finance.fin_tax_split(p_amount, p_inv.rate_bps, 'INCLUSIVE', p_inv.tax_regime); RETURN;
 END IF;
 c := trunc((p_prior_credit + p_amount)::numeric * p_inv.cgst_minor / p_inv.total_minor) - trunc(p_prior_credit::numeric * p_inv.cgst_minor / p_inv.total_minor);
 s := trunc((p_prior_credit + p_amount)::numeric * p_inv.sgst_minor / p_inv.total_minor) - trunc(p_prior_credit::numeric * p_inv.sgst_minor / p_inv.total_minor);
 i := trunc((p_prior_credit + p_amount)::numeric * p_inv.igst_minor / p_inv.total_minor) - trunc(p_prior_credit::numeric * p_inv.igst_minor / p_inv.total_minor);
 RETURN QUERY SELECT p_amount - c - s - i, c, s, i;
END $$;

-- Issues a numbered note against an invoice. Locks the invoice so concurrent notes cannot over-credit.
CREATE FUNCTION finance.fin_insert_note(p_org uuid, p_invoice uuid, p_type text, p_amount bigint, p_refund uuid,
  p_request uuid, p_reason text, p_status text) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE inv finance.invoices; prior_credit bigint; prior_debit bigint; split record; note uuid;
BEGIN
 SELECT * INTO inv FROM finance.invoices WHERE organization_id = p_org AND id = p_invoice AND document_kind IS NOT NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'invoice not found' USING ERRCODE='P0002'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('finance.notes:' || p_invoice::text, 0));
 IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'note amount must be positive' USING ERRCODE='22023'; END IF;
 SELECT COALESCE(sum(amount_minor) FILTER (WHERE note_type = 'CREDIT'), 0), COALESCE(sum(amount_minor) FILTER (WHERE note_type = 'DEBIT'), 0)
 INTO prior_credit, prior_debit FROM finance.credit_notes WHERE organization_id = p_org AND invoice_id = p_invoice;
 IF p_type = 'CREDIT' AND prior_credit + p_amount > inv.total_minor + prior_debit THEN
  RAISE EXCEPTION 'credit exceeds the invoice balance' USING ERRCODE='22023';
 END IF;
 SELECT * INTO split FROM finance.fin_note_split(inv, p_type, p_amount, prior_credit);
 note := gen_random_uuid();
 INSERT INTO finance.credit_notes(id, organization_id, invoice_id, refund_id, note_number, amount_minor, note_type, status, request_id,
   reason, taxable_minor, cgst_minor, sgst_minor, igst_minor, maker_role)
 VALUES (note, p_org, p_invoice, p_refund, NULL, p_amount, p_type, 'DRAFT', p_request, p_reason,
   split.taxable_minor, split.cgst_minor, split.sgst_minor, split.igst_minor, session_user);
 IF p_status = 'ISSUED' THEN PERFORM finance.fin_number_note(p_org, note, NULL); END IF;
 RETURN note;
END $$;

CREATE FUNCTION finance.fin_number_note(p_org uuid, p_note uuid, p_checker name) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE n finance.credit_notes; inv finance.invoices; fy text; num int; series text; doc text;
BEGIN
 SELECT * INTO STRICT n FROM finance.credit_notes WHERE organization_id = p_org AND id = p_note;
 SELECT * INTO STRICT inv FROM finance.invoices WHERE organization_id = p_org AND id = n.invoice_id;
 doc := CASE n.note_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END;
 series := CASE n.note_type WHEN 'CREDIT' THEN 'CRN' ELSE 'DBN' END;
 fy := finance.fin_financial_year(finance.fin_ist_date(clock_timestamp()));
 num := finance.fin_next_number(inv.supplier_key, doc, fy);
 UPDATE finance.credit_notes SET status = 'ISSUED', supplier_key = inv.supplier_key, financial_year = fy, sequence_number = num,
   note_number = finance.fin_document_number(series, fy, num), issued_at = clock_timestamp(), checker_role = p_checker
 WHERE organization_id = p_org AND id = p_note;
 PERFORM finance.fin_log(p_org, doc, p_note, 'ISSUED', 'DATABASE_LOGIN', NULL,
   jsonb_build_object('invoiceId', n.invoice_id, 'refundId', n.refund_id, 'amountMinor', n.amount_minor));
END $$;

-- Refund-driven credit notes, called by the refund ledger hook. One per refund per invoice.
CREATE FUNCTION finance.fin_issue_refund_notes(p_org uuid, p_refund uuid, p_commission_credit bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE booking uuid; amount bigint; customer_inv uuid; commission_inv uuid;
BEGIN
 SELECT po.booking_id, r.amount_minor INTO booking, amount FROM finance.refunds r
 JOIN finance.payment_allocations a ON (a.organization_id, a.payment_id) = (r.organization_id, r.payment_id)
 JOIN finance.payment_orders po ON (po.organization_id, po.id) = (a.organization_id, a.order_id)
 WHERE r.organization_id = p_org AND r.id = p_refund;
 SELECT id INTO customer_inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = booking AND document_kind = 'CUSTOMER_BOOKING';
 IF customer_inv IS NOT NULL AND NOT EXISTS (SELECT 1 FROM finance.credit_notes WHERE organization_id = p_org AND invoice_id = customer_inv AND refund_id = p_refund) THEN
  PERFORM finance.fin_insert_note(p_org, customer_inv, 'CREDIT', amount, p_refund, NULL, 'Refund to customer', 'ISSUED');
 END IF;
 SELECT id INTO commission_inv FROM finance.invoices WHERE organization_id = p_org AND booking_id = booking AND document_kind = 'PLATFORM_COMMISSION';
 IF commission_inv IS NOT NULL AND p_commission_credit > 0
    AND NOT EXISTS (SELECT 1 FROM finance.credit_notes WHERE organization_id = p_org AND invoice_id = commission_inv AND refund_id = p_refund) THEN
  PERFORM finance.fin_insert_note(p_org, commission_inv, 'CREDIT', p_commission_credit, p_refund, NULL, 'Commission reversed on refund', 'ISSUED');
 END IF;
END $$;

-- 9. Ledger integration (replaces Checkpoint 3 functions where noted).
CREATE OR REPLACE FUNCTION finance.ledger_seed_accounts(o uuid) RETURNS void
LANGUAGE sql SET search_path=pg_catalog AS $$
    INSERT INTO finance.accounts (organization_id, id, code, name, account_type)
    SELECT o, gen_random_uuid(), chart.code, chart.label, chart.kind
    FROM (VALUES ('GATEWAY_CLEARING','Gateway clearing','ASSET'),
                 ('BANK','Bank','ASSET'),
                 ('CUSTOMER_ADVANCE','Customer advance','LIABILITY'),
                 ('OWNER_PAYABLE','Owner payable','LIABILITY'),
                 ('REFUND_PAYABLE','Refund payable','LIABILITY'),
                 ('GST_OUTPUT_CGST','Output CGST on commission','LIABILITY'),
                 ('GST_OUTPUT_SGST','Output SGST on commission','LIABILITY'),
                 ('GST_OUTPUT_IGST','Output IGST on commission','LIABILITY'),
                 ('GST_TCS_PAYABLE','GST TCS payable','LIABILITY'),
                 ('TDS_PAYABLE','Income-tax TDS payable','LIABILITY'),
                 ('COMMISSION_REVENUE','Commission revenue','REVENUE'),
                 ('GATEWAY_FEE','Gateway fees','EXPENSE'),
                 ('RECONCILIATION_EXPENSE','Reconciliation expense','EXPENSE'),
                 ('RETAINED_EARNINGS','Retained earnings','EQUITY')) AS chart(code,label,kind)
    ON CONFLICT (organization_id,code) DO NOTHING
$$;
-- Tenants that already opened a ledger period get the new accounts.
SELECT finance.ledger_seed_accounts(o) FROM (SELECT DISTINCT organization_id AS o FROM finance.ledger_periods) t;

-- Defect fix (Checkpoint 3): entry dates used the UTC day, so 00:00-05:30 IST postings fell on the
-- previous day (and, on 1 April, the previous financial year). Use the India calendar day.
CREATE OR REPLACE FUNCTION finance.ledger_capture_hook() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM finance.ledger_periods WHERE organization_id=NEW.organization_id) THEN
        IF NEW.amount_minor <= 0 OR NOT EXISTS (
            SELECT 1 FROM finance.payments WHERE organization_id=NEW.organization_id AND id=NEW.payment_id
              AND currency='INR' AND captured_minor=NEW.amount_minor
        ) THEN RAISE EXCEPTION 'capture allocation mismatch' USING ERRCODE='22023'; END IF;
        PERFORM finance.ledger_write(NEW.organization_id,'capture:'||NEW.payment_id,
            (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date,
            jsonb_build_object('GATEWAY_CLEARING',NEW.amount_minor,'CUSTOMER_ADVANCE',-NEW.amount_minor),
            NEW.payment_id,NULL);
    END IF;
    RETURN NEW;
END $$;

-- Completion with a snapshot: commission, GST on commission, withholding and owner payable.
-- Shares the 'completion:<payment>' event with the Checkpoint 3 function, so a payment completes once.
CREATE FUNCTION finance.fin_recognize_completion(p_org uuid, p_booking uuid, p_effective date) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s finance.booking_financial_snapshots; snap_id uuid; lines jsonb; entry uuid; refunded bigint;
BEGIN
 IF NOT (finance.ledger_open_at(p_org, p_effective)).recognize_on_completion THEN
  RAISE EXCEPTION 'completion recognition disabled' USING ERRCODE='55000';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM reservation.bookings WHERE organization_id = p_org AND id = p_booking AND status = 'COMPLETED') THEN
  RAISE EXCEPTION 'booking is not completed' USING ERRCODE='55000';
 END IF;
 -- Snapshot first, in its own statement: a row it inserts is invisible to a query that was already running.
 snap_id := finance.fin_snapshot_booking(p_org, p_booking);
 SELECT * INTO s FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND id = snap_id;
 SELECT refunded_minor INTO refunded FROM finance.payments WHERE organization_id = p_org AND id = s.payment_id FOR UPDATE;
 IF refunded <> 0 THEN RAISE EXCEPTION 'completion requires an unrefunded payment' USING ERRCODE='55000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM finance.journals WHERE organization_id = p_org AND ledger_event = 'capture:' || s.payment_id
                AND posted AND entry_date <= p_effective) THEN
  RAISE EXCEPTION 'completion requires a posted capture' USING ERRCODE='55000';
 END IF;
 lines := jsonb_strip_nulls(jsonb_build_object(
   'CUSTOMER_ADVANCE', s.gross_minor,
   'COMMISSION_REVENUE', NULLIF(-s.commission_minor, 0),
   'GST_OUTPUT_CGST', NULLIF(-s.commission_cgst_minor, 0),
   'GST_OUTPUT_SGST', NULLIF(-s.commission_sgst_minor, 0),
   'GST_OUTPUT_IGST', NULLIF(-s.commission_igst_minor, 0),
   'GST_TCS_PAYABLE', NULLIF(-s.tcs_minor, 0),
   'TDS_PAYABLE', NULLIF(-s.tds_minor, 0),
   'OWNER_PAYABLE', NULLIF(-s.owner_net_minor, 0)));
 entry := finance.ledger_write(p_org, 'completion:' || s.payment_id, p_effective, lines, s.payment_id, NULL);
 PERFORM finance.fin_issue_commission_invoice(p_org, p_booking);
 RETURN entry;
END $$;

-- The Checkpoint 3 rule-based completion must not bypass a booking's snapshot.
CREATE OR REPLACE FUNCTION finance.ledger_recognize_completion(o uuid, payment uuid, rule uuid, effective date) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE gross bigint; fee bigint; rate integer; lines jsonb; entry uuid;
BEGIN
    IF EXISTS (SELECT 1 FROM finance.booking_financial_snapshots WHERE organization_id=o AND payment_id=payment) THEN
        RAISE EXCEPTION 'booking has a financial snapshot; use finance.fin_recognize_completion' USING ERRCODE='55000';
    END IF;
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
      AND effective_at<=effective::timestamp AT TIME ZONE 'Asia/Kolkata'
      AND (expires_at IS NULL OR expires_at>effective::timestamp AT TIME ZONE 'Asia/Kolkata');
    IF NOT FOUND THEN RAISE EXCEPTION 'effective tenant commission rule required' USING ERRCODE='22023'; END IF;
    fee := trunc((gross::numeric * rate + 5000) / 10000)::bigint;
    lines := jsonb_build_object('CUSTOMER_ADVANCE',gross);
    IF fee > 0 THEN lines := lines || jsonb_build_object('COMMISSION_REVENUE',-fee); END IF;
    IF gross > fee THEN lines := lines || jsonb_build_object('OWNER_PAYABLE',fee-gross); END IF;
    RETURN finance.ledger_write(o,'completion:'||payment,effective,lines,payment,NULL);
END $$;

-- Refund posting. Before completion: the customer advance is reduced. After completion: every credit
-- line of the completion entry (commission, its GST, TCS, TDS) is reversed in proportion, using
-- cumulative truncation so repeated partial refunds never over-reverse; the owner payable takes the rest.
-- Defect fixes: India-time entry date, and a replayed PROCESSED event returns without reposting.
CREATE OR REPLACE FUNCTION finance.ledger_refund_hook() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE p finance.payments; amount bigint; prior bigint; completion uuid; lines jsonb; component bigint; reversed bigint := 0;
        commission_credit bigint := 0; c record;
BEGIN
    IF NEW.status IS DISTINCT FROM 'PROCESSED' THEN RETURN NEW; END IF;
    IF TG_OP='UPDATE' AND OLD.status IS NOT DISTINCT FROM 'PROCESSED' THEN RETURN NEW; END IF;
    IF NOT EXISTS (SELECT 1 FROM finance.ledger_periods WHERE organization_id=NEW.organization_id) THEN RETURN NEW; END IF;
    IF EXISTS (SELECT 1 FROM finance.journals WHERE organization_id=NEW.organization_id AND ledger_event='refund:'||NEW.refund_id) THEN
        RETURN NEW;
    END IF;
    SELECT r.amount_minor INTO STRICT amount FROM finance.refunds r WHERE r.organization_id=NEW.organization_id AND r.id=NEW.refund_id;
    SELECT pay.* INTO STRICT p FROM finance.payments pay JOIN finance.refunds r ON (pay.organization_id,pay.id)=(r.organization_id,r.payment_id)
    WHERE r.organization_id=NEW.organization_id AND r.id=NEW.refund_id FOR UPDATE OF pay;
    IF NOT EXISTS (SELECT 1 FROM finance.journals WHERE organization_id=NEW.organization_id AND ledger_event='capture:'||p.id AND posted) THEN
        RAISE EXCEPTION 'refund requires a posted capture' USING ERRCODE='55000';
    END IF;
    SELECT coalesce(-sum(l.signed_minor),0) INTO prior
    FROM finance.journals j JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id)
    WHERE j.organization_id=NEW.organization_id AND j.source_payment_id=p.id AND j.posted
      AND j.ledger_event LIKE 'refund:%' AND l.account_code='GATEWAY_CLEARING';
    IF amount>p.captured_minor-prior THEN RAISE EXCEPTION 'refund exceeds posted capture' USING ERRCODE='22023'; END IF;
    SELECT id INTO completion FROM finance.journals WHERE organization_id=NEW.organization_id AND ledger_event='completion:'||p.id AND posted;
    lines := jsonb_build_object('GATEWAY_CLEARING',-amount);
    IF completion IS NOT NULL THEN
        FOR c IN SELECT account_code, -signed_minor AS credit FROM finance.journal_lines
                 WHERE organization_id=NEW.organization_id AND journal_id=completion AND signed_minor<0 AND account_code<>'OWNER_PAYABLE'
                 ORDER BY account_code LOOP
            component := trunc((prior+amount)::numeric*c.credit/p.captured_minor)::bigint - trunc(prior::numeric*c.credit/p.captured_minor)::bigint;
            IF component>0 THEN
                lines := lines || jsonb_build_object(c.account_code,component);
                reversed := reversed + component;
                IF c.account_code IN ('COMMISSION_REVENUE','GST_OUTPUT_CGST','GST_OUTPUT_SGST','GST_OUTPUT_IGST') THEN
                    commission_credit := commission_credit + component;
                END IF;
            END IF;
        END LOOP;
        IF amount>reversed THEN lines := lines || jsonb_build_object('OWNER_PAYABLE',amount-reversed); END IF;
    ELSE
        lines := lines || jsonb_build_object('CUSTOMER_ADVANCE',amount);
    END IF;
    PERFORM finance.ledger_write(NEW.organization_id,'refund:'||NEW.refund_id,
        (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date,lines,p.id,NULL);
    PERFORM finance.fin_issue_refund_notes(NEW.organization_id, NEW.refund_id, commission_credit);
    RETURN NEW;
END $$;

-- Manual notes on platform commission invoices: drafted by one login, approved and posted by another.
-- Customer booking invoices are credited only through refunds (debit notes on them need a payment flow).
CREATE FUNCTION finance.fin_draft_note(p_org uuid, p_invoice uuid, p_type text, p_amount bigint, p_request uuid, p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE existing uuid;
BEGIN
 PERFORM finance.ledger_require(p_org, 'MAKE');
 IF p_type NOT IN ('CREDIT','DEBIT') OR p_request IS NULL OR p_reason IS NULL THEN
  RAISE EXCEPTION 'note type, request id and reason are required' USING ERRCODE='22023';
 END IF;
 SELECT id INTO existing FROM finance.credit_notes WHERE organization_id = p_org AND request_id = p_request;
 IF existing IS NOT NULL THEN RETURN existing; END IF;
 IF NOT EXISTS (SELECT 1 FROM finance.invoices WHERE organization_id = p_org AND id = p_invoice AND document_kind = 'PLATFORM_COMMISSION') THEN
  RAISE EXCEPTION 'manual notes apply to platform commission invoices only' USING ERRCODE='22023';
 END IF;
 existing := finance.fin_insert_note(p_org, p_invoice, p_type, p_amount, NULL, p_request, p_reason, 'DRAFT');
 PERFORM finance.fin_log(p_org, CASE p_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END, existing, 'DRAFTED', 'DATABASE_LOGIN', NULL,
   jsonb_build_object('invoiceId', p_invoice, 'amountMinor', p_amount));
 RETURN existing;
END $$;

CREATE FUNCTION finance.fin_approve_note(p_org uuid, p_note uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n finance.credit_notes; lines jsonb; sign int;
BEGIN
 PERFORM finance.ledger_require(p_org, 'CHECK');
 SELECT * INTO n FROM finance.credit_notes WHERE organization_id = p_org AND id = p_note AND status = 'DRAFT' AND refund_id IS NULL FOR UPDATE;
 IF NOT FOUND OR n.maker_role = session_user THEN RAISE EXCEPTION 'draft missing or independent checker required' USING ERRCODE='42501'; END IF;
 PERFORM finance.fin_number_note(p_org, p_note, session_user);
 -- A credit note reduces commission and its output GST and adds to the owner payable; a debit note does the opposite.
 sign := CASE n.note_type WHEN 'CREDIT' THEN 1 ELSE -1 END;
 lines := jsonb_strip_nulls(jsonb_build_object(
   'COMMISSION_REVENUE', sign * n.taxable_minor,
   'GST_OUTPUT_CGST', NULLIF(sign * n.cgst_minor, 0),
   'GST_OUTPUT_SGST', NULLIF(sign * n.sgst_minor, 0),
   'GST_OUTPUT_IGST', NULLIF(sign * n.igst_minor, 0),
   'OWNER_PAYABLE', -sign * n.amount_minor));
 PERFORM finance.ledger_write(p_org, 'note:' || p_note, finance.fin_ist_date(clock_timestamp()), lines, NULL, NULL);
 RETURN p_note;
END $$;

-- 10. Read gateways.
-- Document as JSON (for the API and the PDF renderer).
CREATE FUNCTION finance.fin_document_json(p_org uuid, p_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE inv finance.invoices; n finance.credit_notes; lines jsonb;
BEGIN
 SELECT * INTO inv FROM finance.invoices WHERE organization_id = p_org AND id = p_id AND document_kind IS NOT NULL;
 IF FOUND THEN
  SELECT jsonb_agg(jsonb_build_object('lineNumber', l.line_number, 'description', l.description, 'sacCode', l.sac_code,
     'taxableMinor', l.taxable_minor, 'rateBps', l.rate_bps, 'cgstMinor', l.cgst_minor, 'sgstMinor', l.sgst_minor,
     'igstMinor', l.igst_minor, 'amountMinor', l.amount_minor) ORDER BY l.line_number) INTO lines
  FROM finance.invoice_lines l WHERE l.organization_id = p_org AND l.invoice_id = p_id;
  RETURN jsonb_build_object('id', inv.id, 'organizationId', inv.organization_id, 'documentType', 'INVOICE', 'kind', inv.document_kind,
   'number', inv.invoice_number, 'financialYear', inv.financial_year, 'issuedAt', inv.issued_at, 'bookingId', inv.booking_id,
   'statutory', inv.statutory, 'currency', 'INR',
   'supplier', jsonb_build_object('name', inv.supplier_legal_name, 'gstin', inv.supplier_gstin, 'address', inv.supplier_address, 'stateCode', inv.supplier_state_code),
   'recipient', jsonb_build_object('name', inv.recipient_name, 'gstin', inv.recipient_gstin, 'stateCode', inv.recipient_state_code),
   'placeOfSupply', inv.place_of_supply_code, 'taxRegime', inv.tax_regime, 'pricingMode', inv.pricing_mode,
   'totals', jsonb_build_object('taxableMinor', inv.taxable_minor, 'cgstMinor', inv.cgst_minor, 'sgstMinor', inv.sgst_minor,
     'igstMinor', inv.igst_minor, 'totalMinor', inv.total_minor),
   'lines', COALESCE(lines, '[]'::jsonb),
   'notes', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'type', c.note_type, 'number', c.note_number, 'amountMinor', c.amount_minor,
     'issuedAt', c.issued_at) ORDER BY c.issued_at) FROM finance.credit_notes c WHERE c.organization_id = p_org AND c.invoice_id = p_id AND c.status = 'ISSUED'), '[]'::jsonb));
 END IF;
 SELECT * INTO n FROM finance.credit_notes WHERE organization_id = p_org AND id = p_id AND status = 'ISSUED';
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT * INTO STRICT inv FROM finance.invoices WHERE organization_id = p_org AND id = n.invoice_id;
 RETURN jsonb_build_object('id', n.id, 'organizationId', n.organization_id, 'documentType', CASE n.note_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END,
   'kind', inv.document_kind, 'number', n.note_number, 'financialYear', n.financial_year, 'issuedAt', n.issued_at, 'bookingId', inv.booking_id,
   'statutory', n.statutory, 'currency', 'INR', 'reason', n.reason,
   'original', jsonb_build_object('id', inv.id, 'number', inv.invoice_number, 'issuedAt', inv.issued_at),
   'supplier', jsonb_build_object('name', inv.supplier_legal_name, 'gstin', inv.supplier_gstin, 'address', inv.supplier_address, 'stateCode', inv.supplier_state_code),
   'recipient', jsonb_build_object('name', inv.recipient_name, 'gstin', inv.recipient_gstin, 'stateCode', inv.recipient_state_code),
   'placeOfSupply', inv.place_of_supply_code, 'taxRegime', inv.tax_regime, 'pricingMode', inv.pricing_mode,
   'totals', jsonb_build_object('taxableMinor', n.taxable_minor, 'cgstMinor', n.cgst_minor, 'sgstMinor', n.sgst_minor,
     'igstMinor', n.igst_minor, 'totalMinor', n.amount_minor),
   'lines', jsonb_build_array(jsonb_build_object('lineNumber', 1, 'description', n.reason, 'sacCode', (SELECT sac_code FROM finance.invoice_lines WHERE organization_id = p_org AND invoice_id = inv.id AND line_number = 1),
     'taxableMinor', n.taxable_minor, 'rateBps', inv.rate_bps, 'cgstMinor', n.cgst_minor, 'sgstMinor', n.sgst_minor, 'igstMinor', n.igst_minor, 'amountMinor', n.amount_minor)),
   'notes', '[]'::jsonb);
END $$;

-- Admin (admin web session). Every function checks the permission in the database.
CREATE FUNCTION operations.admin_finance_documents(p_org uuid, p_kind text, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view'); r daterange := operations.admin_range(p_from, p_to, 30, 366);
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0); result jsonb;
BEGIN
 IF p_org IS NULL THEN RAISE EXCEPTION 'organization required' USING ERRCODE='22023'; END IF;
 IF p_kind IS NOT NULL AND p_kind NOT IN ('CUSTOMER_BOOKING','PLATFORM_COMMISSION','CREDIT_NOTE','DEBIT_NOTE') THEN
  RAISE EXCEPTION 'invalid kind' USING ERRCODE='22023';
 END IF;
 WITH d AS (
   SELECT i.id, 'INVOICE'::text AS document_type, i.document_kind AS kind, i.invoice_number AS number, i.issued_at, i.booking_id,
          i.total_minor, i.taxable_minor, i.cgst_minor + i.sgst_minor + i.igst_minor AS tax_minor, NULL::uuid AS original_id
   FROM finance.invoices i WHERE i.organization_id = p_org AND i.document_kind IS NOT NULL
     AND i.issued_at >= finance.fin_ist_start(lower(r)) AND i.issued_at < finance.fin_ist_start(upper(r)) AND (p_kind IS NULL OR i.document_kind = p_kind)
   UNION ALL
   SELECT c.id, CASE c.note_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END, i.document_kind, c.note_number, c.issued_at, i.booking_id,
          c.amount_minor, c.taxable_minor, c.cgst_minor + c.sgst_minor + c.igst_minor, c.invoice_id
   FROM finance.credit_notes c JOIN finance.invoices i ON (i.organization_id, i.id) = (c.organization_id, c.invoice_id)
   WHERE c.organization_id = p_org AND c.status = 'ISSUED' AND c.issued_at >= finance.fin_ist_start(lower(r)) AND c.issued_at < finance.fin_ist_start(upper(r))
     AND (p_kind IS NULL OR p_kind = CASE c.note_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END)
 ), page AS (SELECT * FROM d ORDER BY issued_at DESC, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('organizationId', p_org, 'from', lower(r)::text, 'to', (upper(r) - 1)::text,
   'total', (SELECT count(*) FROM d), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'documentType', document_type, 'kind', kind, 'number', number,
      'issuedAt', operations.admin_ts(issued_at), 'bookingId', booking_id, 'totalMinor', total_minor, 'taxableMinor', taxable_minor,
      'taxMinor', tax_minor, 'originalId', original_id) ORDER BY issued_at DESC, id) FROM page), '[]'::jsonb)) INTO result;
 RETURN result;
END $$;

CREATE FUNCTION operations.admin_finance_document(p_org uuid, p_id uuid, p_download boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view'); doc jsonb;
BEGIN
 doc := finance.fin_document_json(p_org, p_id);
 IF doc IS NULL THEN RETURN NULL; END IF;
 PERFORM operations.admin_audit(a, CASE WHEN p_download THEN 'admin.finance_document_downloaded' ELSE 'admin.finance_document_viewed' END,
   'finance.' || lower(doc->>'documentType'), p_id, jsonb_build_object('organizationId', p_org));
 PERFORM finance.fin_log(p_org, doc->>'documentType', p_id, CASE WHEN p_download THEN 'DOWNLOADED' ELSE 'VIEWED' END, 'ADMIN', a, '{}'::jsonb);
 RETURN doc;
END $$;

-- GST summary for one organization: the owner's output tax on bookings (their liability, shown for
-- information) and the platform's output tax on commission, net of credit notes.
CREATE FUNCTION operations.admin_finance_tax_summary(p_org uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view'); r daterange := operations.admin_range(p_from, p_to, 30, 366); result jsonb;
BEGIN
 IF p_org IS NULL THEN RAISE EXCEPTION 'organization required' USING ERRCODE='22023'; END IF;
 WITH docs AS (
   SELECT i.document_kind AS kind, i.rate_bps, i.tax_regime, 1 AS sign, i.taxable_minor, i.cgst_minor, i.sgst_minor, i.igst_minor, i.total_minor
   FROM finance.invoices i WHERE i.organization_id = p_org AND i.document_kind IS NOT NULL AND i.issued_at >= finance.fin_ist_start(lower(r)) AND i.issued_at < finance.fin_ist_start(upper(r))
   UNION ALL
   SELECT i.document_kind, i.rate_bps, i.tax_regime, CASE c.note_type WHEN 'CREDIT' THEN -1 ELSE 1 END,
          c.taxable_minor, c.cgst_minor, c.sgst_minor, c.igst_minor, c.amount_minor
   FROM finance.credit_notes c JOIN finance.invoices i ON (i.organization_id, i.id) = (c.organization_id, c.invoice_id)
   WHERE c.organization_id = p_org AND c.status = 'ISSUED' AND c.issued_at >= finance.fin_ist_start(lower(r)) AND c.issued_at < finance.fin_ist_start(upper(r))
 )
 SELECT jsonb_build_object('organizationId', p_org, 'from', lower(r)::text, 'to', (upper(r) - 1)::text, 'currency', 'INR',
   'basis', 'Specimen documents issued in the period, net of credit notes and plus debit notes. Not a GST return.',
   'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', kind, 'rateBps', rate_bps, 'regime', tax_regime,
      'taxableMinor', taxable, 'cgstMinor', cgst, 'sgstMinor', sgst, 'igstMinor', igst, 'totalMinor', total) ORDER BY kind, rate_bps, tax_regime)
     FROM (SELECT kind, rate_bps, tax_regime, sum(sign * taxable_minor) taxable, sum(sign * cgst_minor) cgst, sum(sign * sgst_minor) sgst,
                  sum(sign * igst_minor) igst, sum(sign * total_minor) total FROM docs GROUP BY kind, rate_bps, tax_regime) g), '[]'::jsonb)
 ) INTO result;
 RETURN result;
END $$;

CREATE FUNCTION operations.admin_finance_commissions(p_org uuid, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('finance:view'); r daterange := operations.admin_range(p_from, p_to, 30, 366);
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0); result jsonb;
BEGIN
 IF p_org IS NULL THEN RAISE EXCEPTION 'organization required' USING ERRCODE='22023'; END IF;
 WITH s AS (SELECT * FROM finance.booking_financial_snapshots WHERE organization_id = p_org AND supply_date >= lower(r) AND supply_date < upper(r)),
 page AS (SELECT * FROM s ORDER BY supply_date DESC, booking_id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('organizationId', p_org, 'from', lower(r)::text, 'to', (upper(r) - 1)::text,
   'total', (SELECT count(*) FROM s), 'limit', lim, 'offset', off,
   'totals', (SELECT jsonb_build_object('grossMinor', COALESCE(sum(gross_minor), 0), 'commissionMinor', COALESCE(sum(commission_minor), 0),
      'commissionTaxMinor', COALESCE(sum(commission_cgst_minor + commission_sgst_minor + commission_igst_minor), 0),
      'tcsMinor', COALESCE(sum(tcs_minor), 0), 'tdsMinor', COALESCE(sum(tds_minor), 0), 'ownerNetMinor', COALESCE(sum(owner_net_minor), 0)) FROM s),
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('bookingId', booking_id, 'supplyDate', supply_date, 'grossMinor', gross_minor,
      'taxableMinor', taxable_minor, 'supplyTaxMinor', cgst_minor + sgst_minor + igst_minor, 'commissionBasis', commission_basis,
      'commissionMinor', commission_minor, 'commissionTaxMinor', commission_cgst_minor + commission_sgst_minor + commission_igst_minor,
      'tcsMinor', tcs_minor, 'tdsMinor', tds_minor, 'ownerNetMinor', owner_net_minor, 'agreementVersionId', commission_version_id)
      ORDER BY supply_date DESC, booking_id) FROM page), '[]'::jsonb)) INTO result;
 RETURN result;
END $$;

-- Customers (mobile session, app.actor_id): their own booking's customer invoice and its credit notes.
CREATE FUNCTION finance.tx_customer_documents(p_booking uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid := reservation.tx_actor(); org uuid;
BEGIN
 SELECT organization_id INTO org FROM reservation.bookings WHERE id = p_booking AND user_id = actor;
 IF org IS NULL THEN RETURN NULL; END IF;
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'documentType', d.t, 'number', d.number, 'issuedAt', d.issued_at, 'totalMinor', d.total)
                                  ORDER BY d.issued_at)
   FROM (SELECT i.id, 'INVOICE' t, i.invoice_number number, i.issued_at, i.total_minor total FROM finance.invoices i
         WHERE i.organization_id = org AND i.booking_id = p_booking AND i.document_kind = 'CUSTOMER_BOOKING'
         UNION ALL
         SELECT c.id, 'CREDIT_NOTE', c.note_number, c.issued_at, c.amount_minor FROM finance.credit_notes c
         JOIN finance.invoices i ON (i.organization_id, i.id) = (c.organization_id, c.invoice_id)
         WHERE c.organization_id = org AND i.booking_id = p_booking AND i.document_kind = 'CUSTOMER_BOOKING' AND c.status = 'ISSUED') d), '[]'::jsonb);
END $$;

CREATE FUNCTION finance.tx_customer_document(p_booking uuid, p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid := reservation.tx_actor(); org uuid; doc jsonb;
BEGIN
 SELECT organization_id INTO org FROM reservation.bookings WHERE id = p_booking AND user_id = actor;
 IF org IS NULL THEN RETURN NULL; END IF;
 doc := finance.fin_document_json(org, p_id);
 IF doc IS NULL OR (doc->>'bookingId')::uuid <> p_booking OR doc->>'kind' <> 'CUSTOMER_BOOKING' THEN RETURN NULL; END IF;
 PERFORM finance.fin_log(org, doc->>'documentType', p_id, 'DOWNLOADED', 'CUSTOMER', actor, '{}'::jsonb);
 RETURN doc;
END $$;

-- Ground owners (mobile session): documents of organizations where they are an active member.
CREATE FUNCTION finance.tx_owner_member(p_org uuid) RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid := reservation.tx_actor();
BEGIN
 IF NOT EXISTS (SELECT 1 FROM organization.members WHERE organization_id = p_org AND user_id = actor AND status = 'ACTIVE') THEN
  RAISE EXCEPTION 'not a member of this organization' USING ERRCODE='42501';
 END IF;
 RETURN actor;
END $$;

CREATE FUNCTION finance.tx_owner_documents(p_org uuid, p_from date, p_to date, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid := finance.tx_owner_member(p_org);
        t date := COALESCE(p_to, finance.fin_ist_date(clock_timestamp())); f date := COALESCE(p_from, t - 29);
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0); result jsonb;
BEGIN
 IF t < f OR t - f >= 366 THEN RAISE EXCEPTION 'invalid date range' USING ERRCODE='22023'; END IF;
 WITH d AS (
   SELECT i.id, 'INVOICE'::text AS document_type, i.document_kind AS kind, i.invoice_number AS number, i.issued_at, i.booking_id, i.total_minor
   FROM finance.invoices i WHERE i.organization_id = p_org AND i.document_kind IS NOT NULL AND i.issued_at >= finance.fin_ist_start(f) AND i.issued_at < finance.fin_ist_start(t + 1)
   UNION ALL
   SELECT c.id, CASE c.note_type WHEN 'CREDIT' THEN 'CREDIT_NOTE' ELSE 'DEBIT_NOTE' END, i.document_kind, c.note_number, c.issued_at, i.booking_id, c.amount_minor
   FROM finance.credit_notes c JOIN finance.invoices i ON (i.organization_id, i.id) = (c.organization_id, c.invoice_id)
   WHERE c.organization_id = p_org AND c.status = 'ISSUED' AND c.issued_at >= finance.fin_ist_start(f) AND c.issued_at < finance.fin_ist_start(t + 1)
 ), page AS (SELECT * FROM d ORDER BY issued_at DESC, id LIMIT lim OFFSET off)
 SELECT jsonb_build_object('organizationId', p_org, 'from', f::text, 'to', t::text, 'total', (SELECT count(*) FROM d), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'documentType', document_type, 'kind', kind, 'number', number,
     'issuedAt', issued_at, 'bookingId', booking_id, 'totalMinor', total_minor) ORDER BY issued_at DESC, id) FROM page), '[]'::jsonb)) INTO result;
 RETURN result;
END $$;

CREATE FUNCTION finance.tx_owner_document(p_org uuid, p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor uuid := finance.tx_owner_member(p_org); doc jsonb;
BEGIN
 doc := finance.fin_document_json(p_org, p_id);
 IF doc IS NULL THEN RETURN NULL; END IF;
 PERFORM finance.fin_log(p_org, doc->>'documentType', p_id, 'DOWNLOADED', 'OWNER', actor, '{}'::jsonb);
 RETURN doc;
END $$;

-- 11. Row-level security, ownership and grants.
DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['finance.policy_switches','organization.tax_registrations','finance.platform_tax_profiles','finance.tax_rate_versions',
   'finance.withholding_rates','finance.commission_agreements','finance.commission_agreement_versions','finance.place_of_supply_rules',
   'finance.booking_financial_snapshots','finance.document_sequences','finance.document_events'] LOOP
  EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
  EXECUTE format('ALTER TABLE %s FORCE ROW LEVEL SECURITY', t);
  EXECUTE format('REVOKE ALL ON %s FROM PUBLIC', t);
 END LOOP;
END $$;

GRANT USAGE ON SCHEMA finance, organization, reservation, master, iam, venue TO pitchgo_tax_owner;
GRANT SELECT ON finance.policy_switches, finance.platform_tax_profiles, finance.place_of_supply_rules, finance.payments,
  finance.payment_orders, finance.payment_allocations, finance.refunds, organization.organizations, organization.tax_registrations,
  organization.members, reservation.bookings, reservation.match_sessions, venue.playing_areas, venue.ground_addresses,
  master.cities, master.states, master.tax_categories, iam.users TO pitchgo_tax_owner;
GRANT SELECT, INSERT, UPDATE (approved_by, approved_at, effective_to) ON finance.tax_rate_versions, finance.withholding_rates,
  finance.commission_agreement_versions TO pitchgo_tax_owner;
GRANT SELECT, INSERT ON finance.commission_agreements TO pitchgo_tax_owner;
GRANT UPDATE (name) ON finance.commission_agreements TO pitchgo_tax_owner; -- row lock for version numbering only
GRANT UPDATE (approved_by, approved_at) ON finance.place_of_supply_rules TO pitchgo_tax_owner;
GRANT SELECT, INSERT ON finance.booking_financial_snapshots, finance.commissions, finance.tax_lines, finance.invoices,
  finance.invoice_lines, finance.document_events TO pitchgo_tax_owner;
GRANT SELECT, INSERT, UPDATE (status, note_number, sequence_number, financial_year, supplier_key, issued_at, checker_role)
  ON finance.credit_notes TO pitchgo_tax_owner;
GRANT SELECT, INSERT, UPDATE (last_number) ON finance.document_sequences TO pitchgo_tax_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['finance.policy_switches','organization.tax_registrations','finance.platform_tax_profiles','finance.tax_rate_versions',
   'finance.withholding_rates','finance.commission_agreements','finance.commission_agreement_versions','finance.place_of_supply_rules',
   'finance.booking_financial_snapshots','finance.document_sequences','finance.document_events','finance.commissions','finance.tax_lines',
   'finance.invoices','finance.invoice_lines','finance.credit_notes','finance.payments','finance.payment_orders','finance.payment_allocations',
   'finance.refunds','organization.organizations','organization.members','reservation.bookings','reservation.match_sessions',
   'venue.playing_areas','venue.ground_addresses','master.cities','master.states','master.tax_categories','iam.users'] LOOP
  EXECUTE format('CREATE POLICY tax_owner_all ON %s TO pitchgo_tax_owner USING (true) WITH CHECK (true)', t);
 END LOOP;
END $$;

-- The ledger owner (refund hook) reads snapshots and invoices; the admin owner reads documents.
GRANT SELECT ON finance.booking_financial_snapshots, finance.invoices, finance.credit_notes TO pitchgo_ledger_owner;
CREATE POLICY ledger_owner_snapshots ON finance.booking_financial_snapshots FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_invoices ON finance.invoices FOR SELECT TO pitchgo_ledger_owner USING (true);
CREATE POLICY ledger_owner_notes ON finance.credit_notes FOR SELECT TO pitchgo_ledger_owner USING (true);
GRANT SELECT ON finance.booking_financial_snapshots, finance.invoices, finance.invoice_lines, finance.credit_notes TO pitchgo_admin_owner;
CREATE POLICY admin_access_read ON finance.booking_financial_snapshots FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.invoices FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.invoice_lines FOR SELECT TO pitchgo_admin_owner USING (true);
CREATE POLICY admin_access_read ON finance.credit_notes FOR SELECT TO pitchgo_admin_owner USING (true);

ALTER FUNCTION finance.fin_propose_tax_rate(text,text,integer,date,date,text) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_propose_withholding(text,integer,date,date,text) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_propose_commission(uuid,text,integer,bigint,text,text,timestamptz,timestamptz) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_approve_config(text,uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_approve_place_of_supply(text) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_snapshot_booking(uuid,uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_issue_booking_invoice(uuid,uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_issue_commission_invoice(uuid,uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_issue_refund_notes(uuid,uuid,bigint) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_log(uuid,text,uuid,text,text,uuid,jsonb) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.fin_draft_note(uuid,uuid,text,bigint,uuid,text) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.tx_customer_documents(uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.tx_customer_document(uuid,uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.tx_owner_member(uuid) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.tx_owner_documents(uuid,date,date,int,int) OWNER TO pitchgo_tax_owner;
ALTER FUNCTION finance.tx_owner_document(uuid,uuid) OWNER TO pitchgo_tax_owner;
-- Approving a manual note posts to the ledger, so it belongs to the ledger owner.
ALTER FUNCTION finance.fin_approve_note(uuid,uuid) OWNER TO pitchgo_ledger_owner;
ALTER FUNCTION operations.admin_finance_documents(uuid,text,date,date,int,int) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_finance_document(uuid,uuid,boolean) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_finance_tax_summary(uuid,date,date) OWNER TO pitchgo_admin_owner;
ALTER FUNCTION operations.admin_finance_commissions(uuid,date,date,int,int) OWNER TO pitchgo_admin_owner;

DO $$
DECLARE signature regprocedure;
BEGIN
 FOR signature IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE (n.nspname='finance' AND (p.proname LIKE 'fin\_%' ESCAPE '\' OR p.proname LIKE 'tx\_customer\_%' ESCAPE '\'
          OR p.proname LIKE 'tx\_owner\_%' ESCAPE '\' OR p.proname = 'gstin_valid'))
      OR (n.nspname='operations' AND p.proname LIKE 'admin\_finance\_%' ESCAPE '\') LOOP
  EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', signature);
 END LOOP;
END $$;

-- Pure helpers are safe for everyone.
GRANT EXECUTE ON FUNCTION finance.gstin_valid(text), finance.fin_round_half_up(numeric,numeric), finance.fin_tax_split(bigint,integer,text,text),
  finance.fin_financial_year(date), finance.fin_ist_date(timestamptz), finance.fin_ist_start(date), finance.fin_document_number(text,text,integer) TO PUBLIC;
-- Owner roles call helpers that run as the caller.
GRANT EXECUTE ON FUNCTION finance.fin_switch(text), finance.fin_next_number(text,text,text), finance.fin_tax_rate_at(uuid,date,timestamptz),
  finance.fin_withholding_at(text,date,timestamptz), finance.fin_commission_at(uuid,timestamptz), finance.fin_registration_at(uuid,date,timestamptz),
  finance.fin_platform_at(date), finance.fin_state_code(uuid), finance.fin_note_split(finance.invoices,text,bigint,bigint),
  finance.fin_insert_note(uuid,uuid,text,bigint,uuid,uuid,text,text), finance.fin_number_note(uuid,uuid,name),
  finance.fin_document_json(uuid,uuid), finance.fin_log(uuid,text,uuid,text,text,uuid,jsonb),
  finance.fin_snapshot_booking(uuid,uuid), finance.fin_issue_commission_invoice(uuid,uuid)
  TO pitchgo_tax_owner, pitchgo_ledger_owner;
GRANT EXECUTE ON FUNCTION finance.fin_issue_refund_notes(uuid,uuid,bigint) TO pitchgo_ledger_owner;
GRANT EXECUTE ON FUNCTION finance.ledger_require(uuid,text) TO pitchgo_tax_owner;
GRANT EXECUTE ON FUNCTION reservation.tx_actor() TO pitchgo_tax_owner;
GRANT EXECUTE ON FUNCTION finance.fin_document_json(uuid,uuid), finance.fin_log(uuid,text,uuid,text,text,uuid,jsonb) TO pitchgo_admin_owner;
GRANT EXECUTE ON FUNCTION operations.admin_range(date,date,int,int), operations.ist_date(timestamptz) TO pitchgo_admin_owner;
-- Ledger owner writes the note posting.
GRANT UPDATE (status, note_number, sequence_number, financial_year, supplier_key, issued_at, checker_role) ON finance.credit_notes TO pitchgo_ledger_owner;
GRANT SELECT, INSERT, UPDATE (last_number) ON finance.document_sequences TO pitchgo_ledger_owner;
GRANT INSERT ON finance.document_events TO pitchgo_ledger_owner;
GRANT SELECT ON finance.policy_switches TO pitchgo_ledger_owner;
CREATE POLICY ledger_owner_note_update ON finance.credit_notes FOR UPDATE TO pitchgo_ledger_owner USING (true) WITH CHECK (true);
CREATE POLICY ledger_owner_sequences ON finance.document_sequences TO pitchgo_ledger_owner USING (true) WITH CHECK (true);
CREATE POLICY ledger_owner_events ON finance.document_events FOR INSERT TO pitchgo_ledger_owner WITH CHECK (true);
CREATE POLICY ledger_owner_switches ON finance.policy_switches FOR SELECT TO pitchgo_ledger_owner USING (true);

-- Configuration makers and checkers (database logins granted pitchgo_finance_config).
GRANT USAGE ON SCHEMA finance TO pitchgo_finance_config;
GRANT EXECUTE ON FUNCTION finance.fin_propose_tax_rate(text,text,integer,date,date,text), finance.fin_propose_withholding(text,integer,date,date,text),
  finance.fin_propose_commission(uuid,text,integer,bigint,text,text,timestamptz,timestamptz), finance.fin_approve_config(text,uuid),
  finance.fin_approve_place_of_supply(text) TO pitchgo_finance_config;
-- Ledger clients (maker/checker logins from Checkpoint 3) draft and approve manual notes.
GRANT EXECUTE ON FUNCTION finance.fin_draft_note(uuid,uuid,text,bigint,uuid,text), finance.fin_approve_note(uuid,uuid) TO pitchgo_ledger_client;

-- The runtime role reaches documents only through the gateways.
DO $$
BEGIN
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
  GRANT EXECUTE ON FUNCTION operations.admin_finance_documents(uuid,text,date,date,int,int), operations.admin_finance_document(uuid,uuid,boolean),
    operations.admin_finance_tax_summary(uuid,date,date), operations.admin_finance_commissions(uuid,date,date,int,int),
    finance.tx_customer_documents(uuid), finance.tx_customer_document(uuid,uuid),
    finance.tx_owner_documents(uuid,date,date,int,int), finance.tx_owner_document(uuid,uuid) TO pitchgo_app;
 END IF;
END $$;
