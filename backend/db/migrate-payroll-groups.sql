-- ============================================================================
-- Sprint 31-32 / HRMS Phase 3 (Payroll) — Day 1 — Payroll Groups (compensation templates)
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs these BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — apply the FOUR payroll migrations in FK order, THEN RLS:
--     1) node db/run-sql.js migrate-payroll-groups.sql            (this file — the template store)
--     2) node db/run-sql.js migrate-payroll-group-assignment.sql  (branches/users FK → payroll_groups)
--     3) node db/run-sql.js migrate-payroll-runs.sql              (payroll_runs + payroll_run_lines)
--     4) node db/run-sql.js migrate-payslips.sql                  (payslips FK → payroll_run_lines)
--     5) npm run migrate:rls                                      (rls.sql FOREACH lists all 4 tables)
-- If migrate:rls runs BEFORE these tables exist, ALTER … ENABLE RLS on a missing table aborts the
-- RLS step (a name in the FOREACH for a non-existent table fails `npm run migrate:rls`). Registered
-- in db/migrate-all.js `beforeRls` (after migrate-employee-documents.sql), same FK order as above.
--
-- MODEL (hrms.md §5.4 / §5.9):
--   • A payroll_group is a per-tenant COMPENSATION TEMPLATE (a reusable bundle of gross-wage heads
--     + statutory toggles + payroll rules) that branches/employees are assigned to (see
--     migrate-payroll-group-assignment.sql). It is NOT a per-employee CTC breakup (that is the
--     legacy salary_structures builder, which coexists — no data migration in Phase 3).
--   • Soft-delete via is_active (the Day-2 DELETE flips is_active=FALSE; an in-use group is guarded
--     against deactivation). At most ONE active group may share a (tenant,name) — see the index.
--   • The whole template lives in `config` JSONB (free-form, validated APP-SIDE by the Day-2 Zod
--     schema, NOT a DB CHECK — so Days 4/5 can extend heads/rules with NO migration). The compute
--     engine (Day 4 services/payrollRun.js) is the sole interpreter; this table only STORES it.
--
-- `config` JSONB shape (authoritative validator = routes/payrollGroups.js Zod schema, Day 2):
--   {
--     "gross_wages_heads": [               -- the bottom-up gross-wage expansion (Day-4 D4.1)
--       { "key": "basic", "name": "Basic",
--         "calc_type": "fixed" | "percent_of_ctc" | "percent_of_basic" | "percent_of_gross" | "balancing",
--         "calc_value": 40,               -- the % or fixed monthly input (percent_* require it;
--                                         --   fixed/balancing forbid it — the percentCoherent rule)
--         "is_pf_wage": true,             -- Σ is_pf_wage heads → the EPF (Basic+DA) base
--         "is_esi_wage": true,            -- Σ is_esi_wage heads → the ESI gross base
--         "is_bonus_wage": false, "is_gratuity_wage": false,
--         "is_lta_eligible": false, "is_taxable": true }
--     ],
--     "other_deduction_heads": [          -- non-statutory recurring deductions (owner-defined)
--       { "key": "...", "name": "...", "calc_type": "...", "calc_value": ... }
--     ],
--     "statutory": {                      -- per-statute master toggles (employee flags AND these gate a line)
--       "pf_enabled": true, "esi_enabled": true, "pt_enabled": true,
--       "lwf_enabled": false, "tds_enabled": false,
--       "pf_apply_wage_ceiling": true     -- honour the ₹15k EPF ceiling (computeEpf applyWageCeiling)
--     },
--     "rules": {
--       "daily_wage_basis": "calendar_days" | "working_days" | "fixed_26",  -- LOCKED default calendar_days
--       "off_day_multiplier": 2,          -- pay factor for off_days_worked (Day-4 D4.3)
--       "ot_model": "...",                -- overtime model (placeholder; Day-4/5 interpret)
--       "rounding": "rupee",              -- money rounding policy (Day-4 D4.7 roundRupee/round2)
--       "cycle": "calendar_month"         -- LOCKED: payroll cycle = calendar month
--     }
--   }
-- Money columns elsewhere are NUMERIC(15,2) rupees (the repo's large-rupee convention); this table
-- holds NO money columns (all amounts live inside config / are computed per-run downstream).
-- ============================================================================

BEGIN;

-- ── Payroll group (one row per per-tenant compensation template) ──────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.payroll_groups (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,                              -- per-tenant unique (case-sensitive, see index)
  config      JSONB NOT NULL DEFAULT '{}'::jsonb,         -- the full template (shape documented above)
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,              -- soft-delete flag (Day-2 DELETE flips FALSE)
  created_by  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

-- Hot list path: the Day-2 GET list filters is_active=TRUE most of the time; a partial index keeps
-- the active set tight (deactivated groups fall out of the index entirely).
CREATE INDEX IF NOT EXISTS ix_payroll_groups_active
  ON anvatrix.payroll_groups (tenant_id, name) WHERE is_active;

COMMIT;
