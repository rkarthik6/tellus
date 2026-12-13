-- 0041 Customer reviews, ratings and favourites (CR-020, item 13).
--
-- Customer gateways (engagement.cx_*) resolve the caller with reservation.tx_actor(), which reads app.actor_id
-- set by iam.mobile_bind for a live mobile session. Owner gateways (engagement.owner_*) additionally require an
-- approved organisation membership (organization.partner_org). Admin moderation (ADM-089, 0038) is unchanged:
-- a HIDDEN review disappears from every customer read and from the ground rating.
--
-- Rules:
--  * A review needs the caller's own booking that is COMPLETED, or CONFIRMED with its session already over.
--    One review per booking (existing UNIQUE (organization_id, booking_id)); resubmitting edits it and keeps the
--    previous text in engagement.review_history. A hidden review cannot be edited by the customer.
--  * Rating 1-5; text 5-500 characters after trimming (same rules as the mobile form).
--  * Owners may post one response per review on their own organisation's reviews, 2-500 characters, editable.
--  * Favourites are per customer and ground; the ground must exist.
-- No finance table is read or written.

-- 1. Columns ---------------------------------------------------------------------------------
ALTER TABLE engagement.reviews ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp();
ALTER TABLE engagement.reviews ADD COLUMN updated_at timestamptz;
ALTER TABLE engagement.favourites ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp();
ALTER TABLE engagement.review_responses ADD COLUMN updated_at timestamptz;
ALTER TABLE engagement.review_responses ADD CONSTRAINT review_responses_one_per_review UNIQUE (organization_id, review_id);
ALTER TABLE engagement.review_responses ADD CONSTRAINT review_responses_body_length CHECK (char_length(body) BETWEEN 2 AND 500);
CREATE INDEX reviews_user_idx ON engagement.reviews (user_id);
CREATE INDEX favourites_user_idx ON engagement.favourites (user_id, created_at DESC);

-- 2. Privileges of the gateway owner (pitchgo_engagement_owner, created in 0037) -----------------
GRANT SELECT, INSERT, UPDATE(rating, body, updated_at) ON engagement.reviews TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, DELETE ON engagement.favourites TO pitchgo_engagement_owner;
GRANT SELECT, INSERT, UPDATE(body, updated_at) ON engagement.review_responses TO pitchgo_engagement_owner;
GRANT SELECT, INSERT ON engagement.review_history TO pitchgo_engagement_owner;
GRANT SELECT ON organization.members, organization.member_roles, organization.verification_requests, iam.roles
  TO pitchgo_engagement_owner;
GRANT EXECUTE ON FUNCTION reservation.tx_actor(), organization.partner_org(uuid) TO pitchgo_engagement_owner;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['engagement.favourites','engagement.review_responses','engagement.review_history'] LOOP
   EXECUTE format('CREATE POLICY engagement_owner_all ON %s FOR ALL TO pitchgo_engagement_owner USING (true) WITH CHECK (true)', t);
 END LOOP;
 FOREACH t IN ARRAY ARRAY['organization.members','organization.member_roles','organization.verification_requests','iam.roles'] LOOP
   IF EXISTS (SELECT 1 FROM pg_class WHERE oid=t::regclass AND relrowsecurity)
      AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname||'.'||tablename=t AND policyname='engagement_owner_read') THEN
     EXECUTE format('CREATE POLICY engagement_owner_read ON %s FOR SELECT TO pitchgo_engagement_owner USING (true)', t);
   END IF;
 END LOOP;
END $$;

-- 3. Helpers ---------------------------------------------------------------------------------
-- Public reviewer name: first word of the display name plus an initial ("Ravi K."), never phone or email.
CREATE FUNCTION engagement.public_name(p_name text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_name IS NULL OR btrim(p_name) = '' THEN 'pitchGo player'
   ELSE split_part(btrim(p_name), ' ', 1)
        || COALESCE(' ' || upper(left(NULLIF(split_part(btrim(p_name), ' ', 2), ''), 1)) || '.', '') END
$$;

CREATE FUNCTION engagement.review_ground(p_org uuid, p_booking uuid) RETURNS uuid
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT a.ground_id FROM reservation.bookings b
 JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 JOIN venue.playing_areas a ON a.organization_id = s.organization_id AND a.id = s.area_id
 WHERE b.organization_id = p_org AND b.id = p_booking
$$;

CREATE FUNCTION engagement.review_json(r engagement.reviews, p_mine boolean) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('id', r.id, 'organizationId', r.organization_id, 'bookingId', CASE WHEN p_mine THEN r.booking_id END,
   'groundId', engagement.review_ground(r.organization_id, r.booking_id),
   'rating', r.rating, 'body', r.body, 'hidden', r.status = 'HIDDEN',
   'author', (SELECT engagement.public_name(u.display_name) FROM iam.users u WHERE u.id = r.user_id),
   'createdAt', r.created_at, 'updatedAt', r.updated_at,
   'response', (SELECT jsonb_build_object('body', x.body, 'createdAt', x.created_at, 'updatedAt', x.updated_at)
      FROM engagement.review_responses x WHERE x.organization_id = r.organization_id AND x.review_id = r.id))
$$;

-- Ratings of visible reviews for a set of grounds (organisation and ground arrays of equal length).
CREATE FUNCTION engagement.rating_rows(p_orgs uuid[], p_grounds uuid[])
RETURNS TABLE(organization_id uuid, ground_id uuid, average numeric, reviews bigint)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 SELECT g.o, g.g, round(avg(r.rating)::numeric, 1), count(r.id)
 FROM unnest(p_orgs, p_grounds) AS g(o, g)
 LEFT JOIN venue.playing_areas a ON a.organization_id = g.o AND a.ground_id = g.g
 LEFT JOIN reservation.match_sessions s ON s.organization_id = a.organization_id AND s.area_id = a.id
 LEFT JOIN reservation.bookings b ON b.organization_id = s.organization_id AND b.session_id = s.id
 LEFT JOIN engagement.reviews r ON r.organization_id = b.organization_id AND r.booking_id = b.id AND r.status <> 'HIDDEN'
 GROUP BY g.o, g.g
$$;

-- 4. Customer gateways -----------------------------------------------------------------------
CREATE FUNCTION engagement.cx_favourites() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('organizationId', f.organization_id, 'groundId', f.ground_id,
   'name', g.name, 'createdAt', f.created_at) ORDER BY f.created_at DESC, f.id), '[]'::jsonb)
 FROM engagement.favourites f
 JOIN venue.grounds g ON g.organization_id = f.organization_id AND g.id = f.ground_id
 WHERE f.user_id = reservation.tx_actor()
$$;

CREATE FUNCTION engagement.cx_favourite_set(p_org uuid, p_ground uuid, p_on boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor();
BEGIN
 IF p_on IS NULL THEN RAISE EXCEPTION 'invalid favourite' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS (SELECT 1 FROM venue.grounds WHERE organization_id = p_org AND id = p_ground) THEN
   RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002';
 END IF;
 IF p_on THEN
   IF (SELECT count(*) FROM engagement.favourites WHERE user_id = u) >= 200 THEN
     RAISE EXCEPTION 'Favourite limit reached' USING ERRCODE='55000';
   END IF;
   INSERT INTO engagement.favourites(id, organization_id, ground_id, user_id)
   VALUES (gen_random_uuid(), p_org, p_ground, u) ON CONFLICT (organization_id, ground_id, user_id) DO NOTHING;
 ELSE
   DELETE FROM engagement.favourites WHERE organization_id = p_org AND ground_id = p_ground AND user_id = u;
 END IF;
 RETURN jsonb_build_object('organizationId', p_org, 'groundId', p_ground, 'favourite', p_on);
END $$;

-- The caller's bookings that can be reviewed now, with any existing review.
CREATE FUNCTION engagement.cx_reviewable() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('bookingId', b.id, 'organizationId', b.organization_id,
   'groundId', a.ground_id, 'groundName', g.name, 'playedAt', lower(s.period),
   'review', (SELECT engagement.review_json(r, true) FROM engagement.reviews r
              WHERE r.organization_id = b.organization_id AND r.booking_id = b.id))
   ORDER BY lower(s.period) DESC, b.id), '[]'::jsonb)
 FROM reservation.bookings b
 JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
 JOIN venue.playing_areas a ON a.organization_id = s.organization_id AND a.id = s.area_id
 JOIN venue.grounds g ON g.organization_id = a.organization_id AND g.id = a.ground_id
 WHERE b.user_id = reservation.tx_actor()
   AND (b.status = 'COMPLETED' OR (b.status = 'CONFIRMED' AND upper(s.period) <= clock_timestamp()))
   AND lower(s.period) > clock_timestamp() - interval '365 days'
$$;

CREATE FUNCTION engagement.cx_review_submit(p_booking uuid, p_rating int, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); b reservation.bookings; ended timestamptz; r engagement.reviews;
        v_body text := btrim(COALESCE(p_body, ''));
BEGIN
 IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Choose a rating from 1 to 5' USING ERRCODE='22023'; END IF;
 IF char_length(v_body) NOT BETWEEN 5 AND 500 THEN RAISE EXCEPTION 'Enter 5-500 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO b FROM reservation.bookings WHERE id = p_booking AND user_id = u;
 IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE='P0002'; END IF;
 SELECT upper(s.period) INTO ended FROM reservation.match_sessions s WHERE s.organization_id = b.organization_id AND s.id = b.session_id;
 IF NOT (b.status = 'COMPLETED' OR (b.status = 'CONFIRMED' AND ended <= clock_timestamp())) THEN
   RAISE EXCEPTION 'You can review a booking after the match' USING ERRCODE='55000';
 END IF;
 SELECT * INTO r FROM engagement.reviews WHERE organization_id = b.organization_id AND booking_id = b.id FOR UPDATE;
 IF FOUND THEN
   IF r.status = 'HIDDEN' THEN RAISE EXCEPTION 'This review was hidden by pitchGo support' USING ERRCODE='55000'; END IF;
   IF r.rating = p_rating AND r.body = v_body THEN RETURN engagement.review_json(r, true); END IF;
   INSERT INTO engagement.review_history(id, organization_id, review_id, rating, body, changed_at)
   VALUES (gen_random_uuid(), r.organization_id, r.id, r.rating, r.body, clock_timestamp());
   UPDATE engagement.reviews SET rating = p_rating, body = v_body, updated_at = clock_timestamp()
    WHERE organization_id = r.organization_id AND id = r.id RETURNING * INTO r;
 ELSE
   INSERT INTO engagement.reviews(id, organization_id, booking_id, user_id, rating, body, status)
   VALUES (gen_random_uuid(), b.organization_id, b.id, u, p_rating, v_body, 'PUBLISHED') RETURNING * INTO r;
 END IF;
 RETURN engagement.review_json(r, true);
END $$;

-- Visible reviews of one ground, newest first, with its rating. Any signed-in customer may read.
CREATE FUNCTION engagement.cx_ground_reviews(p_org uuid, p_ground uuid, p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor();
        lim int := least(greatest(COALESCE(p_limit, 20), 1), 50); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 IF NOT EXISTS (SELECT 1 FROM venue.grounds WHERE organization_id = p_org AND id = p_ground) THEN
   RAISE EXCEPTION 'Ground not found' USING ERRCODE='P0002';
 END IF;
 RETURN (WITH v AS (
   SELECT r.* FROM engagement.reviews r
   JOIN reservation.bookings b ON b.organization_id = r.organization_id AND b.id = r.booking_id
   JOIN reservation.match_sessions s ON s.organization_id = b.organization_id AND s.id = b.session_id
   JOIN venue.playing_areas a ON a.organization_id = s.organization_id AND a.id = s.area_id
   WHERE r.organization_id = p_org AND a.ground_id = p_ground AND r.status <> 'HIDDEN')
 SELECT jsonb_build_object('total', (SELECT count(*) FROM v), 'limit', lim, 'offset', off,
   'average', (SELECT round(avg(rating)::numeric, 1) FROM v),
   'items', COALESCE((SELECT jsonb_agg(engagement.review_json(p, p.user_id = u) ORDER BY p.created_at DESC, p.id)
      FROM (SELECT * FROM v ORDER BY created_at DESC, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

CREATE FUNCTION engagement.cx_ground_ratings(p_orgs uuid[], p_grounds uuid[]) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor();
BEGIN
 IF p_orgs IS NULL OR p_grounds IS NULL OR cardinality(p_orgs) <> cardinality(p_grounds) OR cardinality(p_orgs) > 200 THEN
   RAISE EXCEPTION 'invalid ground list' USING ERRCODE='22023';
 END IF;
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('organizationId', x.organization_id, 'groundId', x.ground_id,
   'average', x.average, 'reviews', x.reviews)) FROM engagement.rating_rows(p_orgs, p_grounds) x), '[]'::jsonb);
END $$;

-- 5. Owner gateways --------------------------------------------------------------------------
CREATE FUNCTION engagement.owner_org() RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE o uuid := organization.partner_org(reservation.tx_actor());
BEGIN
 IF o IS NULL THEN RAISE EXCEPTION 'Owner access required' USING ERRCODE='42501'; END IF;
 RETURN o;
END $$;

CREATE FUNCTION engagement.owner_reviews(p_limit int, p_offset int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE o uuid := engagement.owner_org();
        lim int := least(greatest(COALESCE(p_limit, 20), 1), 50); off int := greatest(COALESCE(p_offset, 0), 0);
BEGIN
 RETURN (WITH v AS (SELECT * FROM engagement.reviews WHERE organization_id = o AND status <> 'HIDDEN')
 SELECT jsonb_build_object('total', (SELECT count(*) FROM v), 'limit', lim, 'offset', off,
   'average', (SELECT round(avg(rating)::numeric, 1) FROM v),
   'items', COALESCE((SELECT jsonb_agg(engagement.review_json(p, false) ORDER BY p.created_at DESC, p.id)
      FROM (SELECT * FROM v ORDER BY created_at DESC, id LIMIT lim OFFSET off) p), '[]'::jsonb)));
END $$;

CREATE FUNCTION engagement.owner_review_respond(p_review uuid, p_body text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := reservation.tx_actor(); o uuid := engagement.owner_org(); r engagement.reviews;
        v_body text := btrim(COALESCE(p_body, ''));
BEGIN
 IF char_length(v_body) NOT BETWEEN 2 AND 500 THEN RAISE EXCEPTION 'Enter 2-500 characters' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM engagement.reviews WHERE organization_id = o AND id = p_review;
 IF NOT FOUND OR r.status = 'HIDDEN' THEN RAISE EXCEPTION 'Review not found' USING ERRCODE='P0002'; END IF;
 INSERT INTO engagement.review_responses(id, organization_id, review_id, author_id, body, created_at)
 VALUES (gen_random_uuid(), o, r.id, u, v_body, clock_timestamp())
 ON CONFLICT (organization_id, review_id) DO UPDATE SET body = EXCLUDED.body, updated_at = clock_timestamp()
   WHERE engagement.review_responses.body IS DISTINCT FROM EXCLUDED.body;
 RETURN engagement.review_json(r, false);
END $$;

-- 6. Ownership and execute rights ----------------------------------------------------------
DO $$
DECLARE f text;
 helpers text[] := ARRAY['engagement.public_name(text)','engagement.review_ground(uuid,uuid)',
   'engagement.review_json(engagement.reviews,boolean)','engagement.rating_rows(uuid[],uuid[])','engagement.owner_org()'];
 gateways text[] := ARRAY['engagement.cx_favourites()','engagement.cx_favourite_set(uuid,uuid,boolean)',
   'engagement.cx_reviewable()','engagement.cx_review_submit(uuid,int,text)',
   'engagement.cx_ground_reviews(uuid,uuid,int,int)','engagement.cx_ground_ratings(uuid[],uuid[])',
   'engagement.owner_reviews(int,int)','engagement.owner_review_respond(uuid,text)'];
BEGIN
 FOREACH f IN ARRAY helpers || gateways LOOP
   EXECUTE format('ALTER FUNCTION %s OWNER TO pitchgo_engagement_owner', f);
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   -- Schema usage only, so the app can call the gateways; it still has no privilege on any engagement table.
   GRANT USAGE ON SCHEMA engagement TO pitchgo_app;
   FOREACH f IN ARRAY gateways LOOP
     EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO pitchgo_app', f);
   END LOOP;
 END IF;
END $$;
