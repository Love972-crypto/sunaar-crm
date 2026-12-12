-- ============================================================================
-- Day 118 — Generic inbound lead webhook (Zapier-compatible, external lead source #5). An external
-- system POSTs a JSON lead to POST /v1/public/lead-webhooks/:publicKey and it flows into the CRM
-- Leads inbox via services/leadIngest.js (source='webhook'). Mirrors lead_forms (Day 113): routed by
-- an OPAQUE immutable public_key (NOT the mutable, enumerable tenant slug), with an AES-256-GCM
-- signing secret for OPTIONAL HMAC (default off → true no-code Zapier; the URL key authenticates).
--
-- 🚩 OWNER runs (additive/idempotent):
--     node db/run-sql.js migrate-lead-webhooks.sql
--     npm run migrate:rls   ← REQUIRED: lead_webhooks is a NEW tenant-scoped table holding ENCRYPTED
--                             per-tenant signing secrets — appended to the db/rls.sql FOREACH array
--                             (omission = a SILENT cross-tenant leak of signing secrets).
--   Registered in db/migrate-all.js `beforeRls` so a fresh-DB migrate:all creates it before RLS.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.lead_webhooks (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  public_key          TEXT NOT NULL UNIQUE,                 -- opaque routing key in the URL (wh_<base64url>)
  name                TEXT NOT NULL DEFAULT 'Incoming webhook',
  signing_secret_enc  TEXT,            -- AES-256-GCM "iv:tag:ct"; NULL = no-secret (URL-key-only) mode
  require_signature   BOOLEAN NOT NULL DEFAULT FALSE,        -- enforce HMAC only when the tenant opts in
  field_map           JSONB   NOT NULL DEFAULT '{}'::jsonb,  -- { crmField: incomingKey } overrides; {} = default aliases
  -- Bulk-import consent posture (mirrors Google Sheets): the admin attests a lawful basis to contact
  -- leads piped in. Grants NO WhatsApp consent (txn/promo stay FALSE); it is the audit of the claim.
  lawful_basis_ack_by UUID,
  lawful_basis_ack_at TIMESTAMPTZ,
  is_active           BOOLEAN NOT NULL DEFAULT TRUE,
  delivery_count      INTEGER NOT NULL DEFAULT 0,            -- surfaced on the admin card ("N received")
  last_received_at    TIMESTAMPTZ,
  created_by          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Per-tenant admin list. (public_key already has a UNIQUE index for the public-route lookup.)
CREATE INDEX IF NOT EXISTS ix_lead_webhooks_tenant ON anvatrix.lead_webhooks (tenant_id);

-- applyConsent(source='webhook') would 23514-violate consent_audit_log_source_check (rolling back the
-- whole lead-create txn → a 500 → a Zapier retry-storm) unless 'webhook' is allowed. Carry forward the
-- full accumulated list (last extended by migrate-google-sheets.sql) + 'webhook'.
ALTER TABLE anvatrix.consent_audit_log DROP CONSTRAINT IF EXISTS consent_audit_log_source_check;
-- NOT VALID for re-run safety on a populated DB (see migrate-lead-forms.sql). This is the full current
-- source list; new inserts are enforced against it.
ALTER TABLE anvatrix.consent_audit_log ADD CONSTRAINT consent_audit_log_source_check
  CHECK (source IN ('ui', 'whatsapp_stop', 'bulk_import', 'system', 'web_form', 'google_sheets', 'webhook')) NOT VALID;

COMMIT;
