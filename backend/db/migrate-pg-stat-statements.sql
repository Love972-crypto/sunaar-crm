-- ============================================================================
-- Day 203 — enable pg_stat_statements: the fleet-wide hot-query ranking source
-- (docs/DAY203-PLAN.md / docs/QUERY-PERF-D203.md).
--
-- WHY: nothing in the stack records which queries are actually hot. D201's tracing
-- samples per-REQUEST spans; this extension aggregates per-STATEMENT totals
-- (calls, total/mean exec time, rows) across everything — request paths AND the
-- ~24 background sweepers.
--
-- NEON REALITY (owner, read this):
--   • Run this on PROD specifically. The dev compute AUTOSUSPENDS on idle and the
--     counters reset on every suspend — dev numbers are near-meaningless. Prod
--     stays awake (sweepers poll), so its counters accumulate honestly.
--   • Neon preloads the library; CREATE EXTENSION needs no restart. ~seconds.
--   • Reversible anytime: DROP EXTENSION pg_stat_statements;
--   • Give it a 48-72h accumulation window before trusting a ranking. The Day-203
--     index rulings do NOT depend on this (they are structurally proven) — this
--     feeds the NEXT audit round + the unused-index observation window.
--
-- Reader: owner-pool CLI only (psql / Neon console). No app-role grants, no HTTP
-- surface — pg_stat_statements exposes OTHER sessions' query text, which is not
-- something the app roles should ever read.
--
-- 🚩 OWNER runs:  cd backend && node db/run-sql.js migrate-pg-stat-statements.sql
--    Registered in db/migrate-all.js `afterRls`; verified by db/check-migrations.js.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

COMMIT;
