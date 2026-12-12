-- ============================================================================
-- HRMS Phase 1 / Day 1 — employee document catalog + uploaded documents.
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-employee-documents.sql  (this file — creates the tables)
--     2) npm run migrate:rls                                (rls.sql FOREACH must already list
--                                                            'document_types','employee_documents')
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on a table that doesn't exist yet, and
-- until both run the new tables have NO RLS policy → a SILENT cross-tenant leak window. KYC docs
-- are sensitive PII, so the tenant scope here is non-negotiable. Registered in migrate-all.js
-- `beforeRls` (after migrate-salary-structures.sql).
--
-- MODEL:
--   • document_types — the per-tenant catalog of what an employee should provide (§5.6). Seeded
--     for NEW tenants by services/documentTypeDefaults.js (provisionTenant) and back-filled for
--     EXISTING tenants by seed-document-types.sql; both share DEFAULT_DOCUMENT_TYPES as the single
--     source of truth. `conditional_rule` makes a type required only when the rule holds (Phase 1
--     evaluates 'pf_applicable' from users.pf_applicable; 'experienced'/'mid_year_joiner' ship in
--     the CHECK but are not yet evaluated — Phase 2).
--   • employee_documents — one row per uploaded file (PRIVATE R2 object; r2_key is the storage
--     key). doc_type_id is a SOFT link (ON DELETE SET NULL) so retyping/removing a catalog entry
--     never deletes an employee's file. user_id / tenant_id cascade with the employee / tenant.
--
-- NOTE — `expires_at DATE` is the LOCKED column name (supersedes hrms.md §6.2's `url_expires`);
-- it is clearer and drives the Day-7 doc-expiry chips later. Ships DORMANT in Phase 1 (no day
-- reads/writes it yet). Days 3/4 reference `expires_at`.
-- ============================================================================

-- ── Document types (per-tenant catalog) ───────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.document_types (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  category          TEXT NOT NULL,                         -- 'Identity/KYC','Employment','Education','Bank','Statutory/Tax','Other'
  name              TEXT NOT NULL,                         -- 'Aadhaar Card', 'PAN Card', …
  is_mandatory      BOOLEAN NOT NULL DEFAULT FALSE,
  conditional_rule  TEXT,                                  -- NULL = unconditional; else gated on an employee fact
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  sort_order        INTEGER NOT NULL DEFAULT 0,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT document_types_conditional_chk
    CHECK (conditional_rule IS NULL OR conditional_rule IN ('experienced','pf_applicable','mid_year_joiner')),
  UNIQUE (tenant_id, name)
);

-- ── Employee documents (one row per uploaded PRIVATE file) ──────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.employee_documents (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id)   ON DELETE CASCADE,
  -- Soft link to the catalog: SET NULL so removing a document_type never deletes the file.
  doc_type_id   UUID REFERENCES anvatrix.document_types(id) ON DELETE SET NULL,
  file_name     TEXT NOT NULL,
  r2_key        TEXT NOT NULL,                             -- tenant/<tenantId>/employee_document/<userId>/<uuid>.<ext>
  uploaded_by   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  expires_at    DATE,                                      -- LOCKED name (see header); dormant in Phase 1
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_employee_documents_user
  ON anvatrix.employee_documents (tenant_id, user_id);
CREATE INDEX IF NOT EXISTS ix_employee_documents_doctype
  ON anvatrix.employee_documents (tenant_id, doc_type_id);
