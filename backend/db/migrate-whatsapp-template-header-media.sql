-- ============================================================================
-- §7.6 — WhatsApp template MEDIA HEADER (Slice B). Stores the public R2 URL of an
-- IMAGE / VIDEO / DOCUMENT header. `header_type` already permits those values (the
-- components migration's CHECK constraint); this adds the URL to go with them.
-- Additive, idempotent, re-runnable on Neon PG 15. Owner-run via db/migrate.js pattern.
-- NO RLS change — same table; existing tenant_iso / platform_all policies cover it.
-- ============================================================================
BEGIN;

ALTER TABLE anvatrix.whatsapp_templates
  ADD COLUMN IF NOT EXISTS header_media_url TEXT; -- public R2 URL for IMAGE/VIDEO/DOCUMENT header | NULL

COMMIT;
