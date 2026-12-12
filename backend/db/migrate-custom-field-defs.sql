-- ============================================================================
-- Custom field DEFINITIONS — per-tenant, fully editable (§7.23 "Approach B").
--
-- Field definitions used to live in code (templates.js industry presets, read-only).
-- This table makes them DB rows a tenant admin can CREATE / EDIT / DELETE. The industry
-- presets are MATERIALISED LAZILY per tenant (NOT at signup):
--   • the admin "Custom fields" screen seeds them on first open (GET /v1/custom-fields), and
--   • db/backfill-custom-field-defs.js (owner-run, idempotent) seeds existing tenants in bulk.
-- Lead create/update + the lead form fall back to the in-code presets until a tenant is seeded.
-- Lead VALUES are unchanged — they still live in customers.custom_fields (JSONB).
--
-- 🚩 OWNER runs, in order:
--     node db/run-sql.js migrate-custom-field-defs.sql
--     npm run migrate:rls          (custom_field_definitions added to db/rls.sql)
--     node db/backfill-custom-field-defs.js
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.custom_field_definitions (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  key         TEXT NOT NULL,
  label       TEXT NOT NULL,
  type        TEXT NOT NULL,
  options     JSONB NOT NULL DEFAULT '[]'::jsonb,
  required    BOOLEAN NOT NULL DEFAULT FALSE,
  sort_order  INTEGER NOT NULL DEFAULT 0,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  -- TRUE for a field seeded from the industry template, FALSE for an admin-created one
  -- (purely informational — in Approach B presets are editable like any other field).
  is_preset   BOOLEAN NOT NULL DEFAULT FALSE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT custom_field_definitions_type_chk
    CHECK (type IN ('string','number','currency_inr','enum','multi_select','boolean','date')),
  -- One definition per key per tenant (the key is the stable JSONB key in customers.custom_fields).
  CONSTRAINT custom_field_definitions_key_uq UNIQUE (tenant_id, key)
);

CREATE INDEX IF NOT EXISTS ix_cfd_tenant
  ON anvatrix.custom_field_definitions(tenant_id, sort_order)
  WHERE is_active;

-- Idempotent: ensure the tenant FK CASCADES even on a table created by an earlier run
-- (a no-cascade FK blocks tenant deletes — incl. test teardowns + a future tenant purge).
-- Safe to re-run. 🚩 OWNER: re-run this file once to apply the cascade to the live table.
ALTER TABLE anvatrix.custom_field_definitions
  DROP CONSTRAINT IF EXISTS custom_field_definitions_tenant_id_fkey;
ALTER TABLE anvatrix.custom_field_definitions
  ADD CONSTRAINT custom_field_definitions_tenant_id_fkey
  FOREIGN KEY (tenant_id) REFERENCES anvatrix.tenants(id) ON DELETE CASCADE;
