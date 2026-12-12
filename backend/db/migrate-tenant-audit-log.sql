-- Tenant audit log: a durable projection of the domain-event ledger (owner decision, 6-Sep-2026).
--
-- WHY THIS EXISTS. `Q-AUDIT` asked how long audit-log entries should be kept. Measuring
-- the question first turned up the reason no number could be right yet: the audit screen
-- has no storage of its own. routes/auditLog.js SELECTs straight from
-- anvatrix.domain_events — and domain_events is a WORK QUEUE, not an archive. It carries
-- status/attempts/last_attempt_at/last_error, it is claimed with
-- `WHERE status='pending' ... FOR UPDATE SKIP LOCKED`, and the schema says out loud that
-- it is disposable:
--
--   migrate-automation-runs.sql:21  "domain_events are drained/PURGED over time while run
--                                    history is RETAINED"
--   migrate-automation-runs.sql:62  "SOFT ref to domain_events.id (NO FK — events get purged)"
--   migrate-webhook-deliveries.sql:86  same
--
-- So the tenant audit trail is currently built on the one table the design explicitly
-- designates as throwaway. Nothing purges it today, which is the only reason the screen
-- still shows history — an accident, not a guarantee. The first person to implement the
-- intended purge silently deletes the audit log.
--
-- The owner ruled: "pehle table theek karo, phir number" — fix the storage first, then
-- decide the window. This is the storage half (D-344).
--
-- WHAT THIS DELIBERATELY DOES NOT DO. It does not choose a retention window. There is no
-- DEFAULT, no interval literal, no purge job and no sweeper registered by this migration.
-- Baking "keep 90 days" in here would repeat exactly what D-339 refused for the DSR
-- deadline, and would decide a compliance question inside a schema file nobody re-reads.
-- The window lands in config once the business fixes it; the partitioning below is what
-- makes that cheap when it does.
--
-- SHAPE. Mirrors the two partitioned precedents in this schema — platform_audit_log
-- (schema.sql:359) and customer_communications (migrate-comms-tables.sql:35): a parent
-- PARTITIONED BY RANGE plus a DEFAULT partition, and no partition-maintenance job. That is
-- the house pattern; time-range partitions are added when a window is chosen, and until
-- then the DEFAULT partition guarantees the first INSERT never crashes. As on
-- platform_audit_log, a partitioned table's PRIMARY KEY MUST include the partition key, so
-- the PK is (id, occurred_at) rather than (id).
--
-- NEW tenant-scoped table → it appears in the rls.sql FOREACH → this migration MUST be
-- registered in `beforeRls`, not `afterRls` (D-340 — the run that stopped at rls.sql with
-- 42P01 because that rule was broken once already).

BEGIN;
SET LOCAL search_path = anvatrix, public;

CREATE TABLE IF NOT EXISTS anvatrix.tenant_audit_log (
  -- Carries domain_events.id so a row remains traceable to the event that produced it,
  -- even after the queue row is purged. BARE UUID, no FK: the source is expected to vanish.
  id             UUID        NOT NULL,
  tenant_id      UUID        NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  event_type     TEXT        NOT NULL,   -- free text; eventBus.js DOMAIN_EVENT_TYPES is the source of truth
  entity_type    TEXT        NOT NULL,   -- 'customer' | 'task' | 'attendance' | ...
  entity_id      UUID,                   -- nullable, defensive — matches domain_events
  actor_user_id  UUID,                   -- NULL = system/cron. No FK: a deleted user must not erase the trail.
  source         TEXT        NOT NULL DEFAULT 'human' CHECK (source IN ('human','automation')),
  payload        JSONB       NOT NULL DEFAULT '{}'::jsonb,
  occurred_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (id, occurred_at)
) PARTITION BY RANGE (occurred_at);

CREATE TABLE IF NOT EXISTS anvatrix.tenant_audit_log_default
  PARTITION OF anvatrix.tenant_audit_log DEFAULT;

COMMENT ON TABLE anvatrix.tenant_audit_log IS
  'Durable tenant-facing audit trail. Projection of domain_events, which is a work queue the schema designates as purgeable. NO retention window is defined here on purpose (D-344).';

-- Indexes follow routes/auditLog.js buildFilters() exactly: the screen filters by actor,
-- event_type, entity_type/entity_id and an occurred_at range, always within one tenant.
CREATE INDEX IF NOT EXISTS ix_tal_tenant_time
  ON anvatrix.tenant_audit_log (tenant_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS ix_tal_tenant_actor
  ON anvatrix.tenant_audit_log (tenant_id, actor_user_id, occurred_at DESC)
  WHERE actor_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_tal_tenant_event
  ON anvatrix.tenant_audit_log (tenant_id, event_type, occurred_at DESC);
CREATE INDEX IF NOT EXISTS ix_tal_tenant_entity
  ON anvatrix.tenant_audit_log (tenant_id, entity_type, entity_id, occurred_at DESC)
  WHERE entity_id IS NOT NULL;

-- The write path is a TRIGGER, not three call sites. eventBus.insertEvent() is the tidy
-- producer, but it is NOT the only one: timeTriggerSweeper.js:104 and :151 INSERT into
-- domain_events directly, bypassing it. Duplicating the projection write across all three
-- would leave the next producer free to forget it — which is exactly how the audit trail
-- ended up on a queue table to begin with. A row-level AFTER INSERT trigger cannot be
-- bypassed by any producer, present or future.
--
-- SECURITY INVOKER (the default) on purpose: the insert runs as whoever inserted the event,
-- so the tenant_iso_ / platform_all_ policies from rls.sql apply to the projection exactly as
-- they do to the ledger. A SECURITY DEFINER here would quietly write past RLS.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_capture()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $fn$
BEGIN
  INSERT INTO anvatrix.tenant_audit_log
    (id, tenant_id, event_type, entity_type, entity_id, actor_user_id, source, payload, occurred_at)
  VALUES
    (NEW.id, NEW.tenant_id, NEW.event_type, NEW.entity_type, NEW.entity_id, NEW.actor_user_id,
     NEW.source, NEW.payload, NEW.occurred_at)
  ON CONFLICT (id, occurred_at) DO NOTHING;
  RETURN NULL;                       -- AFTER trigger: the return value is ignored
END;
$fn$;

-- Guarded so a repeat run neither duplicates the trigger nor fails on an existing one.
DROP TRIGGER IF EXISTS trg_domain_events_audit_capture ON anvatrix.domain_events;
CREATE TRIGGER trg_domain_events_audit_capture
  AFTER INSERT ON anvatrix.domain_events
  FOR EACH ROW EXECUTE FUNCTION anvatrix.tenant_audit_log_capture();
-- Backfill: the history the screen shows TODAY lives in domain_events, so without this the
-- audit log would appear to start at the cutover. Idempotent — a repeat run inserts nothing
-- (ON CONFLICT on the full PK, which includes the partition key). This is the one step whose
-- cost scales with existing data; it is a plain INSERT ... SELECT and is safe to re-run.
INSERT INTO anvatrix.tenant_audit_log
  (id, tenant_id, event_type, entity_type, entity_id, actor_user_id, source, payload, occurred_at)
SELECT e.id, e.tenant_id, e.event_type, e.entity_type, e.entity_id, e.actor_user_id,
       e.source, e.payload, e.occurred_at
  FROM anvatrix.domain_events e
ON CONFLICT (id, occurred_at) DO NOTHING;

COMMIT;
