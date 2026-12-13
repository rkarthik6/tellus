-- Migration 0026 (D15): availability shows maintenance / owner blocks.
-- reservation.available() already refuses quotes over an unreleased maintenance block, but
-- tx_occupancy only reports booking rights, so the grounds list and details screen could show a
-- blocked slot as free until the quote failed. tx_blocked reports the blocks for the same
-- inputs and limits as tx_occupancy; the API marks every overlapping session as taken.
CREATE FUNCTION reservation.tx_blocked(p_orgs uuid[], p_areas uuid[], p_window tstzrange)
RETURNS TABLE(area_id uuid, period tstzrange)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_orgs IS NULL OR p_areas IS NULL OR cardinality(p_orgs) NOT BETWEEN 1 AND 100
    OR cardinality(p_areas) NOT BETWEEN 1 AND 100 OR p_window IS NULL OR isempty(p_window)
    OR lower_inf(p_window) OR upper_inf(p_window) OR upper(p_window)-lower(p_window)>interval '2 days' THEN
   RAISE EXCEPTION 'invalid occupancy request' USING ERRCODE='22023';
 END IF;
 RETURN QUERY
 SELECT DISTINCT x.area_id, m.period
 FROM venue.area_resources x
 JOIN reservation.maintenance_blocks m ON m.organization_id=x.organization_id AND m.resource_id=x.resource_id
 WHERE x.organization_id=ANY(p_orgs) AND x.area_id=ANY(p_areas) AND m.released_at IS NULL AND m.period && p_window;
END $$;

ALTER FUNCTION reservation.tx_blocked(uuid[],uuid[],tstzrange) OWNER TO pitchgo_booking_owner;
REVOKE ALL ON FUNCTION reservation.tx_blocked(uuid[],uuid[],tstzrange) FROM PUBLIC;
DO $$
BEGIN
 IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pitchgo_app') THEN
   GRANT EXECUTE ON FUNCTION reservation.tx_blocked(uuid[],uuid[],tstzrange) TO pitchgo_app;
 END IF;
END $$;
