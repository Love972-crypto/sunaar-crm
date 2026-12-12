-- ============================================================================
-- Day 129 — Automation RUN history (§7.11, ops dashboard). One row per TERMINALLY-processed
-- domain_event whose automation actually did something: a denormalized PER-EVENT rollup the
-- operator dashboard reads cheaply, distinct from the two existing tables it summarizes:
--   • domain_events    = the internal bus ledger (status/attempts/matched_rule_ids/timestamps).
--   • automation_action_log = the PER-ACTION outcome trace (done/failed/blocked/skipped + error).
-- A run row is the per-EVENT rollup (matched-rule count + action done/failed/blocked/skipped counts
-- + latency + outcome); the dashboard links a run → its automation_action_log rows for the drill.
-- One run = one terminally-processed event (reconciles with the Day-128 per-EVENT rate unit).
--
-- WHICH events get a row (written ONLY by jobs/automationDispatcher.js):
--   • outcome='processed'      — matched ≥1 rule and ran its actions (the common case).
--   • outcome='generation_cap' — anti-loop cap hit; actions skipped (a runaway-cascade signal).
--   • outcome='error'          — sidelined to status='error' at maxAttempts (written from bumpAttempt's
--                                own txn, since the claim txn rolled back — the ONLY place errors surface).
--   NO row for: a rate-DEFER (not terminal) or a NO-MATCH event (matched 0 rules). Recording no-match
--   would grow this table at the FULL domain_events volume and bury the ops signal — deliberately omitted
--   (no-match events remain queryable in domain_events via ix_domain_events_tenant_time if ever needed).
--
-- event_id is a SOFT reference to domain_events.id with NO hard FK — matching automation_action_log
-- and webhook_deliveries: domain_events are drained/PURGED over time while run history is RETAINED, and
-- a CASCADE FK would silently destroy that history (the table's entire reason to exist). A future
-- maintainer must NOT "add the FK for consistency".
--
-- RETENTION: this table grows one row per processed-with-actions event, FOREVER. Accepted UNBOUNDED for
-- V1 (Sprint 26) — like webhook_deliveries, which also shipped without a sweeper. The no-match omission
-- keeps growth proportional to MATCHED-event volume (small), and ix_automation_runs_tenant_time keeps
-- dashboard reads O(log n) at any size. A retention sweeper (callLogRetentionSweeper pattern) is a
-- Sprint 28+ follow-up if volume warrants.
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-automation-runs.sql
--     npm run migrate:rls   ← REQUIRED: automation_runs is a NEW tenant-scoped table appended to the
--                             db/rls.sql FOREACH. Written by the dispatcher on adminPool (platform_all_)
--                             AND read by the admin dashboard on req.db (tenant_iso_). OMISSION = a
--                             SILENT cross-tenant leak of one tenant's automation run history.
--   Registered in db/migrate-all.js `beforeRls` (AFTER migrate-webhook-deliveries.sql) so a fresh-DB
--   migrate:all creates it BEFORE the RLS FOREACH step. event_id has no FK, so only tenants must precede it.
-- ============================================================================

BEGIN;

-- An ORPHAN automation_runs (id/event_id BIGINT, per-RULE, with action_results/context_summary/
-- started_at/finished_at) survives from an abandoned PRE-Day-132 iteration — the same dead machinery
-- migrate-drop-orphan-automation-triggers.sql cleans up. Verified empty, no FK dependents, referenced by
-- NO committed code. Drop it so the canonical per-EVENT (UUID) table below can be created. GUARDED on the
-- bigint event_id shape → fully idempotent: a re-run finds the new UUID table and this is a no-op.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'anvatrix' AND table_name = 'automation_runs'
       AND column_name = 'event_id' AND data_type = 'bigint'
  ) THEN
    DROP TABLE anvatrix.automation_runs CASCADE;
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS anvatrix.automation_runs (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  event_id           UUID NOT NULL,        -- SOFT ref to domain_events.id (NO FK — events get purged)
  event_type         TEXT NOT NULL,
  outcome            TEXT NOT NULL CHECK (outcome IN ('processed', 'generation_cap', 'error')),
  matched_rule_count SMALLINT NOT NULL DEFAULT 0,
  -- Per-action rollup (from automation_action_log). blocked/failed are COUNTS, NOT outcomes: a send
  -- silently skipped at runtime (no consent / do_not_contact / quiet hours / unapproved template) shows
  -- outcome='processed' with actions_blocked>0 — this is how the dashboard finally surfaces blocked sends.
  actions_done       SMALLINT NOT NULL DEFAULT 0,
  actions_failed     SMALLINT NOT NULL DEFAULT 0,
  actions_blocked    SMALLINT NOT NULL DEFAULT 0,
  actions_skipped    SMALLINT NOT NULL DEFAULT 0,
  last_error         TEXT,                 -- the failing/blocked reason (drill summary)
  occurred_at        TIMESTAMPTZ NOT NULL, -- DOMAIN time (the event's occurred_at), NOT insert time
  processed_at       TIMESTAMPTZ NOT NULL, -- terminal flip / sideline time
  latency_ms         INTEGER,              -- processed_at − occurred_at, clamped ≥ 0
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Exactly-once fence: one run row per event. event_id is a domain_events UUID PK → globally unique, so
-- tenant_id in the key is redundant. The dispatcher INSERTs with ON CONFLICT (event_id) DO NOTHING, so a
-- sequential retry (transient throw → rollback → re-claim → re-run) can never write a second row.
CREATE UNIQUE INDEX IF NOT EXISTS ux_automation_runs_event
  ON anvatrix.automation_runs (event_id);

-- Dashboard list + summary: newest-first per tenant. Keeps reads O(log n) regardless of table size
-- (the mitigation that makes the accepted-unbounded retention safe). occurred_at = the keyset sort key.
CREATE INDEX IF NOT EXISTS ix_automation_runs_tenant_time
  ON anvatrix.automation_runs (tenant_id, occurred_at DESC);

COMMIT;
