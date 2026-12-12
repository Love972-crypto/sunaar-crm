-- ============================================================================
-- Day 123 — Workflow Automation engine: the RULE STORE (Finalblueprint §6.2 + §7.11).
-- The `automations` table holds per-tenant rules (trigger + JSONLogic conditions + actions).
-- The Day-121 dispatcher's consume() loads the tenant's enabled rules WHERE
-- trigger->>'event_type' = the event's type, evaluates the conditions (services/jsonLogic.js,
-- a SAFE bounded subset evaluator) against an enriched event context, and records which
-- rule(s) matched on domain_events.matched_rule_ids. ACTION EXECUTION is Day 124 — `actions`
-- is stored here but inert today.
--
-- 🚩 OWNER runs (additive / idempotent):
--     node db/run-sql.js migrate-automations.sql
--     npm run migrate:rls   ← REQUIRED: automations is a NEW tenant-scoped table appended to the
--                             db/rls.sql FOREACH. It is read CROSS-TENANT by the dispatcher on
--                             adminPool (needs platform_all_) AND written by the tenant CRUD route
--                             on req.db (needs tenant_iso_). OMISSION = a SILENT cross-tenant leak
--                             (one tenant's rules matched/acted on another's events).
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-domain-events.sql (the
--   matched_rule_ids ALTER below targets domain_events, which that migration creates).
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.automations (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name         TEXT NOT NULL,
  enabled      BOOLEAN NOT NULL DEFAULT TRUE,
  -- {event_type: <a DOMAIN_EVENT_TYPES string>, conditions: <JSONLogic subset>, idle_minutes?: int}.
  -- conditions is validated at write-time (routes/automations.js) AND re-validated at eval-time
  -- (services/jsonLogic.js) — a DB-seeded/backfilled rule can never bypass the safe-op allowlist.
  trigger      JSONB NOT NULL,
  -- [{type, params}] — STORED but INERT on Day 123. Day 124 executes them in priority order.
  actions      JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- Lower int = higher precedence. consume() orders matches priority ASC, created_at ASC, id ASC.
  priority     INTEGER NOT NULL DEFAULT 100,
  -- §7.11 rule-store dedupe_key — RULE identity (NOT the event ledger's dedupe_key, a different
  -- table/fence). PER-TENANT partial-unique below (NEVER a global UNIQUE — that would let one
  -- tenant's key block another's). Column created now; its enforcement in matching is Day-129.
  dedupe_key   TEXT,
  created_by   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Hot path: the dispatcher's per-event lookup is (tenant_id, trigger->>'event_type') over ENABLED
-- rules only. Functional partial index keeps it a sargable seek, not a per-event seq-scan.
CREATE INDEX IF NOT EXISTS ix_automations_dispatch
  ON anvatrix.automations (tenant_id, (trigger->>'event_type'))
  WHERE enabled = TRUE;

-- Rule-store idempotency fence (per-tenant, NULL-allowed). NEVER global.
CREATE UNIQUE INDEX IF NOT EXISTS ux_automations_dedupe
  ON anvatrix.automations (tenant_id, dedupe_key)
  WHERE dedupe_key IS NOT NULL;

-- Day-123: record which rule(s) matched each event, for the Day-129 ops trace + tests. UUID[] so a
-- multi-match (one event firing several rules) is preserved in priority order. consume() writes it.
ALTER TABLE anvatrix.domain_events ADD COLUMN IF NOT EXISTS matched_rule_ids UUID[];

-- Idle scan (jobs/timeTriggerSweeper.scanIdle): customers untouched past a rule's idle window.
-- Cross-tenant sweep index (no tenant_id lead, like ix_cust_sla_breach). The partial predicate is
-- byte-identical to the scanIdle WHERE so the index is used: assigned, live, non-won/lost rows.
CREATE INDEX IF NOT EXISTS ix_cust_idle_scan
  ON anvatrix.customers (last_contacted_at)
  WHERE deleted_at IS NULL
    AND assigned_agent_id IS NOT NULL
    AND lifecycle_stage NOT IN ('won', 'lost');

COMMIT;
