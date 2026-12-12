-- ============================================================================
-- Day 122 — Time-trigger cron scanner (§7.11): month-day expression indexes on
-- customers.dob / customers.doa so the per-minute, cross-tenant birthday/anniversary
-- scan (jobs/timeTriggerSweeper.js) is INDEX-driven, not a full seq-scan of every
-- tenant's customers every 60s.
--
-- The sweeper matches a DATE birthday/anniversary against branch-local "today" by its
-- (month, day) — year-insensitive. The indexed expression here MUST stay byte-identical
-- to the scan's WHERE expression (EXTRACT(MONTH FROM dob) / EXTRACT(DAY FROM dob), no
-- cast) or Postgres silently ignores the index. The partial predicate is kept MINIMAL
-- (dob/doa NOT NULL + not soft-deleted) so the mutable residual filters the sweeper also
-- applies (do_not_contact, lifecycle_stage) can NEVER drift the index out of use.
--
-- These are CROSS-TENANT sweep indexes, deliberately NOT led by tenant_id — same as the
-- existing ix_cust_sla_breach (schema.sql) which slaSweeper uses cross-tenant. The cardinal
-- "tenant_id first" rule is for tenant-scoped request queries, not background sweep paths.
--
-- 🚩 OWNER runs (additive / idempotent — no RLS change; customers already has RLS):
--     node db/run-sql.js migrate-time-trigger-indexes.sql
--   Registered in db/migrate-all.js `afterRls` (pure additive index, no new table → no RLS step).
-- VERIFY before enabling the sweeper: EXPLAIN (ANALYZE) the birthday scan and confirm an
-- Index/Bitmap Index Scan on ix_cust_dob_md (NOT a Seq Scan).
-- ============================================================================

BEGIN;

-- Birthday scan: customers whose dob month-day = branch-local today's month-day.
CREATE INDEX IF NOT EXISTS ix_cust_dob_md
  ON anvatrix.customers (EXTRACT(MONTH FROM dob), EXTRACT(DAY FROM dob))
  WHERE dob IS NOT NULL AND deleted_at IS NULL;

-- Anniversary scan: same shape on doa (date of anniversary).
CREATE INDEX IF NOT EXISTS ix_cust_doa_md
  ON anvatrix.customers (EXTRACT(MONTH FROM doa), EXTRACT(DAY FROM doa))
  WHERE doa IS NOT NULL AND deleted_at IS NULL;

COMMIT;
