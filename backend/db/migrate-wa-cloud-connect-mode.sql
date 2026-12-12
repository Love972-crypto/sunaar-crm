-- ============================================================================
-- WhatsApp Cloud API connect modes (owner ask 22-Aug-2026: a client that already
-- runs its own WhatsApp Cloud API number must be able to connect it here).
--
--   wa_cloud_connect_mode        'embedded_signup' (Meta popup under the Anvatrix app)
--                                | 'own_cloud_api' (client's own Meta app + permanent
--                                  System User token, pasted + live-verified)
--   wa_cloud_registration_state  'registered' | 'pin_required' — Embedded Signup no
--                                longer hard-fails when Meta rejects a fresh two-step PIN
--                                on an already-registered number; the number's existing
--                                PIN is collected afterwards via
--                                POST /v1/settings/whatsapp/register.
--   wa_cloud_webhook_state       'overridden' (per-tenant callback set on the WABA)
--                                | 'manual' (override refused; admin points the Meta
--                                  app's webhook at the CRM URL + verify token)
--
-- Additive. Run: node db/run-sql.js migrate-wa-cloud-connect-mode.sql
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_cloud_connect_mode TEXT;
ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_cloud_registration_state TEXT;
ALTER TABLE anvatrix.tenant_comms_config
  ADD COLUMN IF NOT EXISTS wa_cloud_webhook_state TEXT;

COMMIT;
