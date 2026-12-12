SET search_path = anvatrix, public;

-- =====================================================================================
-- migrate-call-logs-install-independent-dedupe.sql
-- STOP call_logs duplicates on reinstall by removing device_install_id from the dedupe IDENTITY.
--
-- WHY: device_install_id is minted per-INSTALL in app-private storage (wiped on uninstall,
-- allowBackup=false), so a reinstall mints a NEW one. device_call_id = sha256(number|date_ms|type)
-- is install-INDEPENDENT, so the SAME physical call re-syncs with the SAME device_call_id but a NEW
-- device_install_id → the 4-column UNIQUE (tenant, agent, device_install_id, device_call_id) does not
-- match → a fresh INSERT → an exact-duplicate row. Fix: make the dedupe identity
-- (tenant_id, agent_user_id, device_call_id) — device_install_id STAYS as a diagnostic column, just
-- out of the identity. Backend-only; no app release; every already-installed device is fixed at once.
--
-- ⚠️ DEPLOY ORDER (opposite of the usual "deploy code first"): this migration MUST run BEFORE the
--    matching backend code (upsertCallLog ON CONFLICT (tenant, agent, device_call_id)) is deployed.
--    If the new code hits a DB that still lacks the 3-column constraint, every /v1/calls/sync POST
--    500s (Postgres 42P10 "no unique or exclusion constraint matching the ON CONFLICT specification").
--
-- Idempotent + self-contained (does its own merge so it never depends on migrate-dedupe-call-logs.sql
-- having run). ⚠️ DESTRUCTIVE (merges duplicate rows). TAKE A BACKUP FIRST. The ADD CONSTRAINT builds
-- a plain UNIQUE index that briefly locks call_logs for writes — run off-hours on a busy tenant.
-- If the ADD CONSTRAINT step aborts with a duplicate-key error (a device reinstalled + synced during
-- the run, under the still-live old code), just re-run `npm run migrate:all` — it is idempotent and
-- the re-run re-merges that new duplicate, then succeeds. Running at low call volume avoids this.
-- =====================================================================================

-- 1. Self-contained merge of any (tenant, agent, device_call_id) duplicates already in the table, so
--    the new UNIQUE constraint below can be created. Same keep-priority + note re-pointing as
--    migrate-dedupe-call-logs.sql. (device_call_id's hash folds in date_ms → occurred_at 1:1, so this
--    is a strict subset of what the occurred_at cleanup covers; kept here as belt-and-suspenders.)
DROP TABLE IF EXISTS _dedupe_dcid_map;

CREATE TEMP TABLE _dedupe_dcid_map AS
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
           PARTITION BY cl.tenant_id, cl.agent_user_id, cl.device_call_id
           ORDER BY
             COALESCE(r.active_rec_count, 0)           DESC,
             COALESCE(r.rec_count, 0)                  DESC,
             (cl.call_type IN ('incoming','outgoing')) DESC,
             cl.duration_seconds                       DESC,
             (cl.customer_id IS NOT NULL)              DESC,
             cl.created_at ASC,
             cl.id ASC
         ) AS keep_id
    FROM anvatrix.call_logs cl
    LEFT JOIN rec r ON r.call_log_id = cl.id
  WINDOW grp AS (
    PARTITION BY cl.tenant_id, cl.agent_user_id, cl.device_call_id
  )
)
SELECT id, keep_id, duration_seconds, customer_id
  FROM ranked
 WHERE grp_size > 1;

UPDATE anvatrix.call_logs cl
   SET duration_seconds = GREATEST(cl.duration_seconds, agg.max_duration),
       customer_id = COALESCE(cl.customer_id, agg.any_customer),
       updated_at = now()
  FROM (
    SELECT keep_id,
           max(duration_seconds) AS max_duration,
           (min(customer_id::text) FILTER (WHERE customer_id IS NOT NULL))::uuid AS any_customer
      FROM _dedupe_dcid_map
     GROUP BY keep_id
  ) agg
 WHERE cl.id = agg.keep_id;

UPDATE anvatrix.call_notes n
   SET call_log_id = m.keep_id
  FROM _dedupe_dcid_map m
 WHERE n.call_log_id = m.id
   AND m.id <> m.keep_id;

DELETE FROM anvatrix.call_logs cl
 USING _dedupe_dcid_map m
 WHERE cl.id = m.id
   AND m.id <> m.keep_id;

DROP TABLE IF EXISTS _dedupe_dcid_map;

-- 2. Add the install-independent UNIQUE identity. The OLD 4-column UNIQUE is left in place ON PURPOSE:
--    it is strictly LOOSER than this 3-column one, so once this holds the old one can never fire —
--    harmless, and dropping an inline-created (auto-named) constraint safely would need a fragile
--    name lookup. The new upsert targets THIS constraint by its column list. Idempotent add (Postgres
--    has no ADD CONSTRAINT IF NOT EXISTS), guarded by a pg_constraint column-set check.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint c
      JOIN pg_class t ON t.oid = c.conrelid
      JOIN pg_namespace n ON n.oid = t.relnamespace
     WHERE n.nspname = 'anvatrix'
       AND t.relname = 'call_logs'
       AND c.contype = 'u'
       AND (
         SELECT array_agg(a.attname::text ORDER BY a.attname)
           FROM unnest(c.conkey) k
           JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k
       ) = ARRAY['agent_user_id', 'device_call_id', 'tenant_id']
  ) THEN
    ALTER TABLE anvatrix.call_logs
      ADD CONSTRAINT call_logs_tenant_agent_devicecall_key
      UNIQUE (tenant_id, agent_user_id, device_call_id);
  END IF;
END $$;
