-- 0042 Customer support and disputes (CR-022, item 15). Builds on the admin support desk (0038).
--
-- Customers open tickets from the app (channel APP), read the customer-visible thread and reply. Owners see and
-- answer complaints about their own grounds. Admins get SLA timers, an escalation flag, an overdue/escalated queue
-- and a dispute recommendation.
--
-- Visibility of support_messages kinds:
--   CUSTOMER  the customer (or what an admin logged that the customer said)   customer, owner*, admin
--   REPLY     pitchGo support's reply                                         customer, owner*, admin
--   OWNER     the ground owner's reply (new in 0042)                          customer, owner*, admin
--   NOTE      internal note                                                   admin only
--   EVENT     status / assignment log                                         admin only
--   (* owner: GROUND_COMPLAINT tickets of the owner's organisation that the customer opened in the app)
-- Customers see only tickets they opened in the app; tickets admins logged by hand stay internal.
--
-- Disputes never move money: a recommendation (e.g. REFUND_FULL) is recorded for the finance maker-checker flow,
-- which stays disabled until live refunds are authorised. No finance table is written; payment orders are read only.
--
-- SLA targets (hours, by priority):      URGENT  HIGH  NORMAL  LOW
--   first response (first REPLY or OWNER)   1      4     24     72
--   resolution                             24     72    120    240

-- 1. Columns ---------------------------------------------------------------------------------
ALTER TABLE operations.support_tickets
  ADD COLUMN channel text NOT NULL DEFAULT 'ADMIN' CHECK (channel IN ('ADMIN','APP')),
  ADD COLUMN topic text CHECK (topic IN ('BOOKING','PAYMENT','GROUND','ACCOUNT','OTHER')),
  ADD COLUMN first_response_at timestamptz,
  ADD COLUMN escalated boolean NOT NULL DEFAULT false,
  ADD COLUMN escalated_at timestamptz,
  ADD COLUMN recommendation text CHECK (recommendation IN ('NO_ACTION','REFUND_FULL','REFUND_PARTIAL','RESCHEDULE','GOODWILL','OWNER_ACTION')),
  ADD COLUMN recommended_minor bigint CHECK (recommended_minor >= 0),
  ADD CONSTRAINT support_tickets_topic_channel CHECK ((channel = 'APP') = (topic IS NOT NULL)),
  ADD CONSTRAINT support_tickets_escalated_at CHECK (escalated = (escalated_at IS NOT NULL)),
  ADD CONSTRAINT support_tickets_recommendation_scope CHECK (recommendation IS NULL OR category <> 'GENERAL'),
  ADD CONSTRAINT support_tickets_recommended_minor CHECK (recommended_minor IS NULL OR recommendation = 'REFUND_PARTIAL');
CREATE INDEX ix_support_tickets_customer_app ON operations.support_tickets (customer_id, updated_at DESC) WHERE channel = 'APP';

ALTER TABLE operations.support_messages DROP CONSTRAINT support_messages_kind_check;
ALTER TABLE operations.support_messages ADD CONSTRAINT support_messages_kind_check
  CHECK (kind IN ('NOTE','CUSTOMER','REPLY','EVENT','OWNER'));

-- Existing replies count as first responses.
UPDATE operations.support_tickets t SET first_response_at = (SELECT min(m.created_at) FROM operations.support_messages m
  WHERE m.ticket_id = t.id AND m.kind = 'REPLY') WHERE first_response_at IS NULL;

-- 2. Privileges ------------------------------------------------------------------------------
GRANT UPDATE(first_response_at, escalated, escalated_at, recommendation, recommended_minor)
  ON operations.support_tickets TO pitchgo_engagement_owner;

-- 3. Helpers ---------------------------------------------------------------------------------
CREATE FUNCTION operations.support_sla(t operations.support_tickets) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 WITH h AS (SELECT CASE t.priority WHEN 'URGENT' THEN 1 WHEN 'HIGH' THEN 4 WHEN 'NORMAL' THEN 24 ELSE 72 END AS first_h,
                   CASE t.priority WHEN 'URGENT' THEN 24 WHEN 'HIGH' THEN 72 WHEN 'NORMAL' THEN 120 ELSE 240 END AS resolve_h),
      d AS (SELECT t.created_at + make_interval(hours => h.first_h) AS first_due,
                   t.created_at + make_interval(hours => h.resolve_h) AS resolve_due FROM h)
 SELECT jsonb_build_object(
   'firstResponseDueAt', operations.admin_ts(d.first_due),
   'firstResponseAt', operations.admin_ts(t.first_response_at),
   'firstResponseBreached', COALESCE(t.first_response_at, CASE WHEN t.status IN ('RESOLVED','CLOSED') THEN t.resolved_at END, clock_timestamp()) > d.first_due,
   'resolutionDueAt', operations.admin_ts(d.resolve_due),
   'resolutionBreached', COALESCE(t.resolved_at, clock_timestamp()) > d.resolve_due,
   'overdue', t.status NOT IN ('RESOLVED','CLOSED') AND
              ((t.first_response_at IS NULL AND clock_timestamp() > d.first_due) OR clock_timestamp() > d.resolve_due))
 FROM d
$$;

CREATE FUNCTION operations.support_overdue(t operations.support_tickets) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$ SELECT (operations.support_sla(t)->>'overdue')::boolean $$;

-- Same signature as 0038; adds channel, topic, SLA, escalation and recommendation.
CREATE OR REPLACE FUNCTION operations.support_ticket_json(t operations.support_tickets) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', t.id, 'ref', operations.support_ref(t.number), 'version', t.version,
   'category', t.category, 'subject', t.subject, 'status', t.status, 'priority', t.priority,
   'channel', t.channel, 'topic', t.topic,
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
   'messages', (SELECT count(*) FROM operations.support_messages m WHERE m.ticket_id = t.id AND m.kind <> 'EVENT'),
   'sla', operations.support_sla(t),
   'escalated', t.escalated, 'escalatedAt', operations.admin_ts(t.escalated_at),
   'recommendation', t.recommendation, 'recommendedMinor', t.recommended_minor)
$$;

-- Customer- and owner-visible thread (no NOTE or EVENT; staff names are not shown).
CREATE FUNCTION operations.support_public_thread(p_ticket uuid, p_viewer uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind, 'body', m.body, 'createdAt', m.created_at,
   'mine', m.author_id = p_viewer,
   'author', CASE m.kind WHEN 'REPLY' THEN 'pitchGo support'
                         WHEN 'OWNER' THEN 'Ground owner'
                         ELSE (SELECT engagement.public_name(u.display_name) FROM iam.users u WHERE u.id = t.customer_id) END)
   ORDER BY m.created_at, m.id), '[]'::jsonb)
 FROM operations.support_messages m JOIN operations.support_tickets t ON t.id = m.ticket_id
 WHERE m.ticket_id = p_ticket AND m.kind IN ('CUSTOMER','REPLY','OWNER')
$$;

CREATE FUNCTION operations.support_public_json(t operations.support_tickets, p_viewer uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', t.id, 'ref', operations.support_ref(t.number), 'topic', t.topic, 'subject', t.subject,
   'status', t.status, 'createdAt', t.created_at, 'updatedAt', t.updated_at, 'resolvedAt', t.resolved_at,
   'resolution', t.resolution, 'bookingId', t.booking_id,
   'ground', CASE WHEN t.ground_id IS NULL THEN NULL ELSE
     (SELECT jsonb_build_object('organizationId', g.organization_id, 'id', g.id, 'name', g.name) FROM venue.grounds g
       WHERE g.organization_id = t.organization_id AND g.id = t.ground_id) END,
   'lastReplyAt', (SELECT max(m.created_at) FROM operations.support_messages m WHERE m.ticket_id = t.id AND m.kind IN ('REPLY','OWNER')),
   'canReply', t.status <> 'CLOSED' AND (t.status <> 'RESOLVED' OR t.resolved_at > clock_timestamp() - interval '14 days'))
$$;

-- 4. Admin changes ----------------------------------------------------------------------------
-- Same signature as 0038; adds overdue and escalated counts.
CREATE OR REPLACE FUNCTION operations.support_dashboard() RETURNS jsonb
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
   'overdue', (SELECT count(*) FROM operations.support_tickets t WHERE t.status NOT IN ('RESOLVED','CLOSED') AND operations.support_overdue(t)),
   'escalated', (SELECT count(*) FROM operations.support_tickets WHERE escalated AND status NOT IN ('RESOLVED','CLOSED')),
   'fromApp', (SELECT count(*) FROM operations.support_tickets WHERE channel = 'APP' AND status NOT IN ('RESOLVED','CLOSED')),
   'oldestOpenAt', (SELECT operations.admin_ts(min(created_at)) FROM operations.support_tickets WHERE status NOT IN ('RESOLVED','CLOSED')),
   'medianResolutionHours', (SELECT round((percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM resolved_at - created_at)) / 3600)::numeric, 1)
      FROM operations.support_tickets WHERE resolved_at > clock_timestamp() - interval '30 days'),
   'hiddenReviews', (SELECT count(*) FROM engagement.reviews WHERE status = 'HIDDEN'),
   'recent', COALESCE((SELECT jsonb_agg(operations.support_ticket_json(t) ORDER BY t.updated_at DESC, t.id)
      FROM (SELECT * FROM operations.support_tickets WHERE status NOT IN ('RESOLVED','CLOSED') ORDER BY updated_at DESC, id LIMIT 10) t), '[]'::jsonb));
END $$;

-- ADM-084 queues: OVERDUE (open and past an SLA target) or ESCALATED (open and flagged), oldest first.
CREATE FUNCTION operations.support_queue(p_queue text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:view');
        lim int := least(greatest(COALESCE(p_limit, 25), 1), 100); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_queue IS NULL OR p_queue NOT IN ('OVERDUE','ESCALATED') THEN RAISE EXCEPTION 'invalid queue' USING ERRCODE='22023'; END IF;
 RETURN (WITH rows AS (
   SELECT t.* FROM operations.support_tickets t
   WHERE t.status NOT IN ('RESOLVED','CLOSED')
     AND CASE p_queue WHEN 'OVERDUE' THEN operations.support_overdue(t) ELSE t.escalated END)
 SELECT jsonb_build_object('total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'canManage', iam.admin_can(a, 'support:manage'),
   'items', COALESCE((SELECT jsonb_agg(operations.support_ticket_json(p) ORDER BY p.created_at, p.id)
      FROM (SELECT * FROM rows ORDER BY created_at, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

-- Escalate / de-escalate and record a dispute recommendation (p_version = current). Recorded only: nothing is
-- refunded. REFUND_PARTIAL needs an amount no larger than the disputed amount (when one is recorded).
CREATE FUNCTION operations.support_ticket_flag(p_id uuid, p_version int, p_escalated boolean, p_recommendation text,
                                               p_recommended_minor bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a uuid := iam.admin_require('support:manage'); now_ts timestamptz := clock_timestamp(); t operations.support_tickets;
        events text[] := '{}';
BEGIN
 IF p_escalated IS NULL THEN RAISE EXCEPTION 'invalid escalation' USING ERRCODE='22023'; END IF;
 IF p_recommendation IS NOT NULL AND p_recommendation NOT IN ('NO_ACTION','REFUND_FULL','REFUND_PARTIAL','RESCHEDULE','GOODWILL','OWNER_ACTION') THEN
   RAISE EXCEPTION 'invalid recommendation' USING ERRCODE='22023';
 END IF;
 IF (p_recommendation = 'REFUND_PARTIAL') <> (p_recommended_minor IS NOT NULL) OR p_recommended_minor < 0 THEN
   RAISE EXCEPTION 'A partial refund recommendation needs an amount; other recommendations take none' USING ERRCODE='22023';
 END IF;
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE='P0002'; END IF;
 IF t.version <> COALESCE(p_version, -1) THEN RAISE EXCEPTION 'Someone else changed this ticket. Reload and try again' USING ERRCODE='55000'; END IF;
 IF t.status = 'CLOSED' THEN RAISE EXCEPTION 'Closed tickets cannot be changed' USING ERRCODE='55000'; END IF;
 IF p_recommendation IS NOT NULL AND t.category = 'GENERAL' THEN
   RAISE EXCEPTION 'Recommendations apply to disputes and complaints' USING ERRCODE='22023';
 END IF;
 IF p_recommended_minor IS NOT NULL AND t.disputed_minor IS NOT NULL AND p_recommended_minor > t.disputed_minor THEN
   RAISE EXCEPTION 'The recommended amount cannot exceed the amount in dispute' USING ERRCODE='22023';
 END IF;
 IF t.escalated <> p_escalated THEN events := events || CASE WHEN p_escalated THEN 'Escalated' ELSE 'Escalation cleared' END; END IF;
 IF t.recommendation IS DISTINCT FROM p_recommendation OR t.recommended_minor IS DISTINCT FROM p_recommended_minor THEN
   events := events || ('Recommendation: ' || COALESCE(p_recommendation, 'none')
                        || COALESCE(' (' || p_recommended_minor || ' paise)', '') || ' (recorded only; no refund is made)');
 END IF;
 IF cardinality(events) = 0 THEN RETURN operations.support_ticket_json(t); END IF;
 UPDATE operations.support_tickets SET escalated = p_escalated,
   escalated_at = CASE WHEN p_escalated THEN COALESCE(t.escalated_at, now_ts) END,
   recommendation = p_recommendation, recommended_minor = p_recommended_minor,
   updated_by = a, updated_at = now_ts, version = version + 1
 WHERE id = t.id RETURNING * INTO t;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at)
 VALUES (gen_random_uuid(), t.id, 'EVENT', array_to_string(events, '; '), a, now_ts);
 PERFORM operations.admin_audit(a, 'admin.support_ticket_flagged', 'operations.support_tickets', t.id,
   jsonb_build_object('escalated', p_escalated, 'recommendation', p_recommendation, 'recommendedMinor', p_recommended_minor));
 RETURN operations.support_ticket_json(t);
END $$;

-- Same signature as 0038. A REPLY now records the first response, moves an OPEN ticket to WAITING_ON_CUSTOMER
-- when the customer opened it in the app, and is visible to that customer in the app.
CREATE OR REPLACE FUNCTION operations.support_message_add(p_id uuid, p_kind text, p_body text) RETURNS jsonb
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
 UPDATE operations.support_tickets SET updated_by = a, updated_at = now_ts,
   first_response_at = CASE WHEN p_kind = 'REPLY' THEN COALESCE(first_response_at, now_ts) ELSE first_response_at END
 WHERE id = t.id;
 PERFORM operations.admin_audit(a, 'admin.support_message_added', 'operations.support_tickets', t.id, jsonb_build_object('kind', p_kind, 'messageId', m));
 IF p_kind = 'REPLY' AND t.channel = 'APP' AND t.customer_id IS NOT NULL THEN
   PERFORM operations.support_notify_reply(t.id, t.customer_id);
 END IF;
 RETURN jsonb_build_object('id', m, 'kind', p_kind, 'body', b, 'createdAt', operations.admin_ts(now_ts),
   'author', (SELECT jsonb_build_object('id', id, 'displayName', display_name) FROM iam.users WHERE id = a));
END $$;

-- Notification hook for a support reply. 0042 defines it as a no-op; the push stream (0043) replaces it with
-- CREATE OR REPLACE to queue a SUPPORT_REPLY notification. Kept separate so a delivery problem never blocks a reply.
CREATE FUNCTION operations.support_notify_reply(p_ticket uuid, p_customer uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN NULL; END $$;

-- 5. Customer gateways (app) ------------------------------------------------------------------
-- p_topic: BOOKING (booking dispute), PAYMENT (payment dispute), GROUND (ground complaint), ACCOUNT, OTHER (general).
-- p_booking must be the caller's own; GROUND takes p_org/p_ground or the booking's ground. At most 5 open tickets.
CREATE FUNCTION operations.cx_ticket_open(p_topic text, p_subject text, p_body text, p_booking uuid, p_org uuid, p_ground uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); now_ts timestamptz := clock_timestamp();
        subj text := NULLIF(btrim(p_subject), ''); b text := NULLIF(btrim(p_body), '');
        cat text; org uuid := p_org; grd uuid := p_ground; bk reservation.bookings; pay uuid; t operations.support_tickets;
BEGIN
 IF p_topic IS NULL OR p_topic NOT IN ('BOOKING','PAYMENT','GROUND','ACCOUNT','OTHER') THEN RAISE EXCEPTION 'Choose a topic' USING ERRCODE='22023'; END IF;
 IF subj IS NULL OR length(subj) NOT BETWEEN 3 AND 120 THEN RAISE EXCEPTION 'Subject must be 3 to 120 characters' USING ERRCODE='22023'; END IF;
 IF b IS NULL OR length(b) NOT BETWEEN 10 AND 4000 THEN RAISE EXCEPTION 'Describe the issue in 10 to 4000 characters' USING ERRCODE='22023'; END IF;
 IF (SELECT count(*) FROM operations.support_tickets WHERE customer_id = u AND channel = 'APP' AND status NOT IN ('RESOLVED','CLOSED')) >= 5 THEN
   RAISE EXCEPTION 'You have 5 open requests. Please wait for a reply before opening another' USING ERRCODE='55000';
 END IF;
 cat := CASE p_topic WHEN 'BOOKING' THEN 'BOOKING_DISPUTE' WHEN 'PAYMENT' THEN 'PAYMENT_DISPUTE' WHEN 'GROUND' THEN 'GROUND_COMPLAINT' ELSE 'GENERAL' END;
 IF p_booking IS NOT NULL THEN
   SELECT * INTO bk FROM reservation.bookings WHERE id = p_booking AND user_id = u;
   IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE='P0002'; END IF;
   IF org IS NOT NULL AND org <> bk.organization_id THEN RAISE EXCEPTION 'That ground is not part of this booking' USING ERRCODE='22023'; END IF;
   org := bk.organization_id;
 ELSIF p_topic IN ('BOOKING','PAYMENT') THEN
   RAISE EXCEPTION 'Choose the booking this is about' USING ERRCODE='22023';
 END IF;
 IF p_topic = 'PAYMENT' THEN
   SELECT id INTO pay FROM finance.payment_orders WHERE organization_id = org AND booking_id = bk.id
    ORDER BY (status IN ('CAPTURED','PAID')) DESC, id LIMIT 1;
   IF pay IS NULL THEN RAISE EXCEPTION 'This booking has no payment to query' USING ERRCODE='22023'; END IF;
 END IF;
 IF p_topic = 'GROUND' THEN
   IF grd IS NULL AND p_booking IS NOT NULL THEN grd := engagement.review_ground(org, bk.id); END IF;
   IF grd IS NULL OR org IS NULL THEN RAISE EXCEPTION 'Choose the ground' USING ERRCODE='22023'; END IF;
   IF NOT EXISTS (SELECT 1 FROM venue.grounds WHERE organization_id = org AND id = grd) THEN RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002'; END IF;
 ELSIF grd IS NOT NULL THEN
   RAISE EXCEPTION 'A ground applies only to ground complaints' USING ERRCODE='22023';
 END IF;
 IF p_topic IN ('ACCOUNT','OTHER') AND p_booking IS NULL THEN org := NULL; END IF;
 INSERT INTO operations.support_tickets(id, category, subject, status, priority, customer_id, organization_id, booking_id, ground_id,
   payment_order_id, created_by, created_at, updated_by, updated_at, version, channel, topic)
 VALUES (gen_random_uuid(), cat, subj, 'OPEN', CASE WHEN p_topic = 'PAYMENT' THEN 'HIGH' ELSE 'NORMAL' END, u, org, bk.id, grd,
   pay, u, now_ts, u, now_ts, 1, 'APP', p_topic)
 RETURNING * INTO t;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at) VALUES (gen_random_uuid(), t.id, 'CUSTOMER', b, u, now_ts);
 RETURN operations.support_public_json(t, u) || jsonb_build_object('thread', operations.support_public_thread(t.id, u));
END $$;

CREATE FUNCTION operations.cx_tickets() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(operations.support_public_json(t, t.customer_id) ORDER BY t.updated_at DESC, t.id), '[]'::jsonb)
 FROM (SELECT * FROM operations.support_tickets WHERE customer_id = reservation.tx_actor() AND channel = 'APP'
       ORDER BY updated_at DESC, id LIMIT 100) t
$$;

CREATE FUNCTION operations.cx_ticket(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); t operations.support_tickets;
BEGIN
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id AND customer_id = u AND channel = 'APP';
 IF NOT FOUND THEN RAISE EXCEPTION 'Request not found' USING ERRCODE='P0002'; END IF;
 RETURN operations.support_public_json(t, u) || jsonb_build_object('thread', operations.support_public_thread(t.id, u));
END $$;

-- A customer reply. WAITING_ON_CUSTOMER goes back to OPEN; a ticket resolved in the last 14 days is reopened;
-- CLOSED (or resolved earlier) refuses. At most 20 customer messages per ticket per day.
CREATE FUNCTION operations.cx_ticket_reply(p_id uuid, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); now_ts timestamptz := clock_timestamp(); t operations.support_tickets;
        b text := NULLIF(btrim(p_body), '');
BEGIN
 IF b IS NULL OR length(b) > 4000 THEN RAISE EXCEPTION 'Message must be 1 to 4000 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO t FROM operations.support_tickets WHERE id = p_id AND customer_id = u AND channel = 'APP' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Request not found' USING ERRCODE='P0002'; END IF;
 IF t.status = 'CLOSED' OR (t.status = 'RESOLVED' AND t.resolved_at <= now_ts - interval '14 days') THEN
   RAISE EXCEPTION 'This request is closed. Please open a new one' USING ERRCODE='55000';
 END IF;
 IF (SELECT count(*) FROM operations.support_messages WHERE ticket_id = t.id AND author_id = u AND created_at > now_ts - interval '1 day') >= 20 THEN
   RAISE EXCEPTION 'Too many messages today. Please wait for a reply' USING ERRCODE='55000';
 END IF;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at) VALUES (gen_random_uuid(), t.id, 'CUSTOMER', b, u, now_ts);
 IF t.status IN ('WAITING_ON_CUSTOMER','RESOLVED') THEN
   INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at)
   VALUES (gen_random_uuid(), t.id, 'EVENT', 'Status: ' || t.status || ' → OPEN (customer replied)', u, now_ts);
 END IF;
 UPDATE operations.support_tickets SET
   status = CASE WHEN status IN ('WAITING_ON_CUSTOMER','RESOLVED') THEN 'OPEN' ELSE status END,
   resolution = CASE WHEN status = 'RESOLVED' THEN NULL ELSE resolution END,
   resolved_at = CASE WHEN status = 'RESOLVED' THEN NULL ELSE resolved_at END,
   updated_by = u, updated_at = now_ts, version = version + 1
 WHERE id = t.id RETURNING * INTO t;
 RETURN operations.support_public_json(t, u) || jsonb_build_object('thread', operations.support_public_thread(t.id, u));
END $$;

-- 6. Owner gateways (ground complaints the customer opened in the app) --------------------------
CREATE FUNCTION operations.owner_complaints(p_view text, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); o uuid := engagement.owner_org();
        lim int := least(greatest(COALESCE(p_limit, 20), 1), 50); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF p_view IS NOT NULL AND p_view NOT IN ('OPEN','DONE') THEN RAISE EXCEPTION 'invalid view' USING ERRCODE='22023'; END IF;
 RETURN (WITH rows AS (
   SELECT * FROM operations.support_tickets t WHERE t.organization_id = o AND t.category = 'GROUND_COMPLAINT' AND t.channel = 'APP'
     AND (p_view IS NULL OR (t.status IN ('RESOLVED','CLOSED')) = (p_view = 'DONE')))
 SELECT jsonb_build_object('total', (SELECT count(*) FROM rows), 'limit', lim, 'offset', off,
   'items', COALESCE((SELECT jsonb_agg(operations.support_public_json(p, u)
        || jsonb_build_object('customer', (SELECT engagement.public_name(x.display_name) FROM iam.users x WHERE x.id = p.customer_id),
                              'thread', operations.support_public_thread(p.id, u))
        ORDER BY p.updated_at DESC, p.id)
      FROM (SELECT * FROM rows ORDER BY updated_at DESC, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

CREATE FUNCTION operations.owner_complaint_reply(p_id uuid, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); o uuid := engagement.owner_org(); now_ts timestamptz := clock_timestamp();
        t operations.support_tickets; b text := NULLIF(btrim(p_body), '');
BEGIN
 IF b IS NULL OR length(b) NOT BETWEEN 2 AND 2000 THEN RAISE EXCEPTION 'Message must be 2 to 2000 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO t FROM operations.support_tickets
  WHERE id = p_id AND organization_id = o AND category = 'GROUND_COMPLAINT' AND channel = 'APP' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Complaint not found' USING ERRCODE='P0002'; END IF;
 IF t.status IN ('RESOLVED','CLOSED') THEN RAISE EXCEPTION 'This complaint is closed' USING ERRCODE='55000'; END IF;
 INSERT INTO operations.support_messages(id, ticket_id, kind, body, author_id, created_at) VALUES (gen_random_uuid(), t.id, 'OWNER', b, u, now_ts);
 UPDATE operations.support_tickets SET updated_by = u, updated_at = now_ts WHERE id = t.id RETURNING * INTO t;
 PERFORM operations.support_notify_reply(t.id, t.customer_id);
 RETURN operations.support_public_json(t, u) || jsonb_build_object('thread', operations.support_public_thread(t.id, u));
END $$;

-- 7. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['operations.support_sla(operations.support_tickets)','operations.support_overdue(operations.support_tickets)',
   'operations.support_public_thread(uuid,uuid)','operations.support_public_json(operations.support_tickets,uuid)',
   'operations.support_notify_reply(uuid,uuid)'];
 gateways text[] := ARRAY['operations.support_queue(text,int,int)','operations.support_ticket_flag(uuid,int,boolean,text,bigint)',
   'operations.cx_ticket_open(text,text,text,uuid,uuid,uuid)','operations.cx_tickets()','operations.cx_ticket(uuid)',
   'operations.cx_ticket_reply(uuid,text)','operations.owner_complaints(text,int,int)','operations.owner_complaint_reply(uuid,text)'];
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
