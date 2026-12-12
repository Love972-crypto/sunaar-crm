-- Production live movement route support.
--
-- Additive/idempotent. A trip snapshots its effective collector policy so a
-- later admin setting change cannot make an already-running phone disagree with
-- the server. Existing sessions pre-date the 5s live default: backfill them from
-- their tenant's current settings, falling back to the legacy 30s/100 policy.

ALTER TABLE anvatrix.movement_sessions
  ADD COLUMN IF NOT EXISTS effective_tracking_interval_s INTEGER,
  ADD COLUMN IF NOT EXISTS effective_batch_max_points INTEGER;

UPDATE anvatrix.movement_sessions s
   SET effective_tracking_interval_s = COALESCE(
         s.effective_tracking_interval_s,
         GREATEST(5, LEAST(600, COALESCE(
           (SELECT ms.tracking_interval_s
              FROM anvatrix.movement_settings ms
             WHERE ms.tenant_id=s.tenant_id),
           30
         )))
       ),
       effective_batch_max_points = COALESCE(
         s.effective_batch_max_points,
         GREATEST(1, LEAST(100, COALESCE(
           (SELECT ms.batch_max_points
              FROM anvatrix.movement_settings ms
             WHERE ms.tenant_id=s.tenant_id),
           100
         )))
       )
 WHERE s.effective_tracking_interval_s IS NULL
    OR s.effective_batch_max_points IS NULL;

ALTER TABLE anvatrix.movement_sessions
  ALTER COLUMN effective_tracking_interval_s SET DEFAULT 5,
  ALTER COLUMN effective_tracking_interval_s SET NOT NULL,
  ALTER COLUMN effective_batch_max_points SET DEFAULT 100,
  ALTER COLUMN effective_batch_max_points SET NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.movement_sessions'::regclass
       AND conname='movement_sessions_effective_tracking_interval_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_effective_tracking_interval_check
      CHECK (effective_tracking_interval_s BETWEEN 5 AND 600);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.movement_sessions'::regclass
       AND conname='movement_sessions_effective_batch_max_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_effective_batch_max_check
      CHECK (effective_batch_max_points BETWEEN 1 AND 100);
  END IF;
END $$;

-- Existing tenant settings (including customized 30s/other cadences) are
-- deliberately NOT updated: only newly inserted settings rows use 5 seconds.

ALTER TABLE anvatrix.movement_settings
  ALTER COLUMN tracking_interval_s SET DEFAULT 5;

-- db/run-sql.js sends this multi-statement file as one unit, so use the normal
-- idempotent form rather than CREATE INDEX CONCURRENTLY inside an implicit block.
CREATE INDEX IF NOT EXISTS ix_movement_points_movement_cursor
  ON anvatrix.movement_points (movement_id, id);

-- New/changed rows can never carry a negative session duration.  NOT VALID is
-- deliberate: it starts enforcing the invariant immediately without making a
-- deployment fail on an unknown legacy row; the API also clamps legacy reads.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.movement_sessions'::regclass
       AND conname='movement_sessions_end_after_start_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_end_after_start_check
      CHECK (ended_at IS NULL OR ended_at >= started_at) NOT VALID;
  END IF;
END $$;

-- Repair the legacy rollup that counted straight chords over screen-off/no-GPS
-- gaps as travelled distance.  Raw coordinates and the original per-point
-- audit remain untouched; only the public session aggregate becomes factual.
WITH ordered AS (
  SELECT p.id, p.movement_id, p.segment_distance_m, p.recorded_at,
         p.is_mock, p.gps_accuracy_m, p.speed_kmh,
         lag(p.recorded_at) OVER w AS previous_at,
         lag(p.is_mock) OVER w AS previous_is_mock,
         lag(p.gps_accuracy_m) OVER w AS previous_accuracy_m,
         s.effective_tracking_interval_s
    FROM anvatrix.movement_points p
    JOIN anvatrix.movement_sessions s ON s.id=p.movement_id
  WINDOW w AS (PARTITION BY p.movement_id ORDER BY p.recorded_at, p.id)
), factual AS (
  SELECT movement_id,
         LEAST(2147483647::bigint, COALESCE(sum(
           CASE
             WHEN previous_at IS NOT NULL
              AND recorded_at > previous_at
              AND extract(epoch FROM (recorded_at - previous_at))
                    <= GREATEST(30.0, effective_tracking_interval_s * 2.5)
              AND is_mock = FALSE AND COALESCE(previous_is_mock, FALSE) = FALSE
              AND COALESCE(gps_accuracy_m, 0) <= 150
              AND COALESCE(previous_accuracy_m, 0) <= 150
              AND COALESCE(speed_kmh, 0) <= 120
             THEN COALESCE(segment_distance_m, 0)
             ELSE 0
           END
         ), 0))::integer AS distance_m
    FROM ordered
   GROUP BY movement_id
)
UPDATE anvatrix.movement_sessions s
   SET distance_m=f.distance_m,
       updated_at=now()
  FROM factual f
 WHERE f.movement_id=s.id
   AND s.distance_m IS DISTINCT FROM f.distance_m;
