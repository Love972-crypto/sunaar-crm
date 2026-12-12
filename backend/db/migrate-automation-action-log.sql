-- ============================================================================
-- Day 124 — Action execution idempotency fence + per-action outcome record (§7.11).
-- When a matched rule's actions run, EACH action gets a row here keyed UNIQUE on
-- (tenant_id, event_id, automation_id, action_index). It is the SOLE idempotency fence
-- for the whole action library:
--   • DB-mutating actions (create_task/tag_add/move_stage/assign_lead) write their 'done'
--     row INSIDE the per-event withTenant txn — atomic with the mutation, so a retry skips it.
--   • External/irreversible actions (send_template/webhook_call/escalate) write 'done' on
--     adminPool AUTOCOMMIT right after the side-effect, so the fence SURVIVES a claim-txn
--     rollback and a retry never re-sends an already-completed send.
-- It doubles as the per-action outcome trace until the Day-129 automation_runs table lands
-- (so the executor NEVER writes to a non-existent automation_runs — that would 42P01 and
-- dead-letter every event).
--
-- 🚩 OWNER runs (additive / idempotent):
--     node db/run-sql.js migrate-automation-action-log.sql
--     npm run migrate:rls   ← REQUIRED: tenant-scoped table appended to db/rls.sql FOREACH.
--                             Written by the dispatcher on adminPool (platform_all_) AND inside
--                             withTenant DB-action txns (tenant_iso_). Omission = a SILENT
--                             cross-tenant leak of one tenant's automation outcomes.
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-automations.sql.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.automation_action_log (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  event_id      UUID NOT NULL,            -- the domain_events row that fired
  automation_id UUID NOT NULL,            -- the matched rule
  action_index  SMALLINT NOT NULL,        -- position in the rule's actions[] array
  action_type   TEXT NOT NULL,
  status        TEXT NOT NULL DEFAULT 'done'
                  CHECK (status IN ('done', 'failed', 'blocked', 'skipped')),
  attempts      SMALLINT NOT NULL DEFAULT 1,
  last_error    TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The idempotency fence: one row per (event, rule, action). ON CONFLICT on this exact tuple.
CREATE UNIQUE INDEX IF NOT EXISTS ux_action_log_unit
  ON anvatrix.automation_action_log (tenant_id, event_id, automation_id, action_index);

-- Day-129 ops trace: recent action outcomes per tenant (failures first via a partial index).
CREATE INDEX IF NOT EXISTS ix_action_log_tenant_time
  ON anvatrix.automation_action_log (tenant_id, created_at DESC);

COMMIT;
