-- ============================================================================
-- HRMS Phase 4 / Day 7 — Employee loans/advances + recovery ledger (⚠ MONEY).
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — loans/arrears BEFORE FnF (Day 8):
--     1) node db/run-sql.js migrate-employee-loans.sql    (this file — loans + schedule + ledger
--                                                           + the payroll_run_lines money ALTER)
--     2) node db/run-sql.js migrate-employee-arrears.sql
--     3) npm run migrate:rls   ← REQUIRED: employee_loans + loan_recovery_schedule +
--                                loan_recovery_applications are NEW tenant-scoped tables carrying
--                                SENSITIVE COMPENSATION PII (one tenant's outstanding debts) →
--                                appended to the db/rls.sql FOREACH. OMITTING ANY = a SILENT
--                                CROSS-TENANT LEAK. If migrate:rls runs before they exist it aborts.
--   Registered in db/migrate-all.js `beforeRls` (after migrate-attendance-permissions.sql,
--   BEFORE migrate-employee-arrears.sql + the FnF settlement file).
--
-- MODEL (hrms.md §5.8 item 17 / Day-plan Day 7 / Risk R3 — LOCKED R-DECISIONS):
--   • employee_loans — ONE row per loan/advance granted to an employee. The engine recovers it in
--     installments through the monthly payroll run. `outstanding` is the running balance; it is
--     DEBITED ONLY at the payroll-run `pay` transition (the one irreversible hop), in the same txn,
--     idempotently keyed by (loan_id, run_id) via loan_recovery_applications. A DRAFT recompute
--     NEVER touches the ledger — it only PROPOSES a per-line recovery amount.
--   • loan_recovery_schedule — OPTIONAL child rows (a planned installment calendar). v1's engine
--     resolves recovery from the flat installment + outstanding; the schedule is the durable
--     "planned EMI per period" surface (future per-period overrides). Child of employee_loans.
--   • loan_recovery_applications — the IDEMPOTENCY LEDGER. ONE row per (loan_id, run_id): the amount
--     actually recovered for that loan by that run, written at `pay`. UNIQUE(loan_id, run_id) means a
--     re-finalize / overlapping-window run / a re-pay can NEVER double-recover. (arrears_id, run_id)
--     is the sibling fence for arrears payouts (see migrate-employee-arrears.sql); a single ledger
--     covers both with two partial-unique indexes so a loan row and an arrears row never collide.
--
-- FINALIZE-IMMUTABILITY (R3 / R-IMMUT): the engine writes the resolved recovery into
-- payroll_run_lines.loan_recovery / .arrears_paid (added below) at DRAFT recompute, so finalize
-- freezes them into the line + snapshot exactly like every other money column. Post-finalize reads
-- consume ONLY the frozen columns + snapshot — NEVER a live re-resolution. There is NO DB trigger;
-- immutability is application-gated (recompute structurally gated to draft), matching Phase 3.
--
-- Money: ALL money columns are NUMERIC(15,2) rupees (the repo convention; ZERO float — no IEEE-754
-- on money, Day-4 D4.7). Cap-at-net + roll-forward live in the engine, not the schema.
-- ============================================================================

BEGIN;

-- ── Employee loan / advance (one per granted loan) ──────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.employee_loans (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- SET NULL (not CASCADE): an offboarded employee must NOT erase a loan-of-record (FnF accelerates
  -- the balance, but the historical ledger stays). The recovery ledger keeps its own user-free rows.
  user_id       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,

  principal     NUMERIC(15,2) NOT NULL,                  -- amount originally disbursed
  installment   NUMERIC(15,2) NOT NULL DEFAULT 0,        -- the per-run EMI the engine proposes (cap-at-net)
  total_debit   NUMERIC(15,2) NOT NULL DEFAULT 0,        -- running SUM(applications.amount) actually recovered
  outstanding   NUMERIC(15,2) NOT NULL,                  -- running balance still to recover (debited at `pay`)
  status        TEXT NOT NULL DEFAULT 'active',          -- active → closed (outstanding hits 0) | cancelled
  reason        TEXT,                                    -- free-text note (advance / personal loan / …)
  disbursed_on  DATE,
  created_by    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT employee_loans_status_chk      CHECK (status IN ('active','closed','cancelled')),
  CONSTRAINT employee_loans_principal_chk   CHECK (principal   >= 0),
  CONSTRAINT employee_loans_installment_chk CHECK (installment >= 0),
  CONSTRAINT employee_loans_outstanding_chk CHECK (outstanding >= 0)   -- never negative (cap-at-net rolls forward)
);
-- List a tenant's active loans for an employee (the recompute resolver reads outstanding loans here).
CREATE INDEX IF NOT EXISTS ix_employee_loans_tenant_user
  ON anvatrix.employee_loans (tenant_id, user_id) WHERE status = 'active';

-- ── Loan recovery schedule (optional planned-EMI child) ─────────────────────────────────
-- A planned installment calendar (period → planned amount). v1's engine resolves recovery from the
-- flat installment; this is the durable surface for future per-period planned EMIs. CASCADE: the
-- schedule is owned by its loan.
CREATE TABLE IF NOT EXISTS anvatrix.loan_recovery_schedule (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  loan_id       UUID NOT NULL REFERENCES anvatrix.employee_loans(id) ON DELETE CASCADE,
  due_period    DATE NOT NULL,                           -- the payroll period (month) this installment is planned for
  planned_amount NUMERIC(15,2) NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT loan_recovery_schedule_amt_chk CHECK (planned_amount >= 0),
  UNIQUE (loan_id, due_period)
);
CREATE INDEX IF NOT EXISTS ix_loan_recovery_schedule_loan
  ON anvatrix.loan_recovery_schedule (tenant_id, loan_id);

-- ── Recovery applications ledger (THE idempotency fence) ─────────────────────────────────
-- ONE row per (loan_id, run_id) OR (arrears_id, run_id): the amount a given run ACTUALLY recovered /
-- paid for that loan / arrears, written ONLY at the `pay` transition in the run's txn. The two
-- partial-unique indexes below are the double-recovery guard (a re-finalize, an overlapping-window
-- run, or a re-pay cannot insert a second row for the same (entity, run) pair → ON CONFLICT DO
-- NOTHING). Exactly ONE of (loan_id, arrears_id) is set per row (CHECK).
CREATE TABLE IF NOT EXISTS anvatrix.loan_recovery_applications (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- The ledger row survives the loan/run being deleted only via tenant CASCADE; loan_id / run_id are
  -- SET NULL so a (rare) parent delete cannot erase the audit trail, but the idempotency indexes below
  -- only fence rows where the key column is NOT NULL (a NULLed-out historic row can never re-collide).
  loan_id       UUID REFERENCES anvatrix.employee_loans(id) ON DELETE SET NULL,
  -- arrears_id is a SOFT ref (no FK) — employee_arrears is created by the SIBLING migration that runs
  -- AFTER this one (loans → arrears run order). A hard FK here would couple the two files' DDL order;
  -- the (arrears_id, run_id) idempotency index below still fences arrears double-payouts correctly.
  arrears_id    UUID,
  run_id        UUID REFERENCES anvatrix.payroll_runs(id) ON DELETE SET NULL,
  user_id       UUID REFERENCES anvatrix.users(id)           ON DELETE SET NULL,
  amount        NUMERIC(15,2) NOT NULL DEFAULT 0,         -- recovered (loan) / paid (arrears) by this run
  applied_at    TIMESTAMPTZ NOT NULL DEFAULT now(),       -- the `pay` timestamp
  CONSTRAINT loan_recovery_applications_amt_chk CHECK (amount >= 0),
  -- EXACTLY one entity per row: a loan application OR an arrears application, never both / neither.
  CONSTRAINT loan_recovery_applications_one_entity_chk
    CHECK ((loan_id IS NOT NULL)::int + (arrears_id IS NOT NULL)::int = 1)
);
-- Idempotency: at most one applied row per (loan, run) and per (arrears, run). Partial so NULLed-out
-- historic rows (after a parent SET NULL) never participate.
CREATE UNIQUE INDEX IF NOT EXISTS uq_loan_recovery_applications_loan_run
  ON anvatrix.loan_recovery_applications (loan_id, run_id) WHERE loan_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_loan_recovery_applications_arrears_run
  ON anvatrix.loan_recovery_applications (arrears_id, run_id) WHERE arrears_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_loan_recovery_applications_run
  ON anvatrix.loan_recovery_applications (tenant_id, run_id);

-- ── payroll_run_lines: freeze the new recovery dimension ────────────────────────────────
-- A SEPARATE engine dimension, NOT folded into the owner-override other_deductions (R3 R-DECISION):
--   • loan_recovery — computed installment, folded into total_deductions, capped at net (roll-forward).
--   • arrears_paid  — typed earning, folded into gross_earnings.
-- WRITTEN at DRAFT recompute so finalize freezes them into the line + snapshot (FINALIZE-IMMUTABILITY).
-- Additive ALTER on the already-RLS payroll_run_lines table → no rls.sql change needed for these.
ALTER TABLE anvatrix.payroll_run_lines
  ADD COLUMN IF NOT EXISTS loan_recovery NUMERIC(15,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS arrears_paid  NUMERIC(15,2) NOT NULL DEFAULT 0;

COMMIT;
