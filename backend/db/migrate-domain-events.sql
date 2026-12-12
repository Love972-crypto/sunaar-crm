-- ============================================================================
-- Day 121 — Workflow Automation engine, FOUNDATION: the domain-event ledger
-- (Finalblueprint §7.11). This is the durable backbone of the event bus: every
-- in-scope domain mutation (customer.* / task.* / attendance.*) appends ONE row
-- here, INSIDE the same tenant transaction as the mutation (so it is atomic with
-- it), and the bus then NOTIFYs a tiny (tenant_id, event_id) on a SEPARATE channel
-- ('anvatrix_events', NOT the realtime SSE 'anvatrix_rt'); the background consumer
-- RE-FETCHES the full row by id (§7.11's 8000B payload rule). The persisted row —
-- NOT the fire-and-forget NOTIFY — is the source of truth: a catch-up sweeper
-- (jobs/automationDispatcher.js, the reminderSweeper FOR UPDATE SKIP LOCKED claim
-- pattern) drains status='pending' so an event emitted while the listener is down
-- (or a NOTIFY lost in the reconnect-backoff window) is never lost.
--
-- SCOPE (Day 121 = the BUS ONLY): the rule store (automations table), the JSONLogic
-- filter, the action library, the per-tenant 100/min rate limit, and automation_runs
-- are Days 123/124/128/129. The Day-121 consumer is a no-op observer that just claims
-- + marks rows 'processed' — Day 123 plugs rule-matching into that one claim loop.
--
-- ANTI-LOOP affordance (added NOW, NOT NULL, so Day 124's action executor needs NO
-- breaking migration): `source` (human|automation) + `generation`. Day 121 always
-- writes source='human', generation=0 (every emit site is a human-originated route
-- mutation). Day 124 will set source='automation', generation=parent+1 and break the
-- cascade when generation exceeds a cap.
--
-- payment.* is in the apptask Day-121 event list but is DELIBERATELY NOT WIRED: there
-- is NO per-tenant payments table or route, and the only payment signal (billing.js
-- Razorpay webhook) is PLATFORM-scoped (tenant_subscriptions), runs on adminPool with
-- NO req.db/req.afterCommit, and has no idempotency ledger (at-least-once redelivery
-- would double-fire). When a real tenant-scoped payment domain exists it can emit here
-- with no schema change (event_type is free TEXT, validated app-side by the bus).
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-domain-events.sql
--     npm run migrate:rls   ← REQUIRED: domain_events is a NEW tenant-scoped table
--                             carrying tenant_id + the full event payload. It is
--                             appended to the db/rls.sql FOREACH array — OMISSION IS A
--                             SILENT CROSS-TENANT LEAK. The cross-tenant consumer reads
--                             it via adminPool (platform_all_ policy); any future req.db
--                             read is tenant-isolated (tenant_iso_ policy).
--   Registered in db/migrate-all.js `beforeRls` (NOT afterRls) so a fresh-DB migrate:all
--   creates the table BEFORE the RLS FOREACH step runs ALTER TABLE ... ENABLE RLS on it.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.domain_events (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- Trigger wire string (e.g. customer.created, customer.stage_changed, task.completed,
  -- attendance.punched_in). FREE TEXT, NOT a DB CHECK: the single source of truth for the
  -- valid set is services/eventBus.js DOMAIN_EVENT_TYPES (the bus rejects unknown types
  -- BEFORE insert), mirroring how notifications.event_type is validated app-side by
  -- services/eventTypes.js. This lets Days 122/123/124 add trigger types with NO migration.
  -- These are DOMAIN-TRIGGER strings, intentionally DISTINCT from the frozen NOTIFICATION
  -- catalogue in eventTypes.js (e.g. domain customer.assigned != notification lead.assigned).
  event_type      TEXT NOT NULL,
  entity_type     TEXT NOT NULL,                 -- 'customer' | 'task' | 'attendance'
  entity_id       UUID,                          -- the affected row (nullable: defensive)
  actor_user_id   UUID,                          -- who triggered it (NULL = system/cron)
  payload         JSONB NOT NULL DEFAULT '{}'::jsonb,  -- kept small; the consumer re-fetches live state
  -- Anti-loop (read by Day 124, written here as constant 'human'/0). NOT NULL + default so
  -- Day 124 adds no breaking migration; CHECK pins the closed 2-value set.
  source          TEXT NOT NULL DEFAULT 'human' CHECK (source IN ('human','automation')),
  generation      SMALLINT NOT NULL DEFAULT 0,
  -- Idempotency fence (NOT a rate limiter): when set, a duplicate emit is dropped by the
  -- partial UNIQUE index below (ON CONFLICT DO NOTHING). NULL = no dedupe (the common case).
  dedupe_key      TEXT,
  -- Consumer lifecycle (the catch-up claim is status-flag based — WHERE status='pending'
  -- ... FOR UPDATE SKIP LOCKED — NOT a monotonic cursor, so a UUID PK is fine).
  status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','processed','skipped','error')),
  attempts        SMALLINT NOT NULL DEFAULT 0,
  last_attempt_at TIMESTAMPTZ,                    -- backoff anchor (claim re-eligibility)
  last_error      TEXT,
  occurred_at     TIMESTAMPTZ NOT NULL DEFAULT now(),  -- domain time (claim ORDER BY)
  processed_at    TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Hot claim path: the SKIP-LOCKED drain scans only un-processed rows, oldest first.
-- Partial index keeps it tiny (processed rows fall out of the index entirely).
CREATE INDEX IF NOT EXISTS ix_domain_events_pending
  ON anvatrix.domain_events (occurred_at, id)
  WHERE status = 'pending';

-- Idempotency fence: a (tenant_id, dedupe_key) is unique only when dedupe_key is set.
-- The ON CONFLICT in services/eventBus.js MUST name this exact predicate to infer it.
CREATE UNIQUE INDEX IF NOT EXISTS ux_domain_events_dedupe
  ON anvatrix.domain_events (tenant_id, dedupe_key)
  WHERE dedupe_key IS NOT NULL;

-- Per-tenant recent-events listing (Day 129 ops dashboard + entity-timeline debugging).
CREATE INDEX IF NOT EXISTS ix_domain_events_tenant_time
  ON anvatrix.domain_events (tenant_id, occurred_at DESC);

COMMIT;
