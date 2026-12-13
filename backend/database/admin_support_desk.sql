-- Migration 0038: admin web phase 10, customer support (ADM-083–089).
--
-- Gateways operations.support_* are SECURITY DEFINER, owned by pitchgo_engagement_owner (0037). Each starts with
-- iam.admin_require(permission): reads need support:view, writes need support:manage, and every write is audited
-- through operations.admin_audit.
--
-- Support tickets and disputes live in two new admin-owned tables. Admins log them: customers cannot open tickets
-- from the app (the mobile app reads none of this). Categories:
--   GENERAL, BOOKING_DISPUTE (a booking), PAYMENT_DISPUTE (a booking's payment order), GROUND_COMPLAINT (a ground).
-- A payment dispute records and tracks the disagreement and the amount in question. It never refunds, captures or
-- settles anything: this role has SELECT only on finance.payment_orders and no access to any other finance table.
-- Messages are append-only: internal notes, what the customer said, and replies the admin gave by phone or email
-- (logged here; nothing is sent from here). Status changes and assignments are logged as EVENT messages.
--
-- Review moderation (ADM-089): hide or restore an engagement.reviews row with a required reason. Restoring puts
-- back the status recorded when it was hidden. History comes from operations.audit_logs.
--
-- Errors: 42501 forbidden, P0002 not found, 55000 stale version or wrong state, 22023 invalid input.

-- 1. New tables -------------------------------------------------------------------------------
CREATE TABLE operations.support_tickets (
  id uuid NOT NULL,
  number bigint GENERATED ALWAYS AS IDENTITY,
  category text NOT NULL CHECK (category IN ('GENERAL','BOOKING_DISPUTE','PAYMENT_DISPUTE','GROUND_COMPLAINT')),
  subject text NOT NULL CHECK (length(subject) BETWEEN 3 AND 120),
  status text NOT NULL CHECK (status IN ('OPEN','IN_PROGRESS','WAITING_ON_CUSTOMER','RESOLVED','CLOSED')),
  priority text NOT NULL CHECK (priority IN ('LOW','NORMAL','HIGH','URGENT')),
  customer_id uuid REFERENCES iam.users(id),
  organization_id uuid REFERENCES organization.organizations(id),
  -- Booking and payment order are validated by the gateway, not by a foreign key, so no constraint is added
  -- to the lifecycle of reservation.* or finance.* rows.
  booking_id uuid,
  ground_id uuid,
  payment_order_id uuid,
  disputed_minor bigint CHECK (disputed_minor >= 0),
  resolution text CHECK (length(resolution) BETWEEN 3 AND 1000),
  assigned_to uuid REFERENCES iam.users(id),
  created_by uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL,
  updated_by uuid NOT NULL REFERENCES iam.users(id),
  updated_at timestamptz NOT NULL,
  resolved_at timestamptz,
  version integer NOT NULL CHECK (version > 0),
  PRIMARY KEY (id),
  UNIQUE (number),
  FOREIGN KEY (organization_id, ground_id) REFERENCES venue.grounds (organization_id, id),
  CHECK (category <> 'BOOKING_DISPUTE' OR booking_id IS NOT NULL),
  CHECK (category <> 'PAYMENT_DISPUTE' OR (booking_id IS NOT NULL AND payment_order_id IS NOT NULL)),
  CHECK (category <> 'GROUND_COMPLAINT' OR ground_id IS NOT NULL),
  CHECK (num_nulls(booking_id, ground_id, payment_order_id) = 3 OR organization_id IS NOT NULL),
  CHECK (disputed_minor IS NULL OR category = 'PAYMENT_DISPUTE'),
  CHECK ((status IN ('RESOLVED','CLOSED')) = (resolved_at IS NOT NULL AND resolution IS NOT NULL))
);
CREATE INDEX ix_support_tickets_open ON operations.support_tickets (category, status, updated_at);
CREATE INDEX ix_support_tickets_fk1 ON operations.support_tickets (customer_id);
CREATE INDEX ix_support_tickets_fk2 ON operations.support_tickets (organization_id, booking_id);
CREATE INDEX ix_support_tickets_fk3 ON operations.support_tickets (organization_id, ground_id);
CREATE INDEX ix_support_tickets_fk4 ON operations.support_tickets (assigned_to);
CREATE INDEX ix_support_tickets_fk5 ON operations.support_tickets (created_by);
CREATE INDEX ix_support_tickets_fk6 ON operations.support_tickets (updated_by);

CREATE TABLE operations.support_messages (
  id uuid NOT NULL,
  ticket_id uuid NOT NULL REFERENCES operations.support_tickets(id),
  kind text NOT NULL CHECK (kind IN ('NOTE','CUSTOMER','REPLY','EVENT')),
  body text NOT NULL CHECK (length(body) BETWEEN 1 AND 4000),
  author_id uuid NOT NULL REFERENCES iam.users(id),
  created_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE INDEX ix_support_messages_fk1 ON operations.support_messages (ticket_id, created_at);
CREATE INDEX ix_support_messages_fk2 ON operations.support_messages (author_id);

ALTER TABLE operations.support_tickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.support_tickets FORCE ROW LEVEL SECURITY;
ALTER TABLE operations.support_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.support_messages FORCE ROW LEVEL SECURITY;

-- 2. Privileges of the gateway owner (pitchgo_engagement_owner, 0037) -------------------------
GRANT USAGE ON SCHEMA reservation, finance TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(status, priority, assigned_to, resolution, updated_by, updated_at, resolved_at, version)
  ON operations.support_tickets TO pitchgo_engagement_owner;
GRANT SELECT, INSERT ON operations.support_messages TO pitchgo_engagement_owner;
GRANT USAGE ON SEQUENCE operations.support_tickets_number_seq TO pitchgo_engagement_owner;
GRANT SELECT, UPDATE(status) ON engagement.reviews TO pitchgo_engagement_owner;
GRANT SELECT ON reservation.bookings, reservation.match_sessions, venue.playing_areas, finance.payment_orders,
  operations.audit_logs TO pitchgo_engagement_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['operations.support_tickets','operations.support_messages','engagement.reviews'] LOOP
   EXECUTE format('CREATE POLICY engagement_owner_all ON %s FOR ALL TO pitchgo_engagement_owner USING (true) WITH CHECK (true)', t);
 END LOOP;
 FOREACH t IN ARRAY ARRAY['reservation.bookings','reservation.match_sessions','venue.playing_areas','finance.payment_orders',
   'operations.audit_logs'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity) THEN
     EXECUTE format('CREATE POLICY engagement_owner_read ON %s FOR SELECT TO pitchgo_engagement_owner USING (true)', t);
   END IF;
 END LOOP;
END $$;

GRANT EXECUTE ON FUNCTION iam.mask_email(text) TO pitchgo_engagement_owner;

-- 3. Helpers ---------------------------------------------------------------------------------
CREATE FUNCTION operations.support_ref(n bigint) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT 'SUP-' || lpad(n::text, 6, '0')
$$;

-- A booking as {id, ref, status, totalMinor, startsAt, endsAt, ground}.
CREATE FUNCTION operations.support_booking_json(p_org uuid, p_booking uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', b.id, 'ref', 'DEMO-' || b.id::text, 'status', b.status, 'totalMinor', b.total_minor,
   'startsAt', operations.admin_ts(lower(s.period)), 'endsAt', operations.admin_ts(upper(s.period)),
   'ground', jsonb_build_object('id', g.id, 'name', g.name))
 FROM reservation.bookings b
 LEFT JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 LEFT JOIN venue.playing_areas pa ON pa.organization_id = s.organization_id AND pa.id = s.area_id
 LEFT JOIN venue.grounds g ON g.organization_id = pa.organization_id AND g.id = pa.ground_id
 WHERE b.organization_id = p_org AND b.id = p_booking
$$;

CREATE FUNCTION operations.support_ticket_json(t operations.support_tickets) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', t.id, 'ref', operations.support_ref(t.number), 'version', t.version,
   'category', t.category, 'subject', t.subject, 'status', t.status, 'priority', t.priority,
   'customer', CASE WHEN t.customer_id IS NULL THEN NULL ELSE
     (SELECT jsonb_build_object('id', u.id, 'displayName', COALESCE(u.display_name, 'Customer')) FROM iam.users u WHERE u.id = t.customer_id) END,
   'booking', CASE WHEN t.booking_id IS NULL THEN NULL ELSE operations.support_booking_json(t.organization_id, t.booking_id) END,
   'ground', CASE WHEN t.ground_id IS NULL THEN NULL ELSE
     (SELECT jsonb_build_object('id', g.id, 'name', g.name) FROM venue.grounds g WHERE g.organization_id = t.organization_id AND g.id = t.ground_id) END,
   'payment', CASE WHEN t.payment_order_id IS NULL THEN NULL ELSE
     (SELECT jsonb_build_object('id', p.id, 'amountMinor', p.amount_minor, 'status', p.status, 'providerOrderId', p.provider_order_id)
      FROM finance.payment_orders p WHERE p.organization_id = t.organization_id AND p.id = t.payment_order_id) END,
   'disputedMinor', t.disputed_minor, 'resolution', t.resolution,
   'assignedTo', CASE WHEN t.assigned_to IS NULL THEN NULL ELSE
     (SELECT jsonb_build_object('id', u.id, 'displayName', u.display_name) FROM iam.users u WHERE u.id = t.assigned_to) END,
   'createdAt', operations.admin_ts(t.created_at), 'updatedAt', operations.admin_ts(t.updated_at),
   'resolvedAt', operations.admin_ts(t.resolved_at),
   'createdBy', (SELECT display_name FROM iam.users WHERE id = t.created_by),
   'messages', (SELECT count(*) FROM operations.support_messages m WHERE m.ticket_id = t.id AND m.kind <> 'EVENT'))
$$;

-- 4. Tickets and disputes (ADM-083–088) ----------------------------------------------------------

-- ADM-083.
CREATE FUNCTION operations.support_dashboard() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view');
BEGIN
 RETURN jsonb_build_object(
   'canManage', iam.admin_can(a, 'support:manage'),
   'byCategory', (SELECT jsonb_object_agg(c, jsonb_build_object(
        'open', (SELECT count(*) FROM operations.support_tickets t WHERE t.category = c AND t.status NOT IN ('RESOLVED','CLOSED')),
        'urgent', (SELECT count(*) FROM operations.support_tickets t WHERE t.category = c AND t.status NOT IN ('RESOLVED','CLOSED') AND t.priority IN ('HIGH','URGENT')),
        'resolved7d', (SELECT count(*) FROM operations.support_tickets t WHERE t.category = c AND t.resolved_at > clock_timestamp() - interval '7 days')))
      FROM unnest(ARRAY['GENERAL','BOOKING_DISPUTE','PAYMENT_DISPUTE','GROUND_COMPLAINT']) c),
   'byStatus', (SELECT jsonb_object_agg(s, (SELECT count(*) FROM operations.support_tickets t WHERE t.status = s))
      FROM unnest(ARRAY['OPEN','IN_PROGRESS','WAITING_ON_CUSTOMER','RESOLVED','CLOSED']) s),
   'unassigned', (SELECT count(*) FROM operations.support_tickets WHERE assigned_to IS NULL AND status NOT IN ('RESOLVED','CLOSED')),
   'mine', (SELECT count(*) FROM operations.support_tickets WHERE assigned_to = a AND status NOT IN ('RESOLVED','CLOSED')),
   'oldestOpenAt', (SELECT operations.admin_ts(min(created_at)) FROM operations.support_tickets WHERE status NOT IN ('RESOLVED','CLOSED')),
   'medianResolutionHours', (SELECT round((percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM resolved_at - created_at)) / 3600)::numeric, 1)
      FROM operations.support_tickets WHERE resolved_at > clock_timestamp() - interval '30 days'),
   'hiddenReviews', (SELECT count(*) FROM engagement.reviews WHERE status = 'HIDDEN'),
   'recent', COALESCE((SELECT jsonb_agg(operations.support_ticket_json(t) ORDER BY t.updated_at DESC, t.id)
      FROM (SELECT * FROM operations.support_tickets WHERE status NOT IN ('RESOLVED','CLOSED') ORDER BY updated_at DESC, id LIMIT 10) t), '[]'::jsonb));
END $$;

-- ADM-084, 086–088. p_view: OPEN (open, in progress, waiting), DONE (resolved, closed) or NULL. Searches are audited.
CREATE FUNCTION operations.support_tickets(p_category text, p_view text, p_query text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view');
        q text := NULLIF(btrim(COALESCE(p_query, '')), ''); pattern text;
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_category IS NOT NULL AND p_category NOT IN ('GENERAL','BOOKING_DISPUTE','PAYMENT_DISPUTE','GROUND_COMPLAINT') THEN
   RAISE EXCEPTION 'invalid category' USING ERRCODE='22023';
 END IF;
 IF p_view IS NOT NULL AND p_view NOT IN ('OPEN','DONE') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 IF q IS NOT NULL THEN
   IF length(q) > 100 THEN RAISE EXCEPTION 'search too long' USING ERRCODE='22023'; END IF;
   pattern := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
   PERFORM operations.admin_audit(a, 'admin.support_tickets_searched', 'operations.support_tickets', NULL, jsonb_build_object('query', q));
 END IF;
 RETURN (WITH rows AS (
   SELECT t.* FROM operations.support_tickets t LEFT JOIN iam.users u ON u.id = t.customer_id
   WHERE (p_category IS NULL OR t.category = p_category)
     AND (p_view IS NULL OR (t.status IN ('RESOLVED','CLOSED')) = (p_view = 'DONE'))
     AND (pattern IS NULL OR t.subject ILIKE pattern OR u.display_name ILIKE pattern
          OR operations.support_ref(t.number) = upper(q) OR t.booking_id::text = lower(q) OR upper('DEMO-' || t.booking_id::text) = upper(q))
 )
 SELECT jsonb_build_object('total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'canManage', iam.admin_can(a, 'support:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.support_ticket_json(p)
        ORDER BY (p.status IN ('RESOLVED','CLOSED')), array_position(ARRAY['URGENT','HIGH','NORMAL','LOW'], p.priority), p.updated_at DESC, p.id)
      FROM (SELECT * FROM rows ORDER BY (status IN ('RESOLVED','CLOSED')), array_position(ARRAY['URGENT','HIGH','NORMAL','LOW'], priority), updated_at DESC, id
            LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

-- ADM-085. The ticket with its messages, oldest first. The customer's contact details are masked. Viewing is audited.
CREATE FUNCTION operations.support_ticket(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view'); t operations.support_tickets;
BEGIN
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE='P0002'; END IF;
 PERFORM operations.admin_audit(a, 'admin.support_ticket_viewed', 'operations.support_tickets', t.id, '{}'::jsonb);
 RETURN operations.support_ticket_json(t) || jsonb_build_object(
   'canManage', iam.admin_can(a, 'support:manage'),
   'contact', (SELECT jsonb_build_object('email', iam.mask_email(u.email), 'phone', iam.mask_phone(u.phone)) FROM iam.users u WHERE u.id = t.customer_id),
   'thread', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind, 'body', m.body,
        'author', jsonb_build_object('id', u.id, 'displayName', u.display_name), 'createdAt', operations.admin_ts(m.created_at))
        ORDER BY m.created_at, m.id)
      FROM operations.support_messages m JOIN iam.users u ON u.id = m.author_id WHERE m.ticket_id = t.id), '[]'::jsonb));
END $$;

-- Admins with support:manage, for assignment.
CREATE FUNCTION operations.support_assignees() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view');
BEGIN
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', u.id, 'displayName', u.display_name) ORDER BY u.display_name, u.id)
   FROM iam.users u WHERE u.status = 'ACTIVE' AND iam.admin_can(u.id, 'support:manage')), '[]'::jsonb);
END $$;

-- Log a ticket or dispute. p_booking for booking and payment disputes (a payment dispute uses p_payment, or the
-- booking's payment order when there is exactly one captured one or only one at all); p_ground for complaints.
-- p_customer is taken from the booking when one is given.
CREATE FUNCTION operations.support_ticket_create(p_category text, p_subject text, p_priority text, p_customer uuid, p_booking uuid,
                                                 p_ground uuid, p_payment uuid, p_disputed_minor bigint, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:manage'); now_ts timestamptz := clock_timestamp();
        subj text := NULLIF(btrim(p_subject), ''); b text := NULLIF(btrim(p_body), '');
        pr text := COALESCE(p_priority, 'NORMAL'); org uuid; cust uuid := p_customer; bk record; pay uuid; n int;
        t operations.support_tickets;
BEGIN
 IF p_category IS NULL OR p_category NOT IN ('GENERAL','BOOKING_DISPUTE','PAYMENT_DISPUTE','GROUND_COMPLAINT') THEN
   RAISE EXCEPTION 'Choose a category' USING ERRCODE='22023';
 END IF;
 IF subj IS NULL OR length(subj) NOT BETWEEN 3 AND 120 THEN RAISE EXCEPTION 'Subject must be 3 to 120 characters' USING ERRCODE='22023'; END IF;
 IF b IS NULL OR length(b) > 4000 THEN RAISE EXCEPTION 'Describe the issue in up to 4000 characters' USING ERRCODE='22023'; END IF;
 IF pr NOT IN ('LOW','NORMAL','HIGH','URGENT') THEN RAISE EXCEPTION 'invalid priority' USING ERRCODE='22023'; END IF;
 IF p_disputed_minor IS NOT NULL AND (p_category <> 'PAYMENT_DISPUTE' OR p_disputed_minor < 0) THEN
   RAISE EXCEPTION 'An amount in dispute applies only to payment disputes' USING ERRCODE='22023';
 END IF;
 IF p_category IN ('BOOKING_DISPUTE','PAYMENT_DISPUTE') OR p_booking IS NOT NULL THEN
   IF p_booking IS NULL THEN RAISE EXCEPTION 'Enter the booking this is about' USING ERRCODE='22023'; END IF;
   SELECT count(*) INTO n FROM reservation.bookings WHERE id = p_booking;
   IF n <> 1 THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE='P0002'; END IF;
   SELECT * INTO bk FROM reservation.bookings WHERE id = p_booking;
   org := bk.organization_id;
   cust := bk.user_id;
 END IF;
 IF p_category = 'PAYMENT_DISPUTE' THEN
   IF p_payment IS NOT NULL THEN
     SELECT id INTO pay FROM finance.payment_orders WHERE organization_id = org AND booking_id = p_booking AND id = p_payment;
     IF pay IS NULL THEN RAISE EXCEPTION 'That payment does not belong to this booking' USING ERRCODE='22023'; END IF;
   ELSE
     SELECT count(*) INTO n FROM finance.payment_orders WHERE organization_id = org AND booking_id = p_booking;
     SELECT id INTO pay FROM finance.payment_orders WHERE organization_id = org AND booking_id = p_booking
      ORDER BY (status IN ('CAPTURED','PAID')) DESC, id LIMIT 1;
     IF pay IS NULL THEN RAISE EXCEPTION 'This booking has no payment to dispute' USING ERRCODE='22023'; END IF;
     IF n > 1 AND (SELECT count(*) FROM finance.payment_orders WHERE organization_id = org AND booking_id = p_booking AND status IN ('CAPTURED','PAID')) <> 1 THEN
       RAISE EXCEPTION 'This booking has several payments; choose one' USING ERRCODE='22023';
     END IF;
   END IF;
 ELSIF p_payment IS NOT NULL THEN
   RAISE EXCEPTION 'A payment applies only to payment disputes' USING ERRCODE='22023';
 END IF;
 IF p_category = 'GROUND_COMPLAINT' OR p_ground IS NOT NULL THEN
   IF p_ground IS NULL THEN RAISE EXCEPTION 'Choose the ground' USING ERRCODE='22023'; END IF;
   SELECT count(*), min(organization_id::text)::uuid INTO n, org FROM venue.grounds
    WHERE id = p_ground AND (org IS NULL OR organization_id = org);
   IF n <> 1 THEN RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002'; END IF;
 END IF;
 IF cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM iam.users WHERE id = cust) THEN RAISE EXCEPTION 'Customer not found' USING ERRCODE='P0002'; END IF;
 INSERT INTO operations.support_tickets(id, category, subject, status, priority, customer_id, organization_id, booking_id, ground_id,
   payment_order_id, disputed_minor, created_by, created_at, updated_by, updated_at, version)
 VALUES (gen_random_uuid(), p_category, subj, 'OPEN', pr, cust, org, p_booking, p_ground, pay, p_disputed_minor, a, now_ts, a, now_ts, 1)
 RETURNING * INTO t;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at) VALUES (gen_random_uuid(), t.id, 'CUSTOMER', b, a, now_ts);
 PERFORM operations.admin_audit(a, 'admin.support_ticket_created', 'operations.support_tickets', t.id,
   jsonb_build_object('category', p_category, 'priority', pr, 'bookingId', p_booking, 'groundId', p_ground, 'paymentOrderId', pay,
                      'disputedMinor', p_disputed_minor));
 RETURN operations.support_ticket_json(t);
END $$;

-- Change status, priority and assignee (p_version = current). RESOLVED and CLOSED need a resolution; CLOSED is final;
-- a resolved ticket can be reopened. Each change is logged as an EVENT message.
CREATE FUNCTION operations.support_ticket_update(p_id uuid, p_version int, p_status text, p_priority text, p_assignee uuid, p_resolution text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:manage'); now_ts timestamptz := clock_timestamp(); t operations.support_tickets;
        res text := NULLIF(btrim(p_resolution), ''); done boolean := p_status IN ('RESOLVED','CLOSED'); events text[] := '{}';
BEGIN
 IF p_status IS NULL OR p_status NOT IN ('OPEN','IN_PROGRESS','WAITING_ON_CUSTOMER','RESOLVED','CLOSED') THEN RAISE EXCEPTION 'invalid status' USING ERRCODE='22023'; END IF;
 IF p_priority IS NULL OR p_priority NOT IN ('LOW','NORMAL','HIGH','URGENT') THEN RAISE EXCEPTION 'invalid priority' USING ERRCODE='22023'; END IF;
 IF done AND (res IS NULL OR length(res) NOT BETWEEN 3 AND 1000) THEN RAISE EXCEPTION 'Resolving or closing needs a resolution of 3 to 1000 characters' USING ERRCODE='22023'; END IF;
 IF p_assignee IS NOT NULL AND NOT iam.admin_can(p_assignee, 'support:manage') THEN RAISE EXCEPTION 'That admin cannot handle support tickets' USING ERRCODE='22023'; END IF;
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE='P0002'; END IF;
 IF t.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this ticket. Reload and try again' USING ERRCODE='55000'; END IF;
 IF t.status = 'CLOSED' THEN RAISE EXCEPTION 'Closed tickets cannot be changed' USING ERRCODE='55000'; END IF;
 IF t.status <> p_status THEN events := events || ('Status: ' || t.status || ' → ' || p_status); END IF;
 IF t.priority <> p_priority THEN events := events || ('Priority: ' || t.priority || ' → ' || p_priority); END IF;
 IF t.assigned_to IS DISTINCT FROM p_assignee THEN
   events := events || ('Assigned to ' || COALESCE((SELECT display_name FROM iam.users WHERE id = p_assignee), 'nobody'));
 END IF;
 IF done AND t.resolution IS DISTINCT FROM res THEN events := events || ('Resolution: ' || res); END IF;
 IF cardinality(events) = 0 THEN RETURN operations.support_ticket_json(t); END IF;
 UPDATE operations.support_tickets SET status = p_status, priority = p_priority, assigned_to = p_assignee,
   resolution = CASE WHEN done THEN res END, resolved_at = CASE WHEN done THEN COALESCE(CASE WHEN t.status IN ('RESOLVED','CLOSED') THEN t.resolved_at END, now_ts) END,
   updated_by = a, updated_at = now_ts, version = version + 1
 WHERE id = t.id RETURNING * INTO t;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at)
 VALUES (gen_random_uuid(), t.id, 'EVENT', array_to_string(events, '; '), a, now_ts);
 PERFORM operations.admin_audit(a, 'admin.support_ticket_updated', 'operations.support_tickets', t.id,
   jsonb_build_object('status', p_status, 'priority', p_priority, 'assignee', p_assignee, 'changes', to_jsonb(events)));
 RETURN operations.support_ticket_json(t);
END $$;

-- Add a note, what the customer said, or a reply given (logged; nothing is sent from here).
CREATE FUNCTION operations.support_message_add(p_id uuid, p_kind text, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:manage'); now_ts timestamptz := clock_timestamp(); t operations.support_tickets;
        b text := NULLIF(btrim(p_body), ''); m uuid := gen_random_uuid();
BEGIN
 IF p_kind IS NULL OR p_kind NOT IN ('NOTE','CUSTOMER','REPLY') THEN RAISE EXCEPTION 'invalid message kind' USING ERRCODE='22023'; END IF;
 IF b IS NULL OR length(b) > 4000 THEN RAISE EXCEPTION 'Message must be 1 to 4000 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE='P0002'; END IF;
 IF t.status = 'CLOSED' THEN RAISE EXCEPTION 'Closed tickets cannot be changed' USING ERRCODE='55000'; END IF;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at) VALUES (m, t.id, p_kind, b, a, now_ts);
 UPDATE operations.support_tickets SET updated_by = a, updated_at = now_ts WHERE id = t.id;
 PERFORM operations.admin_audit(a, 'admin.support_message_added', 'operations.support_tickets', t.id, jsonb_build_object('kind', p_kind, 'messageId', m));
 RETURN jsonb_build_object('id', m, 'kind', p_kind, 'body', b, 'createdAt', operations.admin_ts(now_ts),
   'author', (SELECT jsonb_build_object('id', id, 'displayName', display_name) FROM iam.users WHERE id = a));
END $$;

-- 5. Review moderation (ADM-089) ---------------------------------------------------------------
CREATE FUNCTION operations.support_review_json(r engagement.reviews) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', r.id, 'organizationId', r.organization_id, 'rating', r.rating, 'body', r.body, 'status', r.status,
   'hidden', r.status = 'HIDDEN',
   'customer', (SELECT jsonb_build_object('id', u.id, 'displayName', COALESCE(u.display_name, 'Customer')) FROM iam.users u WHERE u.id = r.user_id),
   'booking', operations.support_booking_json(r.organization_id, r.booking_id),
   'bookedAt', (SELECT operations.admin_ts(b.created_at) FROM reservation.bookings b WHERE b.organization_id = r.organization_id AND b.id = r.booking_id),
   'lastModeration', (SELECT jsonb_build_object('action', CASE l.action WHEN 'admin.review_hidden' THEN 'HIDDEN' ELSE 'RESTORED' END,
        'reason', l.details->>'reason', 'at', operations.admin_ts(l.occurred_at), 'by', u.display_name)
      FROM operations.audit_logs l LEFT JOIN iam.users u ON u.id = l.actor_id
      WHERE l.action IN ('admin.review_hidden','admin.review_restored') AND l.target_id = r.id
      ORDER BY l.occurred_at DESC LIMIT 1))
$$;

-- p_view: VISIBLE (not hidden), HIDDEN, or NULL for all. Lowest ratings first among visible ones helps triage.
CREATE FUNCTION operations.support_reviews(p_view text, p_rating int, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view');
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_view IS NOT NULL AND p_view NOT IN ('VISIBLE','HIDDEN') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 IF p_rating IS NOT NULL AND p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'invalid rating' USING ERRCODE='22023'; END IF;
 RETURN (WITH rows AS (
   SELECT r.organization_id, r.id, b.created_at AS booked_at FROM engagement.reviews r
   JOIN reservation.bookings b ON b.organization_id = r.organization_id AND b.id = r.booking_id
   WHERE (p_view IS NULL OR (r.status = 'HIDDEN') = (p_view = 'HIDDEN')) AND (p_rating IS NULL OR r.rating = p_rating)
 )
 SELECT jsonb_build_object('total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'canManage', iam.admin_can(a, 'support:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.support_review_json(r) ORDER BY p.booked_at DESC, p.id)
      FROM (SELECT * FROM rows ORDER BY booked_at DESC, id LIMIT lim OFFSET off) p
      JOIN engagement.reviews r ON r.organization_id = p.organization_id AND r.id = p.id), '[]'::jsonb)));
END $$;

-- Hide (any visible status -> HIDDEN) or restore (HIDDEN -> the status it had when hidden). Reason required.
CREATE FUNCTION operations.support_review_moderate(p_org uuid, p_id uuid, p_action text, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:manage'); r engagement.reviews; why text := NULLIF(btrim(p_reason), ''); prev text;
BEGIN
 IF p_action IS NULL OR p_action NOT IN ('HIDE','RESTORE') THEN RAISE EXCEPTION 'invalid action' USING ERRCODE='22023'; END IF;
 IF why IS NULL OR length(why) NOT BETWEEN 3 AND 300 THEN RAISE EXCEPTION 'A reason of 3 to 300 characters is required' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM engagement.reviews WHERE organization_id = p_org AND id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Review not found' USING ERRCODE='P0002'; END IF;
 IF p_action = 'HIDE' THEN
   IF r.status = 'HIDDEN' THEN RAISE EXCEPTION 'This review is already hidden' USING ERRCODE='55000'; END IF;
   prev := r.status;
   UPDATE engagement.reviews SET status = 'HIDDEN' WHERE organization_id = r.organization_id AND id = r.id RETURNING * INTO r;
   PERFORM operations.admin_audit(a, 'admin.review_hidden', 'engagement.reviews', r.id,
     jsonb_build_object('organizationId', r.organization_id, 'reason', why, 'previousStatus', prev));
 ELSE
   IF r.status <> 'HIDDEN' THEN RAISE EXCEPTION 'This review is not hidden' USING ERRCODE='55000'; END IF;
   SELECT COALESCE(details->>'previousStatus', 'PUBLISHED') INTO prev FROM operations.audit_logs
    WHERE action = 'admin.review_hidden' AND target_id = r.id ORDER BY occurred_at DESC LIMIT 1;
   UPDATE engagement.reviews SET status = COALESCE(prev, 'PUBLISHED') WHERE organization_id = r.organization_id AND id = r.id RETURNING * INTO r;
   PERFORM operations.admin_audit(a, 'admin.review_restored', 'engagement.reviews', r.id,
     jsonb_build_object('organizationId', r.organization_id, 'reason', why, 'restoredStatus', r.status));
 END IF;
 RETURN operations.support_review_json(r);
END $$;

-- 6. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['operations.support_ref(bigint)','operations.support_booking_json(uuid,uuid)',
   'operations.support_ticket_json(operations.support_tickets)','operations.support_review_json(engagement.reviews)'];
 gateways text[] := ARRAY['operations.support_dashboard()','operations.support_tickets(text,text,text,int,int)',
   'operations.support_ticket(uuid)','operations.support_assignees()',
   'operations.support_ticket_create(text,text,text,uuid,uuid,uuid,uuid,bigint,text)',
   'operations.support_ticket_update(uuid,int,text,text,uuid,text)','operations.support_message_add(uuid,text,text)',
   'operations.support_reviews(text,int,int,int)','operations.support_review_moderate(uuid,uuid,text,text)'];
BEGIN
 FOREACH f IN ARRAY helpers || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_engagement_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
