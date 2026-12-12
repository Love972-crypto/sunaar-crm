-- ============================================================================
-- BSP failover (§7.6 · Phase 2, Day 72) — AiSensy fallback for WhatsApp sends.
--
-- 1. tenant_comms_config += wa_aisensy_api_key_enc  — the AiSensy API key (AES-256-GCM
--    ciphertext, same format as the 360Dialog key). NULL until the tenant configures AiSensy.
--    (wa_active_bsp already CHECK-allows 'aisensy' from migrate-comms-tables.sql — no CHECK change.)
-- 2. bsp_failover_log  — append-only audit of every BSP flip (360dialog→aisensy and back) for
--    ops visibility. Tenant-scoped. The flip COUNTER + cooldown live in memory (single PM2 fork);
--    only the flip EVENTS are persisted here.
--
-- 🚩 OWNER runs, in order:
--     node db/run-sql.js migrate-bsp-failover.sql
--     npm run migrate:rls          (bsp_failover_log appended to db/rls.sql)
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_aisensy_api_key_enc TEXT;

CREATE TABLE IF NOT EXISTS anvatrix.bsp_failover_log (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  from_bsp    TEXT NOT NULL,                 -- '360dialog' | 'aisensy'
  to_bsp      TEXT NOT NULL,
  reason      TEXT,                          -- e.g. '360dialog_timeout_x3', 'probe_recovered'
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
  -- append-only: no updated_at.
);

CREATE INDEX IF NOT EXISTS ix_bsp_failover_tenant
  ON anvatrix.bsp_failover_log (tenant_id, created_at DESC);

COMMIT;
