-- ============================================================================
-- Day 146 — Tenant data export (Sprint 30 · W30 · DPDP §11 right to access/portability).
-- A tenant admin requests a full export of the workspace's data; a scheduled job
-- (jobs/tenantExportSweeper.js) builds an ENCRYPTED ZIP of every tenant-scoped table,
-- uploads it to Cloudflare R2, and emails a presigned download link with a 7-day TTL.
-- This table is the durable job queue + audit trail of those exports.
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-tenant-data-exports.sql
--     npm run migrate:rls   ← REQUIRED: tenant_data_exports is a NEW tenant-scoped table
--                             appended to the db/rls.sql FOREACH array.
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-dpdp-requests.sql.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.tenant_data_exports (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  requested_by   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  status         TEXT NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending','processing','completed','failed')),
  storage_key    TEXT,                 -- R2 object key of the encrypted ZIP (set on completion)
  download_url   TEXT,                 -- presigned GET URL (set on completion; expires per url_expires_at)
  url_expires_at TIMESTAMPTZ,          -- when the presigned link stops working (7-day TTL)
  size_bytes     BIGINT,               -- encrypted archive size
  table_count    INTEGER,             -- how many tenant tables were included (audit)
  row_count      BIGINT,              -- total rows exported (audit)
  delivered_to   TEXT,                 -- the email the link was sent to
  error          TEXT,                 -- failure reason (status='failed')
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at   TIMESTAMPTZ
);

-- Per-tenant admin list (newest first).
CREATE INDEX IF NOT EXISTS ix_tenant_data_exports_tenant_created
  ON anvatrix.tenant_data_exports (tenant_id, created_at DESC);

-- The sweeper's claim predicate: the oldest pending job across all tenants (FOR UPDATE SKIP LOCKED).
CREATE INDEX IF NOT EXISTS ix_tenant_data_exports_pending
  ON anvatrix.tenant_data_exports (created_at)
  WHERE status = 'pending';

COMMIT;
