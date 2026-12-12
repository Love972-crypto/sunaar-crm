-- ============================================================================
-- WhatsApp message templates (§7.6 · Phase 2, Day 73).
--
-- Per-tenant templates the admin submits to 360Dialog's WABA template API, plus their Meta
-- review status + quality rating. Status/quality updates arrive on the SAME inbound webhook
-- (field = 'message_template_status_update' / 'message_template_quality_update', Day 73).
-- Meta identifies a template by (name, language) — each language is a separate entity.
--
-- 🚩 OWNER runs, in order:
--     node db/run-sql.js migrate-whatsapp-templates.sql
--     npm run migrate:rls          (whatsapp_templates appended to db/rls.sql)
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.whatsapp_templates (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name              TEXT NOT NULL,        -- lowercase snake_case; Meta's template identifier (with language)
  language          TEXT NOT NULL,        -- 'en','hi',… — each language is a SEPARATE template entity
  category          TEXT NOT NULL,        -- MARKETING | UTILITY | AUTHENTICATION (Meta template categories)
  body              TEXT NOT NULL,        -- body text with {{1}}, {{2}} positional variables
  status            TEXT NOT NULL DEFAULT 'pending',  -- pending|approved|rejected|paused|disabled
  quality_rating    TEXT,                 -- HIGH|MEDIUM|LOW (NULL until Meta reports via webhook)
  rejection_reason  TEXT,                 -- set when status = 'rejected'
  meta_template_id  TEXT,                 -- the id Meta/360Dialog assigns on submit
  submitted_via     TEXT NOT NULL DEFAULT '360dialog',  -- 360dialog | aisensy
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT wa_templates_category_chk CHECK (category IN ('MARKETING', 'UTILITY', 'AUTHENTICATION')),
  CONSTRAINT wa_templates_status_chk   CHECK (status IN ('pending', 'approved', 'rejected', 'paused', 'disabled')),
  -- Meta identifies a template by (name, language) → one row per tenant per (name, language).
  CONSTRAINT wa_templates_uq UNIQUE (tenant_id, name, language)
);

CREATE INDEX IF NOT EXISTS ix_wa_templates_tenant
  ON anvatrix.whatsapp_templates (tenant_id, created_at DESC);

COMMIT;
