-- WhatsApp templates: named variables + LOCATION header (owner ask 22-Aug-2026).
-- Additive + idempotent. Meta supports two parameter formats per template — POSITIONAL ({{1}})
-- and NAMED ({{first_name}}) — and a LOCATION header whose pin is supplied at send time.
--   parameter_format : 'POSITIONAL' | 'NAMED' (what the stored body/header uses; drives the
--                      send-time `parameter_name` shape and the fill UI)
--   header_type      : CHECK widened to permit 'LOCATION' (no media URL / text for it)
ALTER TABLE anvatrix.whatsapp_templates
  ADD COLUMN IF NOT EXISTS parameter_format TEXT NOT NULL DEFAULT 'POSITIONAL';

ALTER TABLE anvatrix.whatsapp_templates
  DROP CONSTRAINT IF EXISTS whatsapp_templates_parameter_format_chk;
ALTER TABLE anvatrix.whatsapp_templates
  ADD CONSTRAINT whatsapp_templates_parameter_format_chk
  CHECK (parameter_format IN ('POSITIONAL', 'NAMED'));

ALTER TABLE anvatrix.whatsapp_templates
  DROP CONSTRAINT IF EXISTS whatsapp_templates_header_type_chk;
ALTER TABLE anvatrix.whatsapp_templates
  ADD CONSTRAINT whatsapp_templates_header_type_chk
  CHECK (header_type IS NULL OR header_type IN ('TEXT', 'IMAGE', 'VIDEO', 'DOCUMENT', 'LOCATION'));
