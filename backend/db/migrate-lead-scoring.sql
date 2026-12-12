-- ============================================================================
-- migrate-lead-scoring.sql — D166 rule-based lead scoring V1 (apptask Week 34).
--
-- Additive columns on the already-RLS-enabled anvatrix.customers table → registered in
-- db/migrate-all.js afterRls, and NO db/rls.sql change (no new table; customers is already
-- in the FOREACH loop).
--
-- score_computed is the MACHINE-owned rule score. It is DELIBERATELY SEPARATE from
-- customers.score_current: score_current is aliased to {var:score} in services/ruleEngine.js
-- enrich(), so writing it would make every tenant's `{var:score} > N` automation rule fire on
-- a recompute (mass auto-tasks / WhatsApp / notifications = an automation storm). The scoring
-- sweeper (jobs/leadScoringSweeper.js) writes score_computed ONLY and emits NO domain event.
--
-- 🚩 OWNER runs (idempotent — additive columns + one partial index, safe to re-run):
--     cd backend && node db/run-sql.js migrate-lead-scoring.sql
--   (No `npm run migrate:rls` needed — customers is already RLS-enabled; no new table.)
-- ============================================================================

BEGIN;

-- The computed 0..100 rule score, its breakdown (explainability — "why 80?"), the model
-- version (so a future re-weighting can be detected), and the recompute lease/timestamp.
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS score_computed       INTEGER
  CHECK (score_computed IS NULL OR (score_computed >= 0 AND score_computed <= 100));
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS score_computed_at    TIMESTAMPTZ;
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS score_breakdown      JSONB;
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS score_model_version  TEXT;

-- Sweeper claim hot-path: un-scored (NULL, picked FIRST) or stale rows. Cross-tenant, like
-- ix_cust_sla_breach (the sweeper sweeps every tenant on adminPool), so NOT tenant-leading.
CREATE INDEX IF NOT EXISTS ix_cust_score_recompute
  ON anvatrix.customers (score_computed_at NULLS FIRST)
  WHERE deleted_at IS NULL;

COMMIT;
