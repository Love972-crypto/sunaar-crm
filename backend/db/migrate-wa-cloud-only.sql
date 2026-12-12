-- ============================================================================
-- Day 92 — Meta Cloud API is the ONLY WhatsApp provider (360Dialog + AiSensy removed,
-- per docs/WHATSAPP-PROVIDER-DECISION.md). This points every tenant at cloud_api, makes
-- it the column default, and tightens the discriminator so a tenant can never be on a dead
-- BSP again. The legacy 360Dialog/AiSensy *_enc columns are KEPT (additive history — drops
-- nothing); they're simply unused now.
--
-- A tenant without Cloud creds just shows "not connected" until they paste them in
-- Settings → Connect WhatsApp (sending throws a clean "Cloud API not configured").
--
-- ADDITIVE + idempotent (re-runnable). OWNER-HAND:
--   cd backend && node db/run-sql.js migrate-wa-cloud-only.sql
-- ============================================================================
BEGIN;

-- Every tenant → cloud_api (the only provider now).
UPDATE anvatrix.tenant_comms_config
   SET wa_active_bsp = 'cloud_api', updated_at = now()
 WHERE wa_active_bsp IS DISTINCT FROM 'cloud_api';

-- New tenants default to cloud_api (was '360dialog').
ALTER TABLE anvatrix.tenant_comms_config
  ALTER COLUMN wa_active_bsp SET DEFAULT 'cloud_api';

-- Discriminator now allows cloud_api ONLY (enforces the owner decision).
ALTER TABLE anvatrix.tenant_comms_config
  DROP CONSTRAINT IF EXISTS tenant_comms_config_bsp_chk;
ALTER TABLE anvatrix.tenant_comms_config
  ADD CONSTRAINT tenant_comms_config_bsp_chk CHECK (wa_active_bsp = 'cloud_api');

COMMIT;
