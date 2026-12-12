-- ============================================================================
-- WHAT THIS DOES   (run ONCE, by hand, Neon SQL editor — owner only)
-- ----------------------------------------------------------------------------
-- Adds the failed-payment / dunning tracking columns to tenant_subscriptions
-- (apptask Day 35 T3/T4):
--   • retry_count    — failed-charge strike counter (3 strikes → suspended)
--   • past_due_since  — when the first failure happened (drives the T+3/T+7/T+14 clock)
--   • dunning_stage   — last dunning email sent (0 none · 1 T+0 · 2 T+3 · 3 T+7 · 4 suspended)
--
-- Until this runs, the webhook's dunning side-effects + the sweeper no-op safely
-- (they're wrapped in try/catch). Safe to re-run (ADD COLUMN IF NOT EXISTS).
-- ============================================================================

ALTER TABLE anvatrix.tenant_subscriptions
  ADD COLUMN IF NOT EXISTS retry_count    INTEGER     NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS past_due_since TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS dunning_stage  SMALLINT    NOT NULL DEFAULT 0;

-- The sweeper scans past_due / suspended subs by their clock.
CREATE INDEX IF NOT EXISTS ix_tenant_subs_dunning
  ON anvatrix.tenant_subscriptions (status, past_due_since)
  WHERE past_due_since IS NOT NULL;
