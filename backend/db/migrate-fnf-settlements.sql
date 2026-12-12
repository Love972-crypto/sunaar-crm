-- ============================================================================
-- HRMS Phase 4 / Day 8 — Full-&-Final (FnF) settlements (⚠ MONEY · its own immutable artifact).
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — AFTER loans/arrears (Day 7), because FnF ACCELERATES the full
-- outstanding loan via the Day-7 ledger (loan_recovery_applications) at the `paid` transition:
--     1) node db/run-sql.js migrate-employee-loans.sql     (Day 7 — loans + the recovery ledger)
--     2) node db/run-sql.js migrate-employee-arrears.sql   (Day 7 — arrears)
--     3) node db/run-sql.js migrate-fnf-settlements.sql    (this file — Day 8)
--     4) npm run migrate:rls   ← REQUIRED: fnf_settlements is a NEW tenant-scoped table carrying the
--                                MOST-CONTESTED COMPENSATION PII (an exiting employee's full exit
--                                settlement) → appended to the db/rls.sql FOREACH. OMITTING IT = a
--                                SILENT CROSS-TENANT LEAK. If migrate:rls runs before it exists it aborts.
--   Registered in db/migrate-all.js `beforeRls` (immediately AFTER migrate-employee-arrears.sql).
--
-- MODEL (hrms.md §5.8 item 17 / Day-plan Day 8 / Risk R15 — LOCKED R-DECISIONS):
--   FnF is its OWN immutable draft → finalized → paid artifact (mirrors a payroll_run's lifecycle: the
--   document an exiting employee is most likely to contest, so it freezes exactly like a run). It nets
--   the SIX v1 components, each surfaced as an explicit labelled line in the frozen `dues`/`recoveries`:
--       + earned salary       (final pro-rated month, DOJ/last-working-day clip — from a final run line)
--       + leave encashment    (SUM(closing balance of is_encashable PAID leave types) × daily_wage)
--       + arrears             (pending employee_arrears outstanding)
--       − loan recovery       (FULL outstanding loan, ACCELERATED — debited via the Day-7 ledger at paid)
--       − notice recovery     (admin-entered shortfall recovery)              [INCLUDED in v1]
--       − statutory (EPF/ESI/PT) on the settlement                            [gratuity DEFERRED]
--   net_settled = (dues total) − (recoveries total). Frozen into dues/recoveries JSONB at FINALIZE;
--   post-finalize reads consume ONLY the frozen JSONB + net_settled — NEVER a live recompute (matches
--   the run's FINALIZE-IMMUTABILITY). `paid` is IRREVERSIBLE; the Day-7 loan ledger is debited there.
--
-- IMMUTABILITY: application-gated exactly like a payroll_run (NO DB trigger — out of scope, R-DECISION):
--   compute/recompute is structurally gated to status='draft'; finalize freezes the JSONB; pay is the
--   only irreversible hop. The shared loan_recovery_applications ledger keyed (loan_id, run_id) fences
--   the loan debit — FnF reuses a synthetic run-scope key so a re-pay can never double-accelerate.
--
-- Money: ALL money columns NUMERIC(15,2) rupees (ZERO float — Day-4 D4.7). The dues/recoveries JSONB
-- carry the per-line breakup (label + amount) the page renders; the scalar net_settled is the frozen total.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.fnf_settlements (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- SET NULL (not CASCADE): an offboarded employee's exit settlement is a record-of-account that must
  -- survive the user row being scrubbed (DPDP erasure) — the frozen JSONB keeps the figures.
  user_id           UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  -- The final payroll run line the earned-salary component was sourced from (a FROZEN, finalized line).
  -- SET NULL so deleting an old run never erases a settlement; the earned amount is already frozen in dues.
  source_run_id     UUID REFERENCES anvatrix.payroll_runs(id) ON DELETE SET NULL,

  last_working_day  DATE NOT NULL,                          -- the exit date (= users.date_of_leaving at compute)

  -- Frozen-at-finalize breakups. Each is a JSON array of { key, label, amount } lines the page renders
  -- verbatim. dues = positive components (earned salary, leave encashment, arrears); recoveries =
  -- the deductions (loan recovery, notice recovery, EPF, ESI, PT). Empty arrays in a fresh draft.
  dues              JSONB NOT NULL DEFAULT '[]'::jsonb,
  recoveries        JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- The per-loan apportioned shares the `paid` ledger debits (mirrors a run line's snapshot.recovery_applied):
  -- a JSON array of { loan_id, amount }. Frozen at finalize so paid accelerates EXACTLY the frozen amount.
  recovery_applied  JSONB NOT NULL DEFAULT '{}'::jsonb,

  net_settled       NUMERIC(15,2) NOT NULL DEFAULT 0,       -- dues total − recoveries total (frozen at finalize)
  status            TEXT NOT NULL DEFAULT 'draft',          -- draft → finalized → paid (paid IRREVERSIBLE)
  notice_recovery   NUMERIC(15,2) NOT NULL DEFAULT 0,       -- admin-entered notice-period shortfall recovery

  finalized_by      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  finalized_at      TIMESTAMPTZ,
  paid_by           UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  paid_at           TIMESTAMPTZ,
  created_by        UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),

  CONSTRAINT fnf_settlements_status_chk   CHECK (status IN ('draft','finalized','paid')),
  CONSTRAINT fnf_settlements_notice_chk   CHECK (notice_recovery >= 0)
);

-- One OPEN (draft/finalized) settlement per employee at a time — a second open FnF for the same user
-- is a clean 23505 → 409 (mirrors the payroll_runs "one open run per window" guard). A paid settlement
-- frees the slot (a corrected re-settlement is a fresh draft after the prior one is paid/cancelled).
CREATE UNIQUE INDEX IF NOT EXISTS uq_fnf_settlements_open_user
  ON anvatrix.fnf_settlements (tenant_id, user_id)
  WHERE status IN ('draft','finalized') AND user_id IS NOT NULL;

-- List a tenant's settlements (admin FnF surface) newest-first.
CREATE INDEX IF NOT EXISTS ix_fnf_settlements_tenant
  ON anvatrix.fnf_settlements (tenant_id, created_at DESC);

COMMIT;
