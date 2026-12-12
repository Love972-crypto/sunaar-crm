-- ============================================================================
-- Day 113 — Website form embed (external lead source #3).
-- OWNER-HAND migration. Run:  node db/run-sql.js migrate-lead-forms.sql
-- THEN (after rls.sql lists lead_forms):  npm run migrate:rls
-- Additive / idempotent. A tenant's embeddable lead-capture form is resolved on the PUBLIC submit
-- endpoint by an OPAQUE, immutable public_key (NOT tenants.slug — slug is mutable, so embeds would
-- break on rename + the slug is enumerable). settings jsonb is the Day-114 customization seam.
-- ============================================================================
BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.lead_forms (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  public_key       TEXT NOT NULL UNIQUE,                 -- opaque routing key embedded in the snippet
  name             TEXT NOT NULL DEFAULT 'Website form',
  settings         JSONB NOT NULL DEFAULT '{}'::jsonb,    -- D114: fields / colors / redirect_url / success_message
  allowed_origins  TEXT[] NOT NULL DEFAULT '{}',          -- optional Origin allowlist ('{}' = any origin)
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  submission_count INTEGER NOT NULL DEFAULT 0,
  created_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_lead_forms_tenant ON anvatrix.lead_forms (tenant_id);

-- consent_audit_log.source CHECK (migrate-consent-day78.sql:23) only allows
-- ('ui','whatsapp_stop','bulk_import','system'). A website-form consent write needs its own value or
-- it 23514-violates and aborts the create txn — the exact CHECK gotcha the FB build hit with 'system'.
-- The inline CHECK is auto-named consent_audit_log_source_check; drop + re-add with 'web_form'.
ALTER TABLE anvatrix.consent_audit_log DROP CONSTRAINT IF EXISTS consent_audit_log_source_check;
-- Keep the CURRENT accumulated source set here too. migrate:all is repeatable and each file
-- commits separately; restoring this migration's old narrow set would reject legitimate Google
-- Sheets/webhook writes until the later files re-widened it.
ALTER TABLE anvatrix.consent_audit_log ADD CONSTRAINT consent_audit_log_source_check
  CHECK (source IN ('ui','whatsapp_stop','bulk_import','system','web_form','google_sheets','webhook')) NOT VALID;

COMMIT;
