-- ============================================================================
-- Sprint 31-32 / HRMS Phase 3 (Payroll) — Day 1 — Payroll group assignment FKs
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — MUST run AFTER migrate-payroll-groups.sql (these FKs reference
-- anvatrix.payroll_groups(id), which that migration creates):
--     1) node db/run-sql.js migrate-payroll-groups.sql            (creates payroll_groups)
--     2) node db/run-sql.js migrate-payroll-group-assignment.sql  (this file)
-- Both columns are ADDITIVE ALTERs on already-RLS-enabled tables (branches, users) — they add NO
-- new table and need NO rls.sql change. Registered in db/migrate-all.js `beforeRls` (after
-- migrate-payroll-groups.sql) only to keep the FK-dependency order intact for a fresh-DB rebuild.
--
-- ASSIGNMENT MODEL (Day-5 group resolution precedence — D5/L-JOINER-1):
--     users.payroll_group_id  ??  branches.payroll_group_id  ??  tenant default
--   • branches.payroll_group_id = the per-BRANCH default template (every employee in the branch
--     whose own override is NULL inherits it).
--   • users.payroll_group_id    = the per-EMPLOYEE OVERRIDE (wins over the branch default).
--   • employee_count for a group (Day-2, LOCKED) = users directly assigned (users.payroll_group_id
--     = id) PLUS users whose branch maps to the group AND whose own override is NULL.
-- BOTH are UUID … ON DELETE SET NULL: deactivating/removing a group must NEVER cascade-delete a
-- branch or an employee — the reference simply nulls out (the row falls back to the next precedence
-- level). This matches the salary_structure_components soft-link convention (ON DELETE SET NULL).
--
-- DO NOT re-add the Phase-1 HR-profile columns. users.monthly_salary / salary_type / pf_applicable /
-- esi_applicable already exist (migrate-users-hr-profile-columns.sql) and are UNTOUCHED here — the
-- group supplies the gross-wage HEADS + statutory toggles; users.monthly_salary remains the gross
-- the heads expand (Day-4 D4.1), and pf_applicable/esi_applicable remain the per-employee statutory
-- flags that (with the group toggle) gate each statutory line.
-- ============================================================================

BEGIN;

-- Per-branch default payroll template (NULL = no branch default → fall through to tenant default).
ALTER TABLE anvatrix.branches
  ADD COLUMN IF NOT EXISTS payroll_group_id UUID REFERENCES anvatrix.payroll_groups(id) ON DELETE SET NULL;

-- Per-employee override (NULL = inherit the branch default). Wins over branches.payroll_group_id.
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS payroll_group_id UUID REFERENCES anvatrix.payroll_groups(id) ON DELETE SET NULL;

-- The Day-2 employee_count + in-use guard filter users by their assigned group; index the override.
CREATE INDEX IF NOT EXISTS ix_users_payroll_group
  ON anvatrix.users (tenant_id, payroll_group_id) WHERE payroll_group_id IS NOT NULL;

COMMIT;
