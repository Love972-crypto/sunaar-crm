-- ============================================================================
-- Day 92 — mark each tenant's DEFAULT branch (the auto-created "Head Office").
--
-- The signup transaction (services/provisionTenant.js) creates a "Head Office" branch
-- and assigns the super_admin's branch_id to it in the SAME txn, so that branch is
-- load-bearing — it must never be deleted/deactivated. This adds an `is_default` flag
-- so the app can show a "Default" badge and the API can block its deactivation.
--
-- `is_default` is in schema.sql's branches block, but `migrate.js` does NOT add columns
-- to an ALREADY-existing branches table (CREATE TABLE IF NOT EXISTS skips it). The Day-92
-- branches API now SELECTs/ORDERs BY is_default → run this FIRST or GET /v1/branches 500s
-- ("column does not exist").
--
-- ADDITIVE + idempotent: add the column, backfill the OLDEST branch per tenant (the one
-- created at signup) as default for any tenant that has none yet, then a partial unique
-- index enforces exactly one default per tenant. Safe to re-run. anvatrix.branches is
-- RLS-enabled but adding a column needs no rls.sql change. OWNER-HAND:
--   cd backend && node db/run-sql.js migrate-branch-default.sql
-- ============================================================================
ALTER TABLE anvatrix.branches ADD COLUMN IF NOT EXISTS is_default BOOLEAN NOT NULL DEFAULT FALSE;

UPDATE anvatrix.branches b
   SET is_default = TRUE
 WHERE b.id = (SELECT id FROM anvatrix.branches b2
                WHERE b2.tenant_id = b.tenant_id
                ORDER BY b2.created_at ASC, b2.id ASC
                LIMIT 1)
   AND NOT EXISTS (SELECT 1 FROM anvatrix.branches b3
                    WHERE b3.tenant_id = b.tenant_id AND b3.is_default);

CREATE UNIQUE INDEX IF NOT EXISTS ux_branches_tenant_default
  ON anvatrix.branches (tenant_id) WHERE is_default;
