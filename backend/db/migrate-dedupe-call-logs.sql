SET search_path = anvatrix, public;

-- =====================================================================================
-- migrate-dedupe-call-logs.sql — merge DUPLICATE call_logs rows created by call-type churn.
--
-- WHY (two sources, same symptom):
--   1) REINSTALL (dominant): the dedupe key is (tenant, agent, device_install_id, device_call_id).
--      Uninstall + reinstall mints a NEW device_install_id, so the SAME call re-synced afterwards
--      lands under a new key and dodges the ON CONFLICT → an exact-duplicate row (same number, type,
--      time, duration — as seen in the owner's export).
--   2) CALL-TYPE CHURN: device_call_id = sha256(number | date_ms | call_type); when a device reports
--      a call's TYPE differently across re-scans (a real direction, then an OEM value that maps to
--      'unknown'/'missed'), the hash changes and the same call is inserted twice.
--
-- IDENTITY: two rows are the SAME physical call iff they share
--   (tenant_id, agent_user_id, occurred_at).
-- occurred_at is the exact CallLog DATE (millisecond precision) — one agent cannot start two calls at
-- the same instant — so this key can NEVER merge genuinely-distinct calls. device_install_id AND
-- device_call_id are DELIBERATELY EXCLUDED so this catches BOTH sources above (a reinstall changes
-- device_install_id; type churn changes device_call_id — occurred_at is stable through both).
--
-- SAFETY: the KEEP row per group is the one that holds a recording (active first), then a real
-- direction, then the longest call, then a matched customer. Its recording + notes survive; each
-- DROPPED row's redundant recording cascades away with it (call_recordings has
-- UNIQUE(tenant_id, call_log_id) + ON DELETE CASCADE, and a recording only ever exists on an
-- incoming/outgoing row, so a dropped row can never hold the group's only recording). call_notes
-- are re-pointed to the keep row BEFORE the delete so ON DELETE CASCADE cannot take them.
--
-- Idempotent (a second run finds no >1 groups → no-op) and safe on an empty table.
-- ⚠️ DESTRUCTIVE: deletes the redundant rows. TAKE A BACKUP FIRST. Best run AFTER the call-type
-- mapping fix lands, otherwise new duplicates keep forming.
-- =====================================================================================

DROP TABLE IF EXISTS _dedupe_call_map;

-- Every row that sits in a duplicate group (grp_size > 1), tagged with the id of the row we KEEP.
CREATE TEMP TABLE _dedupe_call_map AS
WITH rec AS (
  SELECT call_log_id,
         count(*)                                  AS rec_count,
         count(*) FILTER (WHERE status = 'active') AS active_rec_count
    FROM anvatrix.call_recordings
   GROUP BY call_log_id
),
ranked AS (
  SELECT cl.id,
         cl.duration_seconds,
         cl.customer_id,
         count(*) OVER grp AS grp_size,
         first_value(cl.id) OVER (
           PARTITION BY cl.tenant_id, cl.agent_user_id, cl.occurred_at
           ORDER BY
             COALESCE(r.active_rec_count, 0)           DESC,  -- keep an uploaded recording
             COALESCE(r.rec_count, 0)                  DESC,  -- else any recording
             (cl.call_type IN ('incoming','outgoing')) DESC,  -- else a real direction
             cl.duration_seconds                       DESC,  -- else the longest call
             (cl.customer_id IS NOT NULL)              DESC,  -- else a matched customer
             cl.created_at ASC,                               -- deterministic tiebreak
             cl.id ASC
         ) AS keep_id
    FROM anvatrix.call_logs cl
    LEFT JOIN rec r ON r.call_log_id = cl.id
  WINDOW grp AS (
    PARTITION BY cl.tenant_id, cl.agent_user_id, cl.occurred_at
  )
)
SELECT id, keep_id, duration_seconds, customer_id
  FROM ranked
 WHERE grp_size > 1;

-- Heal the keep row from the whole group: never shorten a real call, and fill a matched customer
-- if the keep row lacked one.
UPDATE anvatrix.call_logs cl
   SET duration_seconds = GREATEST(cl.duration_seconds, agg.max_duration),
       customer_id = COALESCE(cl.customer_id, agg.any_customer),
       updated_at = now()
  FROM (
    SELECT keep_id,
           max(duration_seconds) AS max_duration,
           -- uuid has no min() aggregate in Postgres; pick any deterministic non-null
           -- customer from the group via text, then cast back (intent = "fill a matched
           -- customer if the keep row lacked one").
           (min(customer_id::text) FILTER (WHERE customer_id IS NOT NULL))::uuid AS any_customer
      FROM _dedupe_call_map
     GROUP BY keep_id
  ) agg
 WHERE cl.id = agg.keep_id;

-- Re-point child coaching notes onto the keep row BEFORE deleting (else CASCADE would take them).
UPDATE anvatrix.call_notes n
   SET call_log_id = m.keep_id
  FROM _dedupe_call_map m
 WHERE n.call_log_id = m.id
   AND m.id <> m.keep_id;

-- Delete the redundant duplicate rows (each dropped row's redundant recording cascades with it).
DELETE FROM anvatrix.call_logs cl
 USING _dedupe_call_map m
 WHERE cl.id = m.id
   AND m.id <> m.keep_id;

DROP TABLE IF EXISTS _dedupe_call_map;
