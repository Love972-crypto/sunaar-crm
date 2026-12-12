-- ============================================================================
-- WhatsApp Cloud API direct credentials (§7.6 · Phase 2) — Meta Cloud API as a
-- THIRD provider alongside 360Dialog + AiSensy. Lets a tenant connect their OWN
-- WhatsApp Business number directly (Phone number ID + WABA ID + a System User
-- access token) from Settings → "Connect WhatsApp", with NO BSP in the middle.
-- The same page also stores the two values needed for Meta webhooks:
--   wa_cloud_webhook_verify_token_enc — token Meta sends during GET verification
--   wa_cloud_app_secret_enc           — Meta App Secret for X-Hub-Signature-256
--
-- tenant_comms_config += five columns (same encrypt-at-rest convention as the
-- 360Dialog/AiSensy keys — the token is AES-256-GCM "iv:tag:ct" hex; the two IDs
-- are NOT secret so they're stored in clear):
--   wa_cloud_phone_number_id   — the Cloud API Phone Number ID
--   wa_cloud_waba_id           — the WhatsApp Business Account ID
--   wa_cloud_access_token_enc  — System User access token (encrypted)
--   wa_cloud_webhook_verify_token_enc — webhook verify token (encrypted)
--   wa_cloud_app_secret_enc           — Meta App Secret (encrypted)
-- and widens the wa_active_bsp CHECK to accept 'cloud_api'.
--
-- 🚩 OWNER runs (additive + idempotent — ADDS columns only, drops nothing):
--     node db/run-sql.js migrate-wa-cloud-api-creds.sql
--   No new TABLE → db/rls.sql is unchanged and `npm run migrate:rls` is NOT
--   needed; the existing tenant_iso_/platform_all_ policies on tenant_comms_config
--   already cover the new columns.
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_cloud_phone_number_id  TEXT,
  ADD COLUMN IF NOT EXISTS wa_cloud_waba_id          TEXT,
  ADD COLUMN IF NOT EXISTS wa_cloud_access_token_enc TEXT,
  ADD COLUMN IF NOT EXISTS wa_cloud_webhook_verify_token_enc TEXT,
  ADD COLUMN IF NOT EXISTS wa_cloud_app_secret_enc TEXT;

-- Widen the BSP discriminator only when Cloud API is not already allowed. A later
-- migration makes cloud_api the ONLY provider; on migrate:all reruns, do not weaken
-- that final invariant back to the historical three-provider set, even temporarily.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.tenant_comms_config'::regclass
       AND conname = 'tenant_comms_config_bsp_chk'
       AND pg_get_constraintdef(oid) ILIKE '%cloud_api%'
  ) THEN
    ALTER TABLE anvatrix.tenant_comms_config
      DROP CONSTRAINT IF EXISTS tenant_comms_config_bsp_chk;
    ALTER TABLE anvatrix.tenant_comms_config
      ADD CONSTRAINT tenant_comms_config_bsp_chk
      CHECK (wa_active_bsp IN ('360dialog', 'aisensy', 'cloud_api'));
  END IF;
END $$;

COMMIT;
