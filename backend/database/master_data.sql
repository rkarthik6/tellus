-- Reference data used by the API (backend/app/master_data.py). Administrative migration.
-- Idempotent: ids are derived from the natural keys, and existing rows are left in place.

-- States hosting the supported cities (ISO 3166-2:IN codes).
INSERT INTO master.states(id,country_id,code,name)
SELECT md5('state:IN:'||s.code)::uuid, c.id, s.code, s.name
FROM (VALUES ('KA','Karnataka'),('TG','Telangana'),('TN','Tamil Nadu')) AS s(code,name)
JOIN master.countries c ON c.code='IN'
ON CONFLICT(country_id,code) DO NOTHING;

-- Cities offered by the app (/api/v1/cities).
INSERT INTO master.cities(id,state_id,name)
SELECT md5('city:IN:'||x.state||':'||x.name)::uuid, s.id, x.name
FROM (VALUES ('Bengaluru','KA'),('Chennai','TN'),('Coimbatore','TN'),('Hyderabad','TG'),('Tiruppur','TN')) AS x(name,state)
JOIN master.countries c ON c.code='IN'
JOIN master.states s ON s.country_id=c.id AND s.code=x.state
ON CONFLICT(state_id,name) DO NOTHING;

-- Match formats accepted by the profile and owner APIs. T10/T20 were seeded by hardening.sql.
INSERT INTO master.match_formats(id,code,name,overs) VALUES
 (md5('match_format:ODI')::uuid,'ODI','Fifty overs',50),
 (md5('match_format:TEST')::uuid,'TEST','Multi-day, unlimited overs',NULL)
ON CONFLICT(code) DO NOTHING;

-- Facilities shown on ground details.
INSERT INTO master.facility_types(id,code,name) VALUES
 (md5('facility_type:PARKING')::uuid,'PARKING','Parking'),
 (md5('facility_type:CHANGING_ROOMS')::uuid,'CHANGING_ROOMS','Changing rooms'),
 (md5('facility_type:FLOODLIGHTS')::uuid,'FLOODLIGHTS','Floodlights')
ON CONFLICT(code) DO NOTHING;

-- Cancellation reasons (proposed list; reservation.cancel_paid requires one).
INSERT INTO master.cancellation_reasons(id,code,description) VALUES
 (md5('cancellation_reason:PLANS_CHANGED')::uuid,'PLANS_CHANGED','Plans changed'),
 (md5('cancellation_reason:WEATHER')::uuid,'WEATHER','Bad weather'),
 (md5('cancellation_reason:TEAM_UNAVAILABLE')::uuid,'TEAM_UNAVAILABLE','Not enough players'),
 (md5('cancellation_reason:GROUND_UNAVAILABLE')::uuid,'GROUND_UNAVAILABLE','Ground unavailable'),
 (md5('cancellation_reason:BOOKED_BY_MISTAKE')::uuid,'BOOKED_BY_MISTAKE','Booked by mistake'),
 (md5('cancellation_reason:OTHER')::uuid,'OTHER','Other')
ON CONFLICT(code) DO NOTHING;

-- Remove placeholder reasons written by older database tests (code = own id, description 'test')
-- that nothing references. Referenced ones are left alone with their synthetic bookings.
DELETE FROM master.cancellation_reasons r
WHERE r.description='test' AND r.code=r.id::text
  AND NOT EXISTS(SELECT 1 FROM reservation.cancellations c WHERE c.reason_id=r.id);
