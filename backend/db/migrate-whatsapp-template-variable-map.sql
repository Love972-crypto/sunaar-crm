-- ============================================================================
-- §7.6 — WhatsApp template VARIABLE BINDINGS. Maps each body {{n}} to a CRM field
-- (e.g. {"1":"name","2":"city","3":"__manual__"}) so a send auto-fills from the
-- customer. Additive to the Day-73 `whatsapp_templates` table. Idempotent +
-- re-runnable on Neon PG 15. Owner-run:
--     node db/run-sql.js migrate-whatsapp-template-variable-map.sql
-- NO RLS change — same table; the existing tenant_iso / platform_all policies
-- already cover this column. NULL = no bindings (body-only / pre-migration rows).
-- ============================================================================
BEGIN;

ALTER TABLE anvatrix.whatsapp_templates
  ADD COLUMN IF NOT EXISTS variable_map JSONB; -- {"1":"name","2":"cf:budget","3":"__manual__"} | NULL

COMMIT;
