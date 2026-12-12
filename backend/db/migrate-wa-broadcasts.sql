-- ============================================================================
-- WhatsApp bulk-send jobs (V1) — selected customers -> approved template queue.
--
-- OWNER runs, in order:
--   node db/run-sql.js migrate-wa-broadcasts.sql
--   npm run migrate:rls          (wa_broadcast_* appended to db/rls.sql)
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.wa_broadcast_jobs (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  template_id    UUID REFERENCES anvatrix.whatsapp_templates(id) ON DELETE SET NULL,
  name           TEXT, -- Day 92: optional admin-chosen campaign name (UI falls back to template_name)
  template_name  TEXT NOT NULL,
  language       TEXT NOT NULL,
  message_type   TEXT NOT NULL DEFAULT 'transactional',
  status         TEXT NOT NULL DEFAULT 'queued',
  total_count    INTEGER NOT NULL DEFAULT 0,
  queued_count   INTEGER NOT NULL DEFAULT 0,
  sent_count     INTEGER NOT NULL DEFAULT 0,
  failed_count   INTEGER NOT NULL DEFAULT 0,
  blocked_count  INTEGER NOT NULL DEFAULT 0,
  -- Provider receipt rollups. These are snapshots as well as a fast reporting path;
  -- recipient rows remain the source of truth once delivery outcomes are enabled.
  delivered_count       INTEGER NOT NULL DEFAULT 0,
  read_count            INTEGER NOT NULL DEFAULT 0,
  unknown_count         INTEGER NOT NULL DEFAULT 0,
  delivery_failed_count INTEGER NOT NULL DEFAULT 0,
  created_by     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  started_at     TIMESTAMPTZ,
  finished_at    TIMESTAMPTZ,
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_error     TEXT,
  CONSTRAINT wa_broadcast_jobs_message_type_chk CHECK (message_type IN ('promo', 'transactional')),
  CONSTRAINT wa_broadcast_jobs_status_chk CHECK (status IN ('queued', 'running', 'completed', 'failed', 'cancelled')),
  CONSTRAINT wa_broadcast_jobs_counts_chk CHECK (
    total_count >= 0 AND queued_count >= 0 AND sent_count >= 0 AND failed_count >= 0 AND blocked_count >= 0
    AND delivered_count >= 0 AND read_count >= 0 AND unknown_count >= 0 AND delivery_failed_count >= 0
  )
);

CREATE TABLE IF NOT EXISTS anvatrix.wa_broadcast_recipients (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  job_id          UUID NOT NULL REFERENCES anvatrix.wa_broadcast_jobs(id) ON DELETE CASCADE,
  -- Keep the non-PII delivery ledger when a customer is hard-deleted. Name/phone are
  -- resolved from customers at read time and therefore disappear with the customer.
  customer_id     UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  status          TEXT NOT NULL DEFAULT 'queued',
  reason          TEXT,
  detail          TEXT,
  comm_id         UUID,
  external_id     TEXT,
  provider        TEXT,
  -- Durable Meta receipt outcome. Kept separate from `status`, which represents the
  -- queue/send worker lifecycle (queued/sending/sent/failed/blocked/cancelled).
  delivery_status       TEXT,
  delivered_at          TIMESTAMPTZ,
  read_at               TIMESTAMPTZ,
  delivery_failed_at    TIMESTAMPTZ,
  delivery_error_code   TEXT,
  delivery_error_detail TEXT,
  attempts        INTEGER NOT NULL DEFAULT 0,
  last_attempt_at TIMESTAMPTZ,
  sent_at         TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT wa_broadcast_recipients_status_chk CHECK (status IN ('queued', 'sending', 'sent', 'failed', 'blocked', 'cancelled')),
  CONSTRAINT wa_broadcast_recipients_delivery_status_chk
    CHECK (delivery_status IS NULL OR delivery_status IN ('sent', 'delivered', 'read', 'failed')),
  CONSTRAINT wa_broadcast_recipients_attempts_chk CHECK (attempts >= 0),
  CONSTRAINT wa_broadcast_recipients_uq UNIQUE (job_id, customer_id)
);

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_jobs_tenant
  ON anvatrix.wa_broadcast_jobs (tenant_id, created_at DESC);

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_jobs_status
  ON anvatrix.wa_broadcast_jobs (tenant_id, status, created_at)
  WHERE status IN ('queued', 'running');

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_recipients_job_status
  ON anvatrix.wa_broadcast_recipients (job_id, status, created_at);

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_recipients_queue
  ON anvatrix.wa_broadcast_recipients (tenant_id, status, created_at)
  WHERE status IN ('queued', 'sending');

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_recipients_external
  ON anvatrix.wa_broadcast_recipients (tenant_id, external_id)
  WHERE external_id IS NOT NULL;

COMMIT;
