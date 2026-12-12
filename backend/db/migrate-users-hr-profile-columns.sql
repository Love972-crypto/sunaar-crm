-- ============================================================================
-- HRMS Phase 1 / Day 1 — employee HR-profile columns on the `users` table (§6.1).
--
-- The Day-2 users API SELECTs (DETAIL_COLS) and PATCHes these 17 fields → run this
-- FIRST or GET/PATCH /v1/users 500s ("column does not exist"). They are NOT in
-- schema.sql's CREATE TABLE for anvatrix.users on an already-existing DB, and
-- `migrate.js` does NOT add columns to an already-existing table (CREATE TABLE IF
-- NOT EXISTS skips the whole table) — hence this additive ALTER.
--
-- ADDITIVE + idempotent (ADD COLUMN IF NOT EXISTS) → safe to re-run; existing
-- columns are a no-op. No CHECK constraints (app/zod validates, per repo precedent —
-- e.g. salary_type/gender are enum-checked in the Zod patchSchema, not the DB) and
-- no index (these are per-row profile fields, never join/filter keys). No
-- payroll_group_id (no payroll_groups table in Phase 1 — deferred to Phase 3).
--
-- anvatrix.users is RLS-enabled but adding nullable columns needs NO rls.sql change.
--
-- RUN ORDER IS LOAD-BEARING (registered in migrate-all.js `afterRls`). OWNER-HAND:
--     1) cd backend && node db/run-sql.js migrate-users-hr-profile-columns.sql
--     2) npm run migrate:rls
-- ============================================================================
ALTER TABLE anvatrix.users
  -- Statutory identifiers (KYC / payroll).
  ADD COLUMN IF NOT EXISTS pf_account_no          TEXT,
  ADD COLUMN IF NOT EXISTS uan_no                 TEXT,
  ADD COLUMN IF NOT EXISTS esic_ip_no             TEXT,
  ADD COLUMN IF NOT EXISTS pan_no                 TEXT,
  ADD COLUMN IF NOT EXISTS pf_applicable          BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS esi_applicable         BOOLEAN NOT NULL DEFAULT TRUE,
  -- Compensation summary (the per-employee salary_structures table holds the breakup).
  ADD COLUMN IF NOT EXISTS salary_type            TEXT,
  ADD COLUMN IF NOT EXISTS monthly_salary         NUMERIC(15,2),
  -- Bank (salary disbursal).
  ADD COLUMN IF NOT EXISTS bank_account_no        TEXT,
  ADD COLUMN IF NOT EXISTS bank_ifsc              TEXT,
  ADD COLUMN IF NOT EXISTS bank_name              TEXT,
  ADD COLUMN IF NOT EXISTS bank_holder_name       TEXT,
  -- Personal.
  ADD COLUMN IF NOT EXISTS dob                    DATE,
  -- gender: deliberate no-op — already added by migrate-leave-tables.sql:119
  --   (ALTER TABLE anvatrix.users ADD COLUMN IF NOT EXISTS gender TEXT). Listed
  --   here for §6.1 completeness; intentionally NO CHECK / NO NOT NULL so this
  --   never conflicts with the existing column (a conflicting constraint is the
  --   only hazard). The Zod patchSchema enforces the value set (male/female/other).
  -- ADD COLUMN IF NOT EXISTS gender              TEXT,   -- see note above
  ADD COLUMN IF NOT EXISTS address                TEXT,
  ADD COLUMN IF NOT EXISTS emergency_contact_name TEXT,
  ADD COLUMN IF NOT EXISTS emergency_contact_phone TEXT;
