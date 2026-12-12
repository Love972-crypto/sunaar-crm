-- ============================================================================
-- §7.6 — WhatsApp template COMPONENTS (header / footer / buttons).
-- Additive to the Day-73 `whatsapp_templates` table (see migrate-whatsapp-templates.sql).
-- Idempotent + re-runnable on Neon PG 15. Owner-run:
--     node db/run-sql.js migrate-whatsapp-template-components.sql
-- NO RLS change — same table; the existing tenant_iso / platform_all policies already
-- cover these columns. (The category CHECK already permits AUTHENTICATION.)
-- ============================================================================
BEGIN;

ALTER TABLE anvatrix.whatsapp_templates
  ADD COLUMN IF NOT EXISTS header_type TEXT,                          -- 'TEXT' (media = later) | NULL
  ADD COLUMN IF NOT EXISTS header_text TEXT,                          -- when header_type='TEXT' (<=60)
  ADD COLUMN IF NOT EXISTS footer_text TEXT,                          -- <=60, no variables
  ADD COLUMN IF NOT EXISTS buttons JSONB NOT NULL DEFAULT '[]'::jsonb; -- [{type,text,url?,phone_number?}]

-- header_type: TEXT only in V1 (media headers are a later add); NULL = no header.
ALTER TABLE anvatrix.whatsapp_templates
  DROP CONSTRAINT IF EXISTS whatsapp_templates_header_type_chk;
ALTER TABLE anvatrix.whatsapp_templates
  ADD CONSTRAINT whatsapp_templates_header_type_chk
  CHECK (header_type IS NULL OR header_type IN ('TEXT', 'IMAGE', 'VIDEO', 'DOCUMENT'));

COMMIT;
