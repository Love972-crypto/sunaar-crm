-- ============================================================================
-- GPStacking — road-snapped trail cache (Google Roads API "Snap to Roads").
-- ============================================================================
-- Owner-hand, idempotent, ADDITIVE. Four nullable columns on the already-RLS-enabled
-- `movement_sessions` table cache segmented road-snapped paths for a COMPLETED trip, so the
-- (billed) Roads API is called at most ONCE per trip:
--   route_points      — JSONB array of [lat,lng] pairs: the snapped, road-hugging path.
--   route_computed_at — when the snap was computed (NULL ⟺ not snapped yet).
--
-- routes/movement.js /trail lazily snaps an ENDED trip on first view, caches here, then serves the
-- cached segments. The code deploys BEFORE this runs: /trail probes every optional column and
-- keeps working with timestamp-derived raw segments until the owner applies this migration.
--
-- afterRls (movement_sessions is already in the db/rls.sql FOREACH → additive ALTER, no rls.sql
-- change). Register in migrate-all.js afterRls (after migrate-movement-consent.sql).
-- ============================================================================

ALTER TABLE anvatrix.movement_sessions
  ADD COLUMN IF NOT EXISTS route_points JSONB,
  ADD COLUMN IF NOT EXISTS route_segments JSONB,
  ADD COLUMN IF NOT EXISTS route_source_max_point_id BIGINT,
  ADD COLUMN IF NOT EXISTS route_computed_at TIMESTAMPTZ;

-- route_points is kept only for legacy clients and is NULL when a trip has
-- more than one proven-continuous run. route_segments is the authoritative
-- cache. route_source_max_point_id prevents a pre-final-drain cache from being
-- served after delayed offline points arrive.
