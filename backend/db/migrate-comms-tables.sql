-- ============================================================================
-- Communication layer tables (§7.6 · Phase 2, Day 71) — WhatsApp inbound foundation.
--
-- 1. tenant_comms_config      — per-tenant BSP (WhatsApp) credentials, ENCRYPTED at rest
--    (AES-256-GCM via src/services/encrypt.js). ONE row per tenant; key columns stay NULL
--    until the tenant configures WhatsApp. (Day 72 adds AiSensy failover here.)
-- 2. customer_communications  — the unified comms log (WhatsApp/SMS/email/call/note),
--    PARTITIONED BY RANGE (created_at), monthly. The PK includes the partition key. A DEFAULT
--    partition catches EVERY row so an insert never fails for a missing month; named monthly
--    partitions are an optimisation a Day-76 sweeper creates ahead of time.
--
-- Reuses the comm enums already declared in schema.sql: comm_type / comm_direction / comm_status.
--
-- 🚩 OWNER runs, in order:
--     node db/run-sql.js migrate-comms-tables.sql
--     npm run migrate:rls          (both tables appended to db/rls.sql)
-- ============================================================================

BEGIN;

-- ── 1. per-tenant comms (BSP) config ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.tenant_comms_config (
  tenant_id                        UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- WhatsApp via 360Dialog (primary). Values = AES-256-GCM ciphertext ("iv:tag:ct" hex) or NULL.
  wa_360dialog_api_key_enc         TEXT,   -- for OUTBOUND sends (Day 72)
  wa_360dialog_webhook_secret_enc  TEXT,   -- for INBOUND D360-Signature HMAC verify (Day 71)
  -- Active BSP for this tenant ('360dialog' primary | 'aisensy' failover — Day 72 flips this).
  wa_active_bsp                    TEXT NOT NULL DEFAULT '360dialog',
  created_at                       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                       TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT tenant_comms_config_bsp_chk CHECK (wa_active_bsp IN ('360dialog', 'aisensy'))
);

-- ── 2. unified communication log (monthly-partitioned) ──────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.customer_communications (
  id           UUID NOT NULL DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- A bare UUID (no FK) — like pipeline_id / stage_id (§6.2). Nullable: an inbound from an
  -- UNKNOWN number has no customer yet (Day 75 links it). No FK on purpose: PG 15 forbids
  -- ON DELETE SET NULL on a PARTITIONED table's FK, a hard customer-delete is rare (soft-delete
  -- via deleted_at), and a tenant purge already cascades these rows via the tenant_id FK below.
  customer_id  UUID,
  channel      anvatrix.comm_type      NOT NULL,
  direction    anvatrix.comm_direction NOT NULL,
  status       anvatrix.comm_status    NOT NULL DEFAULT 'received',
  content      TEXT,
  -- the provider's message id (e.g. WhatsApp/360Dialog wamid) — dedup on webhook retries.
  external_id  TEXT,
  metadata     JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- the partition key (created_at) MUST be part of the PK on a partitioned table.
  PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- DEFAULT partition: catches any row whose month has no named partition → inserts NEVER fail.
CREATE TABLE IF NOT EXISTS anvatrix.customer_communications_default
  PARTITION OF anvatrix.customer_communications DEFAULT;

-- Indexes on the PARENT propagate to every partition automatically (PG 11+).
-- A customer's thread, newest first:
CREATE INDEX IF NOT EXISTS ix_cc_tenant_customer
  ON anvatrix.customer_communications (tenant_id, customer_id, created_at DESC);
-- Dedup probe by the provider message id:
CREATE INDEX IF NOT EXISTS ix_cc_tenant_external
  ON anvatrix.customer_communications (tenant_id, external_id)
  WHERE external_id IS NOT NULL;

COMMIT;
