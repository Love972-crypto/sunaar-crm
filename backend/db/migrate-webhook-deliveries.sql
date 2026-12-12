-- ============================================================================
-- Day 132 — Outbound tenant webhooks: DELIVERY ledger + fan-out marker (Sprint 27 · W27).
--
-- webhook_deliveries tracks EACH attempt to POST one domain event to one subscription:
-- status + retry_count + last_error + response, with an exponential-backoff schedule
-- (next_attempt_at) the dispatcher claims FOR UPDATE SKIP LOCKED (Day 134). The
-- idempotency fence is UNIQUE (tenant_webhook_id, event_id): one delivery row per
-- (subscription, domain event), so the fan-out is EXACTLY-ONCE even if it re-runs.
-- A NULL event_id is a manual test ping / replay (NULLs are distinct in a UNIQUE
-- index, so multiple pings never collide).
--
-- FAN-OUT MARKER on domain_events: webhook_fanned_at. The webhook dispatcher claims
-- domain_events WHERE webhook_fanned_at IS NULL (a partial index keeps it tiny),
-- inserts one delivery per matching ACTIVE subscription, and stamps webhook_fanned_at
-- — all in ONE txn (atomic: the event is marked fanned IFF its deliveries exist). This
-- is the SAME additive-column-on-domain_events pattern migrate-automations.sql used for
-- matched_rule_ids: the automation dispatcher is untouched (it claims on status, we claim
-- on webhook_fanned_at — different predicate, SKIP LOCKED never contends). Existing rows
-- are backfilled fanned so events that predate any subscription are never back-delivered.
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-webhook-deliveries.sql
--     npm run migrate:rls   ← REQUIRED: webhook_deliveries is a NEW tenant-scoped table —
--                             appended to the db/rls.sql FOREACH array. Written by the
--                             dispatcher on adminPool (platform_all_) AND read by the admin
--                             route on req.db (tenant_iso_). Omission = a SILENT cross-tenant
--                             leak of one tenant's delivery history + response bodies.
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-tenant-webhooks.sql (FK target).
-- ============================================================================

BEGIN;

-- Serialize the first-install probe without blocking normal domain-event traffic on
-- later migrate:all runs. Keep every domain_events DDL operation before touching
-- webhook_deliveries, matching the live dispatcher's lock order.
SELECT pg_advisory_xact_lock(hashtextextended('anvatrix:migrate-webhook-deliveries', 0));

-- Fan-out marker on the domain-event ledger. The historical backfill is
-- FIRST-INSTALL ONLY: NULL is the live dispatch queue state, so an unconditional
-- UPDATE on a rerun would silently discard newly queued events.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM information_schema.columns
     WHERE table_schema = 'anvatrix'
       AND table_name = 'domain_events'
       AND column_name = 'webhook_fanned_at'
  ) THEN
    ALTER TABLE anvatrix.domain_events ADD COLUMN webhook_fanned_at TIMESTAMPTZ;
    -- Every event present at FIRST install predates webhook fan-out. New events use
    -- the NULL default and must remain eligible for the dispatcher.
    UPDATE anvatrix.domain_events SET webhook_fanned_at = now();
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_domain_events_unfanned
  ON anvatrix.domain_events (occurred_at, id)
  WHERE webhook_fanned_at IS NULL;

CREATE TABLE IF NOT EXISTS anvatrix.webhook_deliveries (
  id                BIGSERIAL PRIMARY KEY,                 -- append-heavy log → compact, sortable bigserial
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  tenant_webhook_id UUID NOT NULL REFERENCES anvatrix.tenant_webhooks(id) ON DELETE CASCADE,
  event_id          UUID,                                  -- domain_events.id; NULL = manual test ping / replay
  event_type        TEXT NOT NULL,
  payload           JSONB NOT NULL DEFAULT '{}'::jsonb,     -- event data snapshot (the signed body's `data`) — stable for replay
  status            TEXT NOT NULL DEFAULT 'pending'
                      CHECK (status IN ('pending','delivering','delivered','retry','dead')),
  retry_count       INTEGER NOT NULL DEFAULT 0,             -- attempts made so far (0 before the first)
  response_status   INTEGER,                                -- HTTP status of the last attempt
  response_body     TEXT,                                   -- truncated response body (request/response viewer · Day 136)
  last_error        TEXT,
  next_attempt_at   TIMESTAMPTZ NOT NULL DEFAULT now(),     -- backoff schedule anchor (claim eligibility)
  last_attempt_at   TIMESTAMPTZ,                            -- doubles as the in-flight 'delivering' lease anchor
  delivered_at      TIMESTAMPTZ,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ── Reconcile a pre-release orphan (idempotent, data-safe) ──────────────────────────
-- An earlier unreleased iteration may have created this table with event_id BIGINT and
-- without response_body. The domain-event ledger keys on UUID, so morph event_id → uuid;
-- the orphan is always EMPTY at this point, so the type change converts zero rows. On a
-- fresh DB the CREATE above already made event_id uuid, so the guard is a no-op there.
ALTER TABLE anvatrix.webhook_deliveries ADD COLUMN IF NOT EXISTS response_body TEXT;
-- event_id is a SOFT reference to domain_events.id (NO hard FK): domain events are drained/purged
-- by the dispatcher while delivery history is retained for the admin viewer, so a hard FK would
-- CASCADE-delete delivery audit rows. Drop the orphan's stale FK (it pointed at the abandoned
-- bigint-keyed anvatrix.automation_events) before morphing the column type.
ALTER TABLE anvatrix.webhook_deliveries DROP CONSTRAINT IF EXISTS webhook_deliveries_event_id_fkey;
DO $$
DECLARE n bigint;
BEGIN
  IF (SELECT data_type FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'webhook_deliveries'
          AND column_name = 'event_id') = 'bigint' THEN
    -- The orphan is expected EMPTY; refuse to silently null real data. Loud-fail so an operator
    -- TRUNCATEs deliberately rather than losing the idempotency key on every row.
    SELECT count(*) INTO n FROM anvatrix.webhook_deliveries;
    IF n > 0 THEN
      RAISE EXCEPTION 'webhook_deliveries has % bigint-event_id row(s) — refusing to silently null them; TRUNCATE manually then re-run', n;
    END IF;
    EXECUTE 'ALTER TABLE anvatrix.webhook_deliveries ALTER COLUMN event_id DROP NOT NULL';
    EXECUTE 'ALTER TABLE anvatrix.webhook_deliveries ALTER COLUMN event_id TYPE uuid USING NULL::uuid';
  END IF;
END $$;
-- Pin the status domain (a prior orphan may carry a different/looser CHECK). Mirrors the
-- migrate-lead-webhooks.sql consent_audit_log_source_check drop-then-readd pattern.
ALTER TABLE anvatrix.webhook_deliveries DROP CONSTRAINT IF EXISTS webhook_deliveries_status_check;
ALTER TABLE anvatrix.webhook_deliveries ADD CONSTRAINT webhook_deliveries_status_check
  CHECK (status IN ('pending','delivering','delivered','retry','dead'));

-- The idempotency fence: one delivery per (subscription, domain event). NULL event_id
-- (test pings) are distinct under a UNIQUE index, so they never collide.
CREATE UNIQUE INDEX IF NOT EXISTS ux_webhook_deliveries_webhook_event
  ON anvatrix.webhook_deliveries (tenant_webhook_id, event_id);
-- Hot claim path: due, non-terminal deliveries oldest-schedule first (incl. the 'delivering'
-- lease so a crashed in-flight attempt is reclaimable). Partial → terminal rows fall out.
CREATE INDEX IF NOT EXISTS ix_webhook_deliveries_claim
  ON anvatrix.webhook_deliveries (next_attempt_at, id)
  WHERE status IN ('pending','retry','delivering');
-- Admin listing (newest first) + the status-filtered variant (Day 136 deliveries page).
CREATE INDEX IF NOT EXISTS ix_webhook_deliveries_tenant_recent
  ON anvatrix.webhook_deliveries (tenant_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS ix_webhook_deliveries_tenant_status
  ON anvatrix.webhook_deliveries (tenant_id, status, created_at DESC);

COMMIT;
