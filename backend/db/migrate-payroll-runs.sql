-- ============================================================================
-- Sprint 31-32 / HRMS Phase 3 (Payroll) — Day 1 — Payroll runs + run lines (the monthly engine)
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — MUST run AFTER migrate-payroll-groups.sql + the assignment FKs and
-- BEFORE migrate-payslips.sql (payslips.run_line_id FKs payroll_run_lines, created here):
--     1) node db/run-sql.js migrate-payroll-groups.sql
--     2) node db/run-sql.js migrate-payroll-group-assignment.sql
--     3) node db/run-sql.js migrate-payroll-runs.sql   (this file — TWO tables)
--     4) node db/run-sql.js migrate-payslips.sql
--     5) npm run migrate:rls   ← REQUIRED: payroll_runs + payroll_run_lines are NEW tenant-scoped
--                                tables carrying sensitive compensation PII, appended to the
--                                db/rls.sql FOREACH array — OMITTING EITHER IS A SILENT CROSS-TENANT
--                                LEAK. If migrate:rls runs before they exist it aborts the RLS step.
--   Registered in db/migrate-all.js `beforeRls` (after the assignment FKs).
--
-- MODEL (hrms.md §5.4 / §5.9):
--   • payroll_runs — ONE row per period × scope. status: draft → finalized → paid (one direction;
--     finalize LOCKS the period, pay is IRREVERSIBLE — definalize a PAID run = 409). branch_id NULL
--     = an ALL-BRANCH (whole-tenant) run; a non-NULL branch_id scopes the run to one branch.
--   • payroll_run_lines — ONE row per (run, employee): the day-breakdown ints (from the Day-1.5
--     split-aware muster) × the group's gross heads − statutory − penalties + OT/extras = net_payable.
--     `snapshot` JSONB is WRITTEN AT FINALIZE and is the FROZEN read source thereafter — all
--     post-finalize reads (read-only register, finalized history, payslip PDF) consume ONLY the
--     persisted line columns + snapshot, NEVER a live recompute (FINALIZE IMMUTABILITY — D5.4/L-IMMUT-1).
--
-- FINALIZE-IMMUTABILITY: the money columns below are PERSISTED at compute and frozen at finalize.
-- Editing the group's heads/gross AFTER finalize must NOT change a finalized line — Day-5 reads the
-- stored columns + snapshot, not computePayrollLine. This file just provides the durable columns.
--
-- Money: ALL money columns are NUMERIC(15,2) rupees (the repo's large-rupee convention; matches
-- customers.deal_value + salary_structures). ZERO float — no IEEE-754 on money (Day-4 D4.7).
-- Day ints are INTEGER NOT NULL DEFAULT 0 (a sparse line with no attendance reads as all-zero days).
-- ============================================================================

BEGIN;

-- ── Payroll run (one per period × scope) ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.payroll_runs (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  period_start  DATE NOT NULL,
  period_end    DATE NOT NULL,
  type          TEXT,                                     -- payroll module/type label (e.g. 'monthly'); free TEXT
  status        TEXT NOT NULL DEFAULT 'draft',            -- draft → finalized → paid (see CHECK)
  -- Scope. NULL branch_id = an ALL-BRANCH (whole-tenant) run. Both are SET NULL: deleting a branch
  -- or deactivating a group must never cascade-delete a (possibly finalized/paid) run.
  branch_id     UUID REFERENCES anvatrix.branches(id)       ON DELETE SET NULL,
  group_id      UUID REFERENCES anvatrix.payroll_groups(id) ON DELETE SET NULL,
  totals        JSONB NOT NULL DEFAULT '{}'::jsonb,        -- run-level rollups (count, sum net, excluded[], …)
  finalized_by  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  finalized_at  TIMESTAMPTZ,
  paid_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  paid_at       TIMESTAMPTZ,
  created_by    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT payroll_runs_status_chk CHECK (status IN ('draft','finalized','paid')),
  CONSTRAINT payroll_runs_period_chk CHECK (period_end >= period_start)
);

-- ── "One open run per window" guards (Risk H-NULLBR-1) ─────────────────────────────────
-- A non-paid run is an OPEN run; at most one may exist per window so a second draft/finalized run
-- cannot double-pay the same employees. TWO partial-unique indexes are required because Postgres
-- treats NULL <> NULL — a single index on (…, branch_id) would let TWO all-branch (branch_id IS
-- NULL) open runs coexist. Index #1 covers the branch-scoped case; index #2 closes the all-branch
-- NULL-branch hole. (A PAID run is excluded from both so a fresh period can open after pay.)
CREATE UNIQUE INDEX IF NOT EXISTS uq_payroll_runs_open
  ON anvatrix.payroll_runs (tenant_id, period_start, period_end, branch_id)
  WHERE status <> 'paid';
CREATE UNIQUE INDEX IF NOT EXISTS uq_payroll_runs_open_allbranch
  ON anvatrix.payroll_runs (tenant_id, period_start, period_end)
  WHERE status <> 'paid' AND branch_id IS NULL;

-- Per-tenant run listing (Day-7 finalized-payroll history, newest first).
CREATE INDEX IF NOT EXISTS ix_payroll_runs_tenant_period
  ON anvatrix.payroll_runs (tenant_id, period_start DESC);

-- ── Payroll run line (one per run × employee) ──────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.payroll_run_lines (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- Deleting the parent run deletes its lines (the run owns its lines); a draft recompute does a
  -- delete+reinsert in one txn (Day 5), so CASCADE is the correct ownership.
  run_id             UUID NOT NULL REFERENCES anvatrix.payroll_runs(id) ON DELETE CASCADE,
  -- SET NULL (not CASCADE): an offboarded employee must NOT erase a finalized/paid line of record.
  user_id            UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,

  -- Day breakdown (from the Day-1.5 split-aware muster). off_days_worked is an EXPLICIT input
  -- (a punch on a weekly-off is hidden by the muster 'WO' bucket — Day-4 D4.3 / Risk C-OFFDAY-1).
  full_days          INTEGER NOT NULL DEFAULT 0,
  half_days          INTEGER NOT NULL DEFAULT 0,
  off_days           INTEGER NOT NULL DEFAULT 0,          -- weekly-offs in the period
  off_days_worked    INTEGER NOT NULL DEFAULT 0,          -- weekly-offs the employee actually worked
  paid_leave_days    INTEGER NOT NULL DEFAULT 0,          -- approved PAID leave (leave_types.is_paid = true)
  unpaid_days        INTEGER NOT NULL DEFAULT 0,          -- LWP / unpaid leave (docks pay)
  paid_days          INTEGER NOT NULL DEFAULT 0,          -- the resolved paid-day count (subtractive ratio numerator)

  -- Money (ALL NUMERIC(15,2), zero float). gross_earnings = earned_wages + other_earnings +
  -- overtime + extras; net_payable = gross_earnings − (epf+esi+pt+tds+penalties+other_deductions).
  daily_wage         NUMERIC(15,2) NOT NULL DEFAULT 0,
  gross_wages        NUMERIC(15,2) NOT NULL DEFAULT 0,    -- full monthly gross (Σ heads)
  earned_wages       NUMERIC(15,2) NOT NULL DEFAULT 0,    -- gross_wages × paid-day ratio (LOP-prorated)
  other_earnings     NUMERIC(15,2) NOT NULL DEFAULT 0,
  overtime           NUMERIC(15,2) NOT NULL DEFAULT 0,
  extras             NUMERIC(15,2) NOT NULL DEFAULT 0,
  gross_earnings     NUMERIC(15,2) NOT NULL DEFAULT 0,    -- total earnings before deductions
  epf                NUMERIC(15,2) NOT NULL DEFAULT 0,
  esi                NUMERIC(15,2) NOT NULL DEFAULT 0,
  pt                 NUMERIC(15,2) NOT NULL DEFAULT 0,
  tds                NUMERIC(15,2) NOT NULL DEFAULT 0,     -- v1: 0 (TDS descoped, snapshot tds_mode:'manual')
  penalties          NUMERIC(15,2) NOT NULL DEFAULT 0,     -- SUM(attendance_records.late_fine_amount) (D5.3)
  other_deductions   NUMERIC(15,2) NOT NULL DEFAULT 0,
  net_payable        NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Frozen-at-finalize snapshot: the heads + statutory flags + rates + the basis used + employer-side
  -- figures (EPS/EDLI/employer-ESI) for the payslip. WRITTEN at finalize; the SOLE post-finalize read
  -- source alongside the persisted money columns (D5.4 / D8.2 / L-IMMUT-1). May carry line overrides
  -- (other_earnings/extras/overtime/other_deductions/penalties) so a recompute does not wipe them (D4.5/D5.2).
  snapshot           JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (run_id, user_id)
);
CREATE INDEX IF NOT EXISTS ix_payroll_run_lines_run
  ON anvatrix.payroll_run_lines (tenant_id, run_id);

COMMIT;
