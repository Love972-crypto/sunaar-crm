-- ============================================================================
-- ai_inbound_jobs — durable queue for shared-Meta-App inbound events (Day 111 · leadgen sweeper).
--
-- The shared webhook POST /v1/webhooks/meta ENQUEUES a job and ACKs 200 fast (Meta's ~20s timeout);
-- jobs/leadgenSweeper.js claims it OUT-OF-BAND, Graph-fetches the full lead by leadgen_id, dedups,
-- routes (leadRouter), and creates the customer. The Graph fetch must never run inline in the webhook.
--
-- Idempotency: UNIQUE(platform, external_id) makes a Meta webhook REDELIVERY of the same leadgen a
-- clean no-op (ON CONFLICT DO NOTHING at enqueue). external_id = the Meta leadgen_id (Meta-global).
--
-- Tenant-scoped → appended to db/rls.sql FOREACH (tenant_iso_/platform_all_ policies) and registered
-- in db/migrate-all.js (beforeRls). Written by the webhook + sweeper via adminPool (platform_all_).
--
-- 🚩 OWNER runs after migrate-channel-connections.sql (idempotent — table,
--     connection-generation ownership FK, and indexes):
--     node db/run-sql.js migrate-ai-inbound-jobs.sql
--     npm run migrate:rls          ← REQUIRED (new tenant-scoped table needs its RLS policies)
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.ai_inbound_jobs (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id),
  connection_id   UUID,
  platform        TEXT NOT NULL CHECK (platform IN ('facebook', 'instagram', 'whatsapp')),
  kind            TEXT NOT NULL DEFAULT 'leadgen' CHECK (kind IN ('leadgen', 'message', 'comment')),
  external_id     TEXT NOT NULL,            -- Meta leadgen_id (the idempotency key)
  page_id         TEXT,
  form_id         TEXT,
  ad_id           TEXT,
  status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending', 'processing', 'done', 'error', 'dead')),
  attempts        INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_error      TEXT,
  customer_id     UUID,                      -- the created/matched lead, stamped on 'done'
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Freeze each queued Meta delivery to the connection generation that owned the
-- Page when the webhook was accepted. Legacy jobs stay NULL and are still
-- protected by the persisted tenant check in the sweeper.
ALTER TABLE anvatrix.ai_inbound_jobs
  ADD COLUMN IF NOT EXISTS connection_id UUID;

DO $$
DECLARE
  constraint_row RECORD;
BEGIN
  FOR constraint_row IN
    SELECT conname
      FROM pg_constraint
     WHERE conrelid='anvatrix.ai_inbound_jobs'::regclass
       AND contype='f'
       AND (
         SELECT attnum FROM pg_attribute
          WHERE attrelid='anvatrix.ai_inbound_jobs'::regclass
            AND attname='connection_id'
       ) = ANY(conkey)
       AND NOT (
         confrelid='anvatrix.channel_connections'::regclass
         AND confdeltype='c'
         AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (connection_id)%'
       )
  LOOP
    EXECUTE format(
      'ALTER TABLE anvatrix.ai_inbound_jobs DROP CONSTRAINT %I',
      constraint_row.conname
    );
  END LOOP;

  IF to_regclass('anvatrix.channel_connections') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_constraint
        WHERE conrelid='anvatrix.ai_inbound_jobs'::regclass
          AND contype='f'
          AND confrelid='anvatrix.channel_connections'::regclass
          AND confdeltype='c'
          AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (connection_id)%'
     ) THEN
    ALTER TABLE anvatrix.ai_inbound_jobs
      ADD CONSTRAINT ai_inbound_jobs_connection_id_fkey
      FOREIGN KEY (connection_id) REFERENCES anvatrix.channel_connections(id) ON DELETE CASCADE;
  END IF;
END $$;

DO $$
BEGIN
  IF to_regclass('anvatrix.ux_ai_jobs_platform_external') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname='ux_ai_jobs_platform_external'
          AND indexdef ILIKE '%UNIQUE INDEX%USING btree (platform, external_id)%'
     ) THEN
    DROP INDEX anvatrix.ux_ai_jobs_platform_external;
  END IF;

  IF to_regclass('anvatrix.ix_ai_jobs_claim') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_claim'
          AND indexdef ILIKE '%USING btree (status, next_attempt_at)%'
     ) THEN
    DROP INDEX anvatrix.ix_ai_jobs_claim;
  END IF;

  IF to_regclass('anvatrix.ix_ai_jobs_connection') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_connection'
          AND indexdef ILIKE '%USING btree (connection_id)%'
          AND indexdef ILIKE '%connection_id IS NOT NULL%'
     ) THEN
    DROP INDEX anvatrix.ix_ai_jobs_connection;
  END IF;
END $$;

-- Redelivered leadgen → ON CONFLICT DO NOTHING (idempotent enqueue). Meta leadgen_id is global, so
-- the key is (platform, external_id), NOT tenant-scoped (a leadgen belongs to exactly one page→tenant).
CREATE UNIQUE INDEX IF NOT EXISTS ux_ai_jobs_platform_external
  ON anvatrix.ai_inbound_jobs (platform, external_id);

-- Claim index: the sweeper picks pending/retryable jobs ordered by next_attempt_at.
CREATE INDEX IF NOT EXISTS ix_ai_jobs_claim
  ON anvatrix.ai_inbound_jobs (status, next_attempt_at);

CREATE INDEX IF NOT EXISTS ix_ai_jobs_connection
  ON anvatrix.ai_inbound_jobs (connection_id)
  WHERE connection_id IS NOT NULL;

COMMIT;
