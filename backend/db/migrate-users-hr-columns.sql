-- ============================================================================
-- Day 46 — ensure the org-chart HR columns exist on the `users` table.
--
-- These columns are in schema.sql's `CREATE TABLE IF NOT EXISTS anvatrix.users`, so a
-- FRESH DB already has them — but `migrate.js` does NOT add columns to an ALREADY-existing
-- users table (CREATE TABLE IF NOT EXISTS skips the whole table). department_id /
-- designation_id / is_crm_user are already queried in production (so they exist), but
-- shift_id / reporting_to_user_id / date_of_joining / date_of_leaving may be MISSING on a
-- DB created before Day 29. The Day-46 users API now SELECTs them → run this FIRST or
-- GET /v1/users 500s ("column does not exist").
--
-- ADDITIVE + idempotent (ADD COLUMN IF NOT EXISTS) → safe to re-run; existing columns are
-- a no-op. anvatrix.users is RLS-enabled but adding a nullable column needs no rls.sql
-- change. OWNER-HAND:
--   cd backend && node db/run-sql.js migrate-users-hr-columns.sql
-- ============================================================================
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS department_id        UUID REFERENCES anvatrix.departments(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS designation_id       UUID REFERENCES anvatrix.designations(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS reporting_to_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS shift_id             UUID REFERENCES anvatrix.shifts(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS date_of_joining      DATE,
  ADD COLUMN IF NOT EXISTS date_of_leaving      DATE;

-- Indexes for the org-chart joins (LEFT JOIN dept/designation/shift/manager on the list).
CREATE INDEX IF NOT EXISTS ix_users_department    ON anvatrix.users(department_id)        WHERE department_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_users_designation   ON anvatrix.users(designation_id)       WHERE designation_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_users_reporting_to  ON anvatrix.users(reporting_to_user_id) WHERE reporting_to_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_users_shift         ON anvatrix.users(shift_id)             WHERE shift_id IS NOT NULL;
