-- ════════════════════════════════════════════════════════════════════════════════
-- Day 189 — Per-tenant custom legal documents (DPA / contract addenda). One row per
-- uploaded PRIVATE PDF (or common doc type). This is the TENANT-level analogue of the
-- per-EMPLOYEE employee_documents pattern (HRMS Phase 1): an admin uploads a signed DPA
-- or a contract addendum for THEIR workspace, the bytes live in the PRIVATE R2 bucket
-- (never a public URL — these are legal contracts), and the row here holds the pointer.
--
-- The r2_key binds the tenant: keys are `tenant/<tenantId>/tenant_document/<uuid>.<ext>`,
-- and the confirm step re-checks that prefix so a caller can't attach an object that lives
-- under another tenant. Read/written by the tenantDocuments route on req.db (RLS →
-- tenant_documents is in the rls.sql FOREACH → tenant_iso_ isolates it per tenant).
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-tenant-documents.sql
--   2) npm run migrate:rls          (rls.sql now lists 'tenant_documents')
--   3) restart the backend
-- ADDITIVE (a new table only) — safe to run live. Or just: npm run migrate:all
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.tenant_documents (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  doc_type    TEXT NOT NULL CHECK (doc_type IN ('dpa_custom','contract_addendum','other')),
  title       TEXT NOT NULL,
  r2_key      TEXT NOT NULL,                        -- PRIVATE bucket key: tenant/<tid>/tenant_document/<uuid>.<ext>
  file_name   TEXT,                                 -- operator-supplied original name (for the download filename)
  mime_type   TEXT,
  size_bytes  BIGINT,
  uploaded_by UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  notes       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- "This tenant's documents, newest first" (the admin list).
CREATE INDEX IF NOT EXISTS ix_tenant_documents_tenant
  ON anvatrix.tenant_documents (tenant_id, created_at DESC);
