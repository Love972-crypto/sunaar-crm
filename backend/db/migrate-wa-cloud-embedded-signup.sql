-- ============================================================================
-- WhatsApp Embedded Signup support
--
-- Stores the Cloud API two-step verification PIN generated during self-serve
-- Embedded Signup. The PIN is encrypted at rest like the access token.
--
-- Run:
--   node db/run-sql.js migrate-wa-cloud-embedded-signup.sql
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_cloud_pin_enc TEXT;

COMMIT;
