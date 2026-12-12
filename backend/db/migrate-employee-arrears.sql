-- ============================================================================
-- HRMS Phase 4 / Day 7 — Employee arrears (back-pay owed to an employee) (⚠ MONEY).
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING — AFTER migrate-employee-loans.sql (which creates
-- loan_recovery_applications, the shared idempotency ledger that fences arrears payouts by
-- (arrears_id, run_id)), and BEFORE the FnF settlement file (Day 8):
--     1) node db/run-sql.js migrate-employee-loans.sql
--     2) node db/run-sql.js migrate-employee-arrears.sql   (this file)
--     3) npm run migrate:rls   ← REQUIRED: employee_arrears is a NEW tenant-scoped table carrying
--                                COMPENSATION PII (back-pay owed) → appended to the db/rls.sql FOREACH.
--                                OMITTING IT = a SILENT CROSS-TENANT LEAK.
--   Registered in db/migrate-all.js `beforeRls` (immediately AFTER migrate-employee-loans.sql).
--
-- MODEL (hrms.md §5.8 item 17 / Day-plan Day 7 — LOCKED R-DECISIONS):
--   • employee_arrears — ONE row per arrears owed to an employee (a back-dated raise, a missed
--     allowance, a correction). The engine PAYS it through the run as a typed EARNING (arrears_paid),
--     distinct from the generic other_earnings override. `outstanding` is the running balance still
--     owed; it is debited (amount_paid bumped) ONLY at the run `pay` transition, in the same txn,
--     idempotently keyed by (arrears_id, run_id) in loan_recovery_applications. A DRAFT recompute
--     NEVER touches the balance — it only PROPOSES the arrears_paid amount on the line.
--
-- The payroll_run_lines.arrears_paid column + the (arrears_id, run_id) idempotency index ship in
-- migrate-employee-loans.sql (which runs first). This file is JUST the employee_arrears table.
--
-- Money: ALL money columns NUMERIC(15,2) rupees (ZERO float — Day-4 D4.7).
-- ============================================================================

BEGIN;

-- ── Employee arrears (back-pay owed) ────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.employee_arrears (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- SET NULL (not CASCADE): an offboarded employee must NOT erase an arrears-of-record.
  user_id       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,

  amount_created NUMERIC(15,2) NOT NULL,                  -- total arrears originally owed
  amount_paid    NUMERIC(15,2) NOT NULL DEFAULT 0,        -- running SUM paid out (bumped at `pay`)
  outstanding    NUMERIC(15,2) NOT NULL,                  -- running balance still owed (= created − paid)
  status         TEXT NOT NULL DEFAULT 'pending',         -- pending → paid (outstanding hits 0) | cancelled
  reason         TEXT,                                    -- free-text note (back-dated raise / missed HRA / …)
  effective_on   DATE,                                    -- the period the arrears relates to
  created_by     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT employee_arrears_status_chk  CHECK (status IN ('pending','paid','cancelled')),
  CONSTRAINT employee_arrears_created_chk CHECK (amount_created >= 0),
  CONSTRAINT employee_arrears_paid_chk    CHECK (amount_paid    >= 0),
  CONSTRAINT employee_arrears_out_chk     CHECK (outstanding    >= 0)
);
-- List a tenant's pending arrears for an employee (the recompute resolver reads these).
CREATE INDEX IF NOT EXISTS ix_employee_arrears_tenant_user
  ON anvatrix.employee_arrears (tenant_id, user_id) WHERE status = 'pending';

COMMIT;
