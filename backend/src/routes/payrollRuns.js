// ============================================================================
// Anvatrix AI CRM — Payroll RUN engine  (HRMS Phase 3 · Day 5 · §5.4/§5.9)
// ============================================================================
//   POST   /v1/payroll-runs               create a DRAFT run for a period × scope (admin-tier)
//   POST   /v1/payroll-runs/:id/recompute  (re)resolve in-scope employees + compute every line,
//                                           IDEMPOTENT while draft (delete+reinsert in one txn) (admin)
//   GET    /v1/payroll-runs                list runs (manager-tier)
//   GET    /v1/payroll-runs/:id            one run + its lines (manager-tier)
//   POST   /v1/payroll-runs/:id/finalize   draft → finalized + finalized_by/at + WRITE per-line snapshot (admin)
//   POST   /v1/payroll-runs/:id/definalize finalized → draft (409 already_paid if paid) (admin)
//   POST   /v1/payroll-runs/:id/pay        finalized → paid + paid_by/at (409 not_finalized otherwise) (admin)
//
// A payroll_run is ONE period × scope (branch_id NULL = whole-tenant ALL-BRANCH). The state machine
// is one-directional with one reversible hop: draft → finalized → paid; definalize undoes finalize
// but a PAID run is IRREVERSIBLE (409 already_paid). Recompute/edit on a finalized OR paid run → 409
// run_locked. READS = manager-tier; WRITES (create/recompute/finalize/definalize/pay) = admin-tier.
//
// LOCKED decisions (Day-plan D5.1–D5.4):
//   D5.1  Mid-month joiner/leaver → the per-employee divisor is clipped to [DOJ, last-working-day]
//         (done inside attendance.buildMusterSummary). SKIP-and-FLAG employees with no monthly_salary
//         or no resolvable group into a run-level `excluded[]` (surfaced in Day-6) — never a 0/NaN line.
//   D5.2  Line OVERRIDES are stored inside each line's snapshot.overrides and re-applied on EVERY
//         recompute (so an owner's one-off "+2000 to Ramesh" survives — Day-4 D4.5).
//   D5.3  penalties = SUM(attendance_records.late_fine_amount) for the window — the ONLY fine path.
//   D5.4  FINALIZE IMMUTABILITY: finalize writes a non-null snapshot per line; ALL post-finalize reads
//         (here + Day 7/8) consume ONLY the persisted line columns + snapshot, NEVER a live recompute.
//         Recompute is structurally gated to draft, so a finalized line is physically never recomputed.
//
// The compute itself is the PURE Day-4 services/payrollRun.computePayrollLine (the highest-risk money
// artifact, exhaustively unit-tested). This route only RESOLVES inputs (employees, group config, the
// split-aware muster days, OT/penalty sums, PT slabs) and PERSISTS the result. NO money math here.
//
// HARD DEP — Day 1 owns EVERY payroll DDL (migrate-payroll-runs.sql + the group/assignment tables),
// applied BY HAND by the owner. Until then every handler 503s `not_migrated` (the to_regclass gate);
// the integration suite self-skips. Concurrency = the Day-1 partial-unique indexes (no advisory locks,
// mirroring salaryStructures.js) — the second open run for a window is a clean 409.

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const crypto = require('node:crypto');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { computePayrollLine } = require('../services/payrollRun');
const { buildMusterSummary } = require('./attendance');
const { OT_GRACE_MIN } = require('../services/attendance');
const { round2 } = require('../services/statutory/money');
const { getLeaveFyStart } = require('../services/dateUtils');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/; // real month/day (the regex alone rejects 2026-13-40)
const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');
const RUN_MAX_SPAN_DAYS = 62; // mirrors the register cap (a payroll cycle is one calendar month ≤ 31d)

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// A REAL calendar date — the regex accepts a well-formed month/day; this refine rejects 2026-02-30
// (which ::date would 22008 → 500). Clean 400 instead.
const isoDate = z.string().regex(DATE_RE).refine((v) => {
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}, 'invalid_date');

// The two modules exposed by Process Payroll. Legacy NULL/blank values are the
// standard monthly module and are normalized in the list predicate below.
const PAYROLL_MODULES = [
  'Monthly Payroll',
  'Monthly Payroll (without Compliance)',
];

const createSchema = z
  .object({
    period_start: isoDate,
    period_end: isoDate,
    branch_id: z.string().uuid().nullable().optional(), // null/omitted = ALL-BRANCH (whole-tenant) run
    group_id: z.string().uuid().nullable().optional(),  // optional explicit group filter
    type: z.string().trim().max(60).nullable().optional(),
  })
  .strict();

const listSchema = z.object({
  status: z.enum(['draft', 'finalized', 'paid']).optional(),
  period_start_from: isoDate.optional(),
  period_start_to: isoDate.optional(),
  module: z.enum(PAYROLL_MODULES).optional(),
  group_scope: z.enum(['group_scoped', 'all_branches', 'branch']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
}).strict().superRefine((value, ctx) => {
  if (value.period_start_from && value.period_start_to
      && value.period_start_from > value.period_start_to) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['period_start_to'],
      message: 'period_start_to must not precede period_start_from',
    });
  }
});

const ADJUSTMENT_KINDS = [
  'incentive', 'other_earning', 'manual_fine', 'salary_deduction', 'other_deduction',
  'overtime_override', 'loan_recovery_override', 'arrears_override',
];
const adjustmentWriteSchema = z.object({
  adjustments: z.array(z.object({
    kind: z.enum(ADJUSTMENT_KINDS),
    amount: z.number().min(0).max(1e11),
    reason: z.string().trim().min(1).max(1000),
  }).strict()).max(ADJUSTMENT_KINDS.length),
}).strict().superRefine((v, ctx) => {
  const seen = new Set();
  v.adjustments.forEach((a, i) => {
    if (seen.has(a.kind)) {
      ctx.addIssue({ code: 'custom', path: ['adjustments', i, 'kind'], message: 'duplicate kind' });
    }
    seen.add(a.kind);
  });
});

const RUN_COLS = `id, tenant_id,
  to_char(period_start,'YYYY-MM-DD') AS period_start,
  to_char(period_end,'YYYY-MM-DD')   AS period_end,
  type, status, branch_id, group_id, totals,
  finalized_by, finalized_at, paid_by, paid_at, created_by, created_at, updated_at`;
// The line columns — the PERSISTED, frozen-at-finalize money + day breakdown. snapshot is the SOLE
// post-finalize read source alongside these columns (D5.4). NO live recompute on read, ever.
const LINE_COLS = `id, run_id, user_id,
  full_days, half_days, off_days, off_days_worked, paid_leave_days, unpaid_days, paid_days,
  daily_wage, gross_wages, earned_wages, arrears_paid, other_earnings, overtime, extras, gross_earnings,
  epf, esi, pt, tds, penalties, other_deductions, loan_recovery, net_payable, snapshot, created_at, updated_at`;

// True once Day-1's migration has been applied by hand. Probing payroll_runs is enough (run_lines
// ship in the same hand-run batch). Mirrors payrollGroups.js tablesReady — a relation check, nothing more.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.payroll_runs') AS t");
  return rows[0] && rows[0].t != null;
}

async function payrollV2TablesReady(db) {
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.employee_compensation_versions') AS compensation,
            to_regclass('anvatrix.payroll_run_adjustments') AS adjustments,
            to_regclass('anvatrix.payroll_run_adjustment_events') AS adjustment_events`
  );
  return {
    compensation: !!(rows[0] && rows[0].compensation),
    adjustments: !!(rows[0] && rows[0].adjustments),
    adjustmentEvents: !!(rows[0] && rows[0].adjustment_events),
  };
}

// True once Day-7's loan/arrears migrations have been applied. Probing employee_loans is enough
// (employee_arrears + loan_recovery_applications ship in the same hand-run batch). When FALSE the
// recovery dimension is simply skipped (loan_recovery/arrears_paid stay 0) so a pre-migration tenant
// runs exactly as Phase 3 — the column ALTER + tables are independent of the rest of the run flow.
async function loanTablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_loans') AS t");
  return rows[0] && rows[0].t != null;
}

async function fetchRun(db, tenantId, id, { forUpdate = false } = {}) {
  const { rows } = await db.query(
    `SELECT ${RUN_COLS} FROM anvatrix.payroll_runs
      WHERE tenant_id = $1 AND id = $2${forUpdate ? ' FOR UPDATE' : ''}`,
    [tenantId, id]
  );
  return rows[0] || null;
}
async function fetchLines(db, runId, { branchId = null } = {}) {
  const params = [runId];
  let branchClause = '';
  if (branchId != null) {
    params.push(branchId);
    // A manager opening an ALL-BRANCH run must see ONLY their own branch's
    // employee lines — never other branches' per-employee net pay (comp PII).
    branchClause =
      ` AND EXISTS (SELECT 1 FROM anvatrix.users u
                     WHERE u.id = anvatrix.payroll_run_lines.user_id
                       AND u.branch_id = $2)`;
  }
  const { rows } = await db.query(
    `SELECT ${LINE_COLS} FROM anvatrix.payroll_run_lines
      WHERE run_id = $1${branchClause} ORDER BY net_payable DESC, id ASC`,
    params
  );
  return rows;
}

// ── Scope resolver — mirrors attendance.resolveRegisterScope SHAPE so the run can NEVER read a
// branch the caller may not. manager is FORCE-scoped to their own branch (a crafted body
// branch_id is ignored; null-branch → 400). admin/super_admin: an explicit branch_id is validated
// in-tenant; omitting it = an ALL-BRANCH (whole-tenant) run. Returns { branchIds, branchId } where
// branchId is the run's stored scope (the single branch, or null for all-branch).
async function resolveRunScope(req, bodyBranchId) {
  const { tenantId, role, branchId: authBranchId } = req.auth;
  if (role === 'manager') {
    if (authBranchId == null) return { status: 400, error: 'no_branch_assigned' };
    return { branchIds: [authBranchId], branchId: authBranchId };
  }
  if (bodyBranchId) {
    const found = (await req.db.query(
      'SELECT id FROM anvatrix.branches WHERE id=$1 AND tenant_id=$2',
      [bodyBranchId, tenantId]
    )).rows[0];
    if (!found) return { status: 404, error: 'branch_not_found' };
    return { branchIds: [bodyBranchId], branchId: bodyBranchId };
  }
  // branch_id omitted → every in-scope branch (ALL-BRANCH run; stored branch_id = NULL).
  const all = (await req.db.query(
    'SELECT id FROM anvatrix.branches WHERE tenant_id=$1 ORDER BY name ASC',
    [tenantId]
  )).rows.map((r) => r.id);
  return { branchIds: all, branchId: null };
}

async function selectedGroupExists(db, tenantId, groupId) {
  if (!groupId) return true;
  const { rows } = await db.query(
    `SELECT 1 FROM anvatrix.payroll_groups
      WHERE tenant_id = $1 AND id = $2 AND is_active`,
    [tenantId, groupId]
  );
  return rows.length > 0;
}

// PT slabs for a state — the latest set effective on/before the RUN'S PERIOD END (not today):
// statutory rates apply by the WAGE PERIOD, so recomputing an old month after a slab revision must
// use the slab that was in force THAT month, never retro-tax it with the newer rates (and a period
// that predates every slab gets none → PT 0). Inlined here because statutory.js does NOT export
// loadPtSlabs and Day 5 owns ONLY payrollRuns/attendance/server. Cached per state_code within a
// single recompute (a run has ONE period, so the state-only cache key stays correct).
async function loadPtSlabs(db, stateCode, periodEnd) {
  const { rows } = await db.query(
    `SELECT state_code, gender, income_from, income_to, monthly_tax, special_month, special_month_tax
       FROM anvatrix.professional_tax_slabs
      WHERE state_code = $1
        AND effective_from = (
          SELECT max(effective_from) FROM anvatrix.professional_tax_slabs
           WHERE state_code = $1 AND effective_from <= $2::date
        )
      ORDER BY gender, income_from`,
    [stateCode, periodEnd]
  );
  return rows;
}

// ── D7 recovery resolver — the PROPOSED loan installment + arrears payout per employee ──────────────
// Resolves, per user, the loan_recovery and arrears_paid the DRAFT recompute should write into the
// line (so finalize freezes them). The amount is "outstanding − already-recovered-by-THIS-run" so the
// delete+reinsert recompute is idempotent: in draft the ledger has NO row for this run (the ledger is
// debited ONLY at `pay`), so already-recovered-by-this-run is 0 and the proposal is min(installment,
// outstanding). The engine then caps each installment at net + rolls the remainder forward (D7.4).
// NO writes here — the route persists the line; the ledger is touched only at `pay`.
// Returns { loanByUser: Map<user_id, {amount, loans:[{loan_id, amount}]}>, arrearsByUser: Map<...> }.
//
// QA-FIX (R3 overlapping-window double-recovery): the (loan_id, run_id) ledger fence only makes a
// SINGLE run idempotent across re-finalize/re-pay; it does NOT stop two DISTINCT runs whose periods
// OVERLAP from each proposing+freezing the full installment (the ledger is empty in draft for both).
// To honour the locked "an overlapping-window run can NEVER double-recover" invariant we ALSO subtract,
// per loan/arrears, the amount already FROZEN into OTHER OPEN runs' lines (status draft|finalized,
// excluding THIS run) whose [period_start,period_end] overlaps this run's window. So if run A (Jan 1-31)
// has frozen 2000 of a loan into its line, an overlapping run B (Jan 15-Feb 14) sees recoverable =
// outstanding − ledger(this run)=0 − other-open-frozen 2000, and proposes only the remainder. The
// FnF settlement (run_id NULL but a finalized-but-unpaid recovery_applied) is netted the same way so a
// regular run never re-proposes what an open FnF will accelerate.
async function resolveRecovery(db, tenantId, runId, branchIds, period) {
  const loanByUser = new Map();
  const arrearsByUser = new Map();
  const from = period && period.from;
  const to = period && period.to;

  // Per-loan: outstanding, what THIS run already recovered (0 in draft), AND what OTHER open runs +
  // open FnF settlements have already FROZEN against this same loan over an overlapping window. The
  // proposal nets ALL of these so two overlapping open runs can never each take the full installment.
  const { rows: loans } = await db.query(
    `SELECT el.id AS loan_id, el.user_id, el.installment, el.outstanding,
            COALESCE((SELECT SUM(lra.amount) FROM anvatrix.loan_recovery_applications lra
                       WHERE lra.loan_id = el.id AND lra.run_id = $3), 0) AS already_this_run,
            -- frozen by OTHER open runs (draft|finalized, not this run) whose window overlaps ours.
            COALESCE((
              SELECT SUM(lc.amt)
                FROM anvatrix.payroll_runs r2
                JOIN LATERAL (
                  SELECT COALESCE(SUM((j.elem->>'amount')::numeric), 0) AS amt
                    FROM anvatrix.payroll_run_lines rl2
                    CROSS JOIN LATERAL jsonb_array_elements(
                      COALESCE(rl2.snapshot->'recovery_applied'->'loans', '[]'::jsonb)) AS j(elem)
                   WHERE rl2.run_id = r2.id AND rl2.tenant_id = r2.tenant_id
                     AND j.elem->>'loan_id' = el.id::text
                ) lc ON TRUE
               WHERE r2.tenant_id = $1 AND r2.id <> $3
                 AND r2.status IN ('draft','finalized')
                 AND ($4::date IS NULL OR $5::date IS NULL
                      OR (r2.period_start <= $5::date AND r2.period_end >= $4::date))
            ), 0) AS frozen_other_runs,
            -- frozen by an OPEN (finalized-but-unpaid) FnF settlement that will accelerate this loan.
            COALESCE((
              SELECT SUM((j.elem->>'amount')::numeric)
                FROM anvatrix.fnf_settlements f
                CROSS JOIN LATERAL jsonb_array_elements(
                  COALESCE(f.recovery_applied->'loans', '[]'::jsonb)) AS j(elem)
               WHERE f.tenant_id = $1 AND f.status = 'finalized'
                 AND j.elem->>'loan_id' = el.id::text
            ), 0) AS frozen_open_fnf
       FROM anvatrix.employee_loans el
       JOIN anvatrix.users u ON u.id = el.user_id AND u.tenant_id = el.tenant_id
      WHERE el.tenant_id = $1 AND el.status = 'active' AND el.outstanding > 0
        AND u.branch_id = ANY($2::uuid[])
        -- QA-FIX (finding 2): a leaver's loan is accelerated by the FnF, NOT recovered by a regular run.
        AND u.date_of_leaving IS NULL
      ORDER BY el.user_id, el.created_at ASC`,
    [tenantId, branchIds, runId, from ?? null, to ?? null]
  );
  for (const l of loans) {
    const reserved = round2(Number(l.already_this_run) + Number(l.frozen_other_runs) + Number(l.frozen_open_fnf));
    const recoverable = round2(Number(l.outstanding) - reserved);
    if (recoverable <= 0) continue;
    // installment 0 (or > outstanding) ⇒ recover the full remaining balance up to the installment cap.
    const inst = Number(l.installment) > 0 ? Number(l.installment) : recoverable;
    const amount = round2(Math.min(inst, recoverable));
    if (amount <= 0) continue;
    const cur = loanByUser.get(l.user_id) || { amount: 0, loans: [] };
    cur.amount = round2(cur.amount + amount);
    cur.loans.push({ loan_id: l.loan_id, amount });
    loanByUser.set(l.user_id, cur);
  }

  // Pending arrears: outstanding − this-run-ledger − OTHER-open-run frozen (overlapping) − open FnF.
  const { rows: arrears } = await db.query(
    `SELECT ea.id AS arrears_id, ea.user_id, ea.outstanding,
            COALESCE((SELECT SUM(lra.amount) FROM anvatrix.loan_recovery_applications lra
                       WHERE lra.arrears_id = ea.id AND lra.run_id = $3), 0) AS already_this_run,
            COALESCE((
              SELECT SUM(ac.amt)
                FROM anvatrix.payroll_runs r2
                JOIN LATERAL (
                  SELECT COALESCE(SUM((j.elem->>'amount')::numeric), 0) AS amt
                    FROM anvatrix.payroll_run_lines rl2
                    CROSS JOIN LATERAL jsonb_array_elements(
                      COALESCE(rl2.snapshot->'recovery_applied'->'arrears', '[]'::jsonb)) AS j(elem)
                   WHERE rl2.run_id = r2.id AND rl2.tenant_id = r2.tenant_id
                     AND j.elem->>'arrears_id' = ea.id::text
                ) ac ON TRUE
               WHERE r2.tenant_id = $1 AND r2.id <> $3
                 AND r2.status IN ('draft','finalized')
                 AND ($4::date IS NULL OR $5::date IS NULL
                      OR (r2.period_start <= $5::date AND r2.period_end >= $4::date))
            ), 0) AS frozen_other_runs
       FROM anvatrix.employee_arrears ea
       JOIN anvatrix.users u ON u.id = ea.user_id AND u.tenant_id = ea.tenant_id
      WHERE ea.tenant_id = $1 AND ea.status = 'pending' AND ea.outstanding > 0
        AND u.branch_id = ANY($2::uuid[])
        -- QA-FIX (finding 2): a leaver's arrears is paid via the FnF dues, NOT a regular run.
        AND u.date_of_leaving IS NULL
      ORDER BY ea.user_id, ea.created_at ASC`,
    [tenantId, branchIds, runId, from ?? null, to ?? null]
  );
  for (const a of arrears) {
    const reserved = round2(Number(a.already_this_run) + Number(a.frozen_other_runs));
    const payable = round2(Number(a.outstanding) - reserved);
    if (payable <= 0) continue;
    const cur = arrearsByUser.get(a.user_id) || { amount: 0, arrears: [] };
    cur.amount = round2(cur.amount + payable);
    cur.arrears.push({ arrears_id: a.arrears_id, amount: payable });
    arrearsByUser.set(a.user_id, cur);
  }

  return { loanByUser, arrearsByUser };
}

// ── D7 ledger debit — runs ONCE at the `pay` transition, in the run's txn ────────────────────────────
// Reads each finalized line's FROZEN snapshot.recovery_applied (the per-loan / per-arrears apportioned
// shares of the frozen line amount), then for each source: INSERT the (loan/arrears, run) ledger row
// ON CONFLICT DO NOTHING; ONLY if that INSERT actually created the row do we debit the source. The
// UNIQUE(loan_id, run_id) / UNIQUE(arrears_id, run_id) constraints + ON CONFLICT make this idempotent —
// a re-pay or an overlapping-window run cannot insert a second row, so the debit happens exactly once
// per (source, run). Definalize-before-pay never reaches here (the ledger is untouched until pay).
async function applyRecoveryLedger(db, tenantId, runId) {
  const { rows } = await db.query(
    'SELECT user_id, snapshot FROM anvatrix.payroll_run_lines WHERE run_id = $1 AND tenant_id = $2',
    [runId, tenantId]
  );
  for (const r of rows) {
    const applied = (r.snapshot && r.snapshot.recovery_applied) || {};
    for (const ln of applied.loans || []) {
      if (!ln.loan_id || !(Number(ln.amount) > 0)) continue;
      // QA-FIX (D206 — the mirror of fnf.js accelerateLoans, which got this clamp first): the
      // frozen amount was captured at THIS run's finalize, but a DIFFERENT payer — an FnF
      // acceleration, whose ledger rows carry run_id=NULL so the (loan_id, run_id) fence can't
      // see them — may have recovered the loan since. CLAMP the debit to the LIVE outstanding
      // read FOR UPDATE inside this txn, so total_debit can never exceed principal and the
      // employee can never be double-deducted across the two payment artifacts.
      const live = (await db.query(
        `SELECT outstanding FROM anvatrix.employee_loans
          WHERE tenant_id = $1 AND id = $2 FOR UPDATE`,
        [tenantId, ln.loan_id]
      )).rows[0];
      if (!live) continue; // loan vanished (cancelled/deleted) — nothing to debit
      const amount = round2(Math.min(Number(ln.amount), Number(live.outstanding) || 0));
      if (!(amount > 0)) continue; // already fully recovered elsewhere (e.g. an FnF)
      // Idempotent claim: insert the ledger row; only a fresh insert (rowCount=1) debits the loan.
      const ins = await db.query(
        `INSERT INTO anvatrix.loan_recovery_applications (tenant_id, loan_id, run_id, user_id, amount)
           VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (loan_id, run_id) WHERE loan_id IS NOT NULL DO NOTHING
           RETURNING id`,
        [tenantId, ln.loan_id, runId, r.user_id, amount]
      );
      if (ins.rowCount === 0) continue; // already applied for this (loan, run) → never double-debit
      await db.query(
        `UPDATE anvatrix.employee_loans
            SET total_debit = total_debit + $3,
                outstanding = GREATEST(0, outstanding - $3),
                status = CASE WHEN GREATEST(0, outstanding - $3) = 0 THEN 'closed' ELSE status END,
                updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [tenantId, ln.loan_id, amount]
      );
    }
    for (const ar of applied.arrears || []) {
      if (!ar.arrears_id || !(Number(ar.amount) > 0)) continue;
      // Same D206 clamp as the loan branch: an FnF settlement may have paid this arrears
      // already (its ledger rows carry run_id=NULL) — never pay the same back-pay twice.
      const liveArr = (await db.query(
        `SELECT outstanding FROM anvatrix.employee_arrears
          WHERE tenant_id = $1 AND id = $2 FOR UPDATE`,
        [tenantId, ar.arrears_id]
      )).rows[0];
      if (!liveArr) continue;
      const arAmount = round2(Math.min(Number(ar.amount), Number(liveArr.outstanding) || 0));
      if (!(arAmount > 0)) continue;
      const ins = await db.query(
        `INSERT INTO anvatrix.loan_recovery_applications (tenant_id, arrears_id, run_id, user_id, amount)
           VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (arrears_id, run_id) WHERE arrears_id IS NOT NULL DO NOTHING
           RETURNING id`,
        [tenantId, ar.arrears_id, runId, r.user_id, arAmount]
      );
      if (ins.rowCount === 0) continue;
      await db.query(
        `UPDATE anvatrix.employee_arrears
            SET amount_paid = amount_paid + $3,
                outstanding = GREATEST(0, outstanding - $3),
                status = CASE WHEN GREATEST(0, outstanding - $3) = 0 THEN 'paid' ELSE status END,
                updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [tenantId, ar.arrears_id, arAmount]
      );
    }
  }
}

// ── D9 — tenant HR policy (OT toggle/threshold + comp-off toggle) ─────────────────────────────────
// The OT/comp-off TOGGLES + the OT minute THRESHOLD are tenant-wide JSON (Build-1 settings.js owns
// them in tenants.settings); the OT MONEY MODEL is per-group (payroll_groups.rules). Read once per
// recompute. overtime_threshold_min === null means "use the engine default" (OT_GRACE_MIN=30).
async function loadHrPolicy(db, tenantId) {
  const r = await db.query(
    `SELECT (settings->>'overtime_enabled')::boolean      AS overtime_enabled,
            (settings->>'overtime_threshold_min')::int    AS overtime_threshold_min,
            (settings->>'compoff_enabled')::boolean       AS compoff_enabled
       FROM anvatrix.tenants WHERE id = $1`,
    [tenantId]
  );
  const row = r.rows[0] || {};
  return {
    // Baselines mirror settings.js boolWithDefault(..., false): both toggles default OFF.
    overtime_enabled: row.overtime_enabled === true,
    compoff_enabled: row.compoff_enabled === true,
    // null/absent → fall back to the punch-out grace constant so a never-configured tenant re-derives
    // exactly what was stamped at punch-out (no drift).
    overtime_threshold_min: Number.isFinite(row.overtime_threshold_min)
      ? row.overtime_threshold_min : OT_GRACE_MIN,
  };
}

// ── D9.1/R5 — RE-DERIVE OT minutes at RUN time from raw punches + the tenant threshold ────────────
// R5: the per-row overtime_minutes were stamped with the hard OT_GRACE_MIN=30 at punch-out, so a
// tenant threshold change only affects FUTURE punches — one month would blend 30-min and 60-min OT.
// Fix (locked): re-derive minutes from raw punch_in_at/punch_out_at + the SAME shift_end anchor the
// punch-out handler uses (GREATEST(punch_in, shift_end) so a late punch-in can't fabricate OT), minus
// the tenant threshold — consistent for the whole month. We ALSO split the minutes into weekday vs
// weekend+holiday (a record whose DOW is a shift weekly-off OR whose date is a holiday) so the
// hourly_from_salary model can apply 1.5×/2.0×. Mirrors how penalties re-derive (single source).
// Returns Map<user_id, { weekday, weekend, total }>. Closed rows only (punch_out_at present).
async function rederiveOvertime(db, tenantId, branchIds, from, to, thresholdMin) {
  const { rows } = await db.query(
    `WITH emp AS (
       SELECT u.id AS user_id, u.branch_id,
              COALESCE(s.weekly_off_days, ARRAY[]::int[]) AS weekly_off,
              s.start_time, s.end_time,
              COALESCE(b.timezone, 'Asia/Kolkata') AS tz
         FROM anvatrix.users u
         LEFT JOIN anvatrix.shifts   s ON s.id = u.shift_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
        WHERE u.tenant_id = $1
          AND (u.is_active OR u.date_of_leaving BETWEEN $3::date AND $4::date)
          AND u.role <> 'super_admin'
          AND u.branch_id = ANY($2::uuid[])
     ),
     ot AS (
       SELECT ar.user_id, ar.attendance_date,
              -- OT minutes for THIS record: time worked past (shift_end + threshold), anchored on
              -- GREATEST(punch_in, shift_end). Shift gone (no times) → 0. Matches the punch-out SQL.
              CASE WHEN emp.start_time IS NOT NULL AND emp.end_time IS NOT NULL
                        AND ar.punch_in_at IS NOT NULL AND ar.punch_out_at IS NOT NULL
                   THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (ar.punch_out_at -
                          GREATEST(ar.punch_in_at,
                            ((CASE WHEN emp.end_time <= emp.start_time
                                   THEN ar.attendance_date + 1 ELSE ar.attendance_date END
                              + emp.end_time) AT TIME ZONE emp.tz))
                        ))/60)::int - $5)
                   ELSE 0 END AS ot_min,
              -- weekend+holiday day if the DOW is a shift weekly-off OR a tenant/branch holiday.
              (EXTRACT(DOW FROM ar.attendance_date)::int = ANY(emp.weekly_off)
               OR EXISTS (SELECT 1 FROM anvatrix.holidays h
                           WHERE h.tenant_id = $1 AND h.date = ar.attendance_date
                             AND (h.branch_id IS NULL
                                  OR (emp.branch_id IS NOT NULL AND h.branch_id = emp.branch_id)))
              ) AS is_weekend_or_holiday
         FROM anvatrix.attendance_records ar
         JOIN emp ON emp.user_id = ar.user_id
        WHERE ar.tenant_id = $1 AND ar.attendance_date BETWEEN $3::date AND $4::date
          -- An ABSENT or MISSING-PUNCH-OUT day earns NO overtime (both are unpaid, untrusted days).
          -- A missing_punch_out row keeps punch_out_at NULL (the honest close never fabricates an
          -- out-time), so the raw-punch OT formula above already yields 0 for it; this guard also
          -- excludes it explicitly for clarity/consistency.
          AND ar.status NOT IN ('absent','missing_punch_out')
     )
     SELECT user_id,
            COALESCE(SUM(ot_min) FILTER (WHERE NOT is_weekend_or_holiday), 0)::int AS weekday_min,
            COALESCE(SUM(ot_min) FILTER (WHERE is_weekend_or_holiday), 0)::int      AS weekend_min
       FROM ot
      GROUP BY user_id`,
    [tenantId, branchIds, from, to, Math.max(0, Number(thresholdMin) || 0)]
  );
  const byUser = new Map();
  for (const r of rows) {
    const weekday = Number(r.weekday_min) || 0;
    const weekend = Number(r.weekend_min) || 0;
    byUser.set(r.user_id, { weekday, weekend, total: weekday + weekend });
  }
  return byUser;
}

// ── D9.3 — comp-off credit at the `pay` transition (mirrors applyRecoveryLedger) ─────────────────
// When compoff_enabled, the engine paid 0 off-day cash and froze the credited-day count into each
// line's snapshot.compoff_days_credited (the XOR is enforced in the engine — never both). Here, at the
// guarded `pay` flip (one-directional + IRREVERSIBLE — a paid run can never be re-paid), we credit each
// employee's COMP_OFF leave balance by that frozen count, FY-scoped via getLeaveFyStart. Idempotency:
// the finalized→paid status flip is won by exactly one txn and `pay` rejects an already-paid run (409),
// so this runs once per run; the credit reads ONLY the frozen snapshot (never a live recompute). A
// A credit is allowed only for an employee with a COMP_OFF assignment covering the wage period.
// Missing assignment migration/type/balance readiness blocks recompute/pay with a named error;
// unassigned employees are never credited globally.
function payrollGateError(code, status, details = {}) {
  const error = new Error(code);
  error.code = code;
  error.status = status;
  Object.assign(error, details);
  return error;
}

function payrollGateBody(error) {
  const body = { error: error.code || error.message };
  if (error.userId) body.user_id = error.userId;
  if (error.employeeName) body.employee_name = error.employeeName;
  if (Array.isArray(error.userIds)) body.user_ids = error.userIds;
  return body;
}

function isCanonicalCompoffType(type) {
  return !!type
    && type.is_active === true
    && type.is_paid === true
    && Number(type.default_annual_quota) === 0
    && Number(type.default_entitlement_amount) === 1
    && type.is_flexible_off === false
    && type.accrual_pattern === 'on_earn'
    && type.accrual_every_n_present_days == null
    && type.encashable_on_exit === false
    && type.is_encashable === false
    && type.is_compoff === true;
}

function isCanonicalCompoffAssignment(assignment) {
  return !!assignment
    && Number(assignment.entitlement_amount) === 1
    && assignment.accrual_pattern === 'on_earn'
    && assignment.accrual_every_n_present_days == null
    && assignment.is_flexible_off === false;
}

async function loadCompoffEligibility(db, tenantId, userIds, from, to) {
  const relation = (await db.query(
    `SELECT to_regclass('anvatrix.leave_types') AS leave_types,
             to_regclass('anvatrix.employee_leave_assignments') AS assignments,
             to_regclass('anvatrix.leave_balances') AS balances,
             (SELECT count(*)::int = 8
                FROM information_schema.columns
               WHERE table_schema='anvatrix' AND table_name='leave_types'
                 AND column_name IN (
                   'is_active', 'default_annual_quota', 'default_entitlement_amount',
                   'is_flexible_off', 'accrual_every_n_present_days', 'encashable_on_exit',
                   'is_encashable', 'is_compoff'
                 )) AS type_policy_ready,
             (SELECT count(*)::int = 5
                FROM information_schema.columns
               WHERE table_schema='anvatrix' AND table_name='employee_leave_assignments'
                 AND column_name IN (
                   'cancelled_at', 'entitlement_amount', 'accrual_pattern',
                   'accrual_every_n_present_days', 'is_flexible_off'
                 )) AS assignment_policy_ready`
  )).rows[0];
  const empty = {
    balancesReady: !!relation.balances,
    typeId: null,
    eligibleUserIds: new Set(),
    invalidUserIds: new Set(),
    invalidType: false,
  };
  if (!relation.leave_types || relation.type_policy_ready !== true) {
    return {
      ...empty,
      ready: false,
      notReadyError: 'compoff_leave_policy_not_migrated',
    };
  }
  if (!relation.assignments || relation.assignment_policy_ready !== true) {
    return {
      ...empty,
      ready: false,
      notReadyError: 'compoff_assignments_not_migrated',
    };
  }
  const type = (await db.query(
    `SELECT id, is_active, is_paid, default_annual_quota, default_entitlement_amount,
            is_flexible_off, accrual_pattern, accrual_every_n_present_days,
            encashable_on_exit, is_encashable, is_compoff
       FROM anvatrix.leave_types
      WHERE tenant_id = $1 AND key = 'COMP_OFF' AND is_active
      LIMIT 1`,
    [tenantId]
  )).rows[0] || null;
  if (!type) {
    return {
      ...empty,
      ready: true,
    };
  }
  if (!isCanonicalCompoffType(type)) {
    return {
      ...empty,
      ready: true,
      typeId: type.id,
      invalidType: true,
    };
  }
  if (userIds.length === 0) return { ...empty, ready: true, typeId: type.id };

  // The assignment must cover the whole wage period because the frozen credit
  // count is period-level rather than date-level.
  const { rows } = await db.query(
    `SELECT DISTINCT user_id, entitlement_amount, accrual_pattern,
                     accrual_every_n_present_days, is_flexible_off
       FROM anvatrix.employee_leave_assignments
      WHERE tenant_id = $1 AND leave_type_id = $2
        AND user_id = ANY($3::uuid[])
        AND cancelled_at IS NULL
        AND effective_from <= $4::date
        AND (effective_to IS NULL OR effective_to >= $5::date)`,
    [tenantId, type.id, userIds, from, to]
  );
  const invalidUserIds = new Set(
    rows.filter((row) => !isCanonicalCompoffAssignment(row)).map((row) => row.user_id)
  );
  return {
    ready: true,
    balancesReady: !!relation.balances,
    typeId: type.id,
    invalidType: false,
    invalidUserIds,
    eligibleUserIds: new Set(
      rows.filter((row) => isCanonicalCompoffAssignment(row)).map((row) => row.user_id)
    ),
  };
}

// Validate all frozen credits before the irreversible status flip. A clean 409
// therefore cannot commit a paid status or a partial leave balance.
async function prepareCompoffCredits(db, tenantId, run) {
  const { rows } = await db.query(
    'SELECT user_id, snapshot FROM anvatrix.payroll_run_lines WHERE run_id = $1 AND tenant_id = $2',
    [run.id, tenantId]
  );
  const credits = rows
    .filter((row) => row.user_id)
    .map((row) => ({
      user_id: row.user_id,
      days: Number(row.snapshot && row.snapshot.compoff_days_credited) || 0,
    }))
    .filter((row) => row.days > 0);
  if (credits.length === 0) return { credits: [], typeId: null, fyStart: null };

  const eligibility = await loadCompoffEligibility(
    db, tenantId, credits.map((row) => row.user_id), run.period_start, run.period_end
  );
  if (!eligibility.ready) {
    throw payrollGateError(eligibility.notReadyError, 409);
  }
  if (!eligibility.balancesReady) {
    throw payrollGateError('compoff_leave_balance_not_migrated', 409);
  }
  if (eligibility.invalidType) {
    throw payrollGateError('compoff_leave_type_invalid', 409);
  }
  if (!eligibility.typeId) {
    throw payrollGateError('compoff_leave_type_unavailable', 409);
  }
  if (eligibility.invalidUserIds.size > 0) {
    throw payrollGateError('compoff_assignment_invalid', 409, {
      userIds: [...eligibility.invalidUserIds],
    });
  }
  const missing = credits
    .filter((row) => !eligibility.eligibleUserIds.has(row.user_id))
    .map((row) => row.user_id);
  if (missing.length > 0) {
    throw payrollGateError('compoff_assignment_required', 409, { userIds: missing });
  }

  const tset = (await db.query(
    'SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId]
  )).rows[0];
  return {
    credits,
    typeId: eligibility.typeId,
    fyStart: getLeaveFyStart(run.period_start, (tset && tset.settings) || {}),
  };
}

async function applyCompoffCredits(db, tenantId, plan) {
  let credited = 0;
  for (const row of plan.credits) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `INSERT INTO anvatrix.leave_balances (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
         VALUES ($1, $2, $3, $4::date, $5)
       ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
       DO UPDATE SET accrued = anvatrix.leave_balances.accrued + EXCLUDED.accrued, updated_at = now()`,
      [tenantId, row.user_id, plan.typeId, plan.fyStart, row.days]
    );
    credited += row.days;
  }
  return credited;
}

// Map the stored payroll_groups.config JSONB (nested statutory{} / rules{} + gross_wages_heads[]) to
// the FLAT groupConfig shape Day-4 computePayrollLine expects. The config shape is the Day-2
// payrollGroups.js validator's; the engine's field names differ (pf_enabled vs statutory.pf_enabled,
// off_day_comp_multiplier vs rules.off_day_multiplier, apply_pf_ceiling vs statutory.pf_apply_wage_ceiling).
// D9: OT enablement remains tenant-wide. The explicit per-group off-day actions
// are authoritative; hrPolicy.compoff_enabled is retained only as the legacy
// fallback when an older group has no off_day_action.
function toEngineGroupConfig(cfg, hrPolicy = {}) {
  const c = cfg || {};
  const st = c.statutory || {};
  const rl = c.rules || {};
  return {
    gross_wages_heads: Array.isArray(c.gross_wages_heads) ? c.gross_wages_heads : [],
    other_deduction_heads: Array.isArray(c.other_deduction_heads) ? c.other_deduction_heads : [],
    daily_wage_basis: rl.daily_wage_basis || 'calendar_days',
    fixed_divisor: rl.fixed_divisor,
    flex_off_entitlement_days: rl.flex_off_entitlement_days,
    unused_flex_off_action: rl.unused_flex_off_action,
    unused_flex_off_multiplier: rl.unused_flex_off_multiplier,
    off_day_action: rl.off_day_action,
    off_day_comp_multiplier: rl.off_day_multiplier,
    pf_enabled: st.pf_enabled,
    esi_enabled: st.esi_enabled,
    pt_enabled: st.pt_enabled,
    tds_enabled: st.tds_enabled,
    apply_pf_ceiling: st.pf_apply_wage_ceiling,
    // D9 — per-group OT money model (engine supplies defaults when unset).
    overtime_model: rl.overtime_model,
    overtime_rate: rl.overtime_rate,
    overtime_multiplier: rl.overtime_multiplier,
    overtime_weekend_multiplier: rl.overtime_weekend_multiplier,
    // D9 — tenant-wide toggles (the engine zeros the payout path / enforces the comp-off XOR).
    overtime_enabled: hrPolicy.overtime_enabled === true,
    compoff_enabled: hrPolicy.compoff_enabled === true,
  };
}

function isCompleteCalendarMonth(from, to) {
  if (!DATE_RE.test(from) || !DATE_RE.test(to) || from.slice(0, 7) !== to.slice(0, 7)) return false;
  if (!from.endsWith('-01')) return false;
  const y = Number(from.slice(0, 4));
  const m = Number(from.slice(5, 7));
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate();
  return Number(to.slice(8, 10)) === last;
}

async function loadCompensationByUser(db, tenantId, userIds, from, to, ready) {
  const map = new Map();
  if (!ready || userIds.length === 0) return map;
  const { rows } = await db.query(
    `SELECT id, user_id, version,
            to_char(effective_from,'YYYY-MM-DD') AS effective_from,
            to_char(effective_to,'YYYY-MM-DD') AS effective_to,
            pay_basis, rate_amount, payroll_group_id, reason, source
       FROM anvatrix.employee_compensation_versions
      WHERE tenant_id = $1 AND user_id = ANY($2::uuid[])
        AND effective_from <= $4::date
        AND (effective_to IS NULL OR effective_to >= $3::date)
      ORDER BY user_id, effective_from ASC`,
    [tenantId, userIds, from, to]
  );
  for (const row of rows) {
    const arr = map.get(row.user_id) || [];
    arr.push(row);
    map.set(row.user_id, arr);
  }
  return map;
}

async function loadAdjustmentsByUser(db, tenantId, runId, ready, eventsReady = false) {
  const map = new Map();
  if (!ready || !runId) return map;
  const { rows } = await db.query(
    `SELECT id, user_id, kind, amount, reason, created_by, updated_by, created_at, updated_at
       FROM anvatrix.payroll_run_adjustments
      WHERE tenant_id = $1 AND run_id = $2
      ORDER BY user_id, kind`,
    [tenantId, runId]
  );
  for (const row of rows) {
    const cur = map.get(row.user_id) || { values: {}, rows: [], events: [] };
    cur.values[row.kind] = Number(row.amount) || 0;
    cur.rows.push(row);
    map.set(row.user_id, cur);
  }
  if (eventsReady) {
    const { rows: events } = await db.query(
      `SELECT id, user_id, kind, action, old_amount, old_reason,
              new_amount, new_reason, actor_id, created_at
         FROM anvatrix.payroll_run_adjustment_events
        WHERE tenant_id=$1 AND run_id=$2
        ORDER BY user_id, created_at, id`,
      [tenantId, runId]
    );
    for (const event of events) {
      const cur = map.get(event.user_id) || { values: {}, rows: [], events: [] };
      cur.events.push(event);
      map.set(event.user_id, cur);
    }
  }
  return map;
}

// Leave-assignment migration is independently owner-run. The table plus its
// soft-cancel column are required before flexible-off eligibility is ready;
// Payroll V2 never falls back to a Payroll Group entitlement.
async function loadFlexibleOffsByUser(db, tenantId, userIds, from, to) {
  const out = new Map();
  if (userIds.length === 0) return out;
  const capability = (await db.query(
    `SELECT to_regclass('anvatrix.employee_leave_assignments') AS t,
            EXISTS (
              SELECT 1 FROM information_schema.columns
               WHERE table_schema='anvatrix'
                 AND table_name='employee_leave_assignments'
                 AND column_name='cancelled_at'
            ) AS supports_cancel`
  )).rows[0] || {};
  const ready = capability.t != null && capability.supports_cancel === true;
  out.assignmentsReady = ready;
  if (!ready) return out;

  const { rows: assignments } = await db.query(
    `SELECT user_id, leave_type_id,
            to_char(effective_from,'YYYY-MM-DD') AS effective_from,
            to_char(effective_to,'YYYY-MM-DD') AS effective_to,
            entitlement_amount
       FROM anvatrix.employee_leave_assignments
      WHERE tenant_id = $1 AND user_id = ANY($2::uuid[])
        AND cancelled_at IS NULL
        AND is_flexible_off
        AND effective_from <= $4::date
        AND (effective_to IS NULL OR effective_to >= $3::date)
      ORDER BY user_id, leave_type_id, effective_from`,
    [tenantId, userIds, from, to]
  );
  for (const row of assignments) {
    const cur = out.get(row.user_id) || { assignments: [], taken: 0, assigned: true };
    cur.assignments.push({
      leave_type_id: row.leave_type_id,
      effective_from: row.effective_from,
      effective_to: row.effective_to,
      entitlement_amount: Number(row.entitlement_amount) || 0,
    });
    cur.assigned = true;
    out.set(row.user_id, cur);
  }

  // Taken days are a leave-type fact, not an assignment-query side effect.
  // Load them for every employee so group-fallback users never treat unrelated
  // paid sick/casual leave as flexible leave.
  const { rows: taken } = await db.query(
    `SELECT lr.user_id,
            SUM(LEAST(lr.total_days,
                  (LEAST(lr.to_date,$4::date) - GREATEST(lr.from_date,$3::date) + 1)::numeric)) AS taken
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.leave_types lt
         ON lt.id = lr.leave_type_id AND lt.tenant_id = lr.tenant_id
      WHERE lr.tenant_id = $1 AND lr.user_id = ANY($2::uuid[])
        AND lr.status = 'approved' AND lt.is_flexible_off
        AND lr.from_date <= $4::date AND lr.to_date >= $3::date
      GROUP BY lr.user_id`,
    [tenantId, userIds, from, to]
  );
  for (const row of taken) {
    const cur = out.get(row.user_id);
    if (cur) cur.taken = Number(row.taken) || 0;
    else out.set(row.user_id, {
      assignments: [], taken: Number(row.taken) || 0, assigned: false,
    });
  }
  return out;
}

function isoDays(from, to) {
  if (!from || !to || from > to) return [];
  const out = [];
  let cur = Date.parse(`${from}T00:00:00Z`);
  const end = Date.parse(`${to}T00:00:00Z`);
  while (cur <= end) {
    out.push(new Date(cur).toISOString().slice(0, 10));
    cur += 86400000;
  }
  return out;
}

function calendarMonthDays(day) {
  return new Date(Date.UTC(Number(day.slice(0, 4)), Number(day.slice(5, 7)), 0)).getUTCDate();
}

function assignmentCovers(row, day) {
  return row.effective_from <= day && (!row.effective_to || row.effective_to >= day);
}

// A monthly flexible-off entitlement is a monthly rate, not a run-level lump.
// Price it day-by-day using that calendar month's length so Jul-01..15 receives
// 15/31 of the monthly grant and a Jul+Aug run receives both months. For the
// full policy denominator, extend an employee's boundary assignment outside
// DOJ/DOL; the active entitlement itself is never extended.
function resolveFlexibleEntitlement({ assignedFlex, fallbackMonthly, runFrom, runTo, activeFrom, activeTo }) {
  const runDays = isoDays(runFrom, runTo);
  const isActiveDay = (day) => activeFrom && activeTo
    && activeFrom <= activeTo && day >= activeFrom && day <= activeTo;

  if (!assignedFlex || !assignedFlex.assigned || !assignedFlex.assignments.length) {
    const monthly = Math.max(0, Number(fallbackMonthly) || 0);
    const full = runDays.reduce((sum, day) => sum + monthly / calendarMonthDays(day), 0);
    const active = runDays.reduce((sum, day) => (
      sum + (isActiveDay(day) ? monthly / calendarMonthDays(day) : 0)
    ), 0);
    return {
      full: Number(full.toFixed(6)),
      active: Number(active.toFixed(6)),
      source: monthly > 0 ? 'payroll_group_legacy' : 'unassigned',
    };
  }

  const byType = new Map();
  for (const row of assignedFlex.assignments) {
    const rows = byType.get(row.leave_type_id) || [];
    rows.push(row);
    byType.set(row.leave_type_id, rows);
  }
  let full = 0;
  let active = 0;
  for (const rows of byType.values()) {
    rows.sort((a, b) => a.effective_from.localeCompare(b.effective_from));
    const firstActive = activeFrom
      ? rows.find((row) => assignmentCovers(row, activeFrom)) : null;
    const lastActive = activeTo
      ? [...rows].reverse().find((row) => assignmentCovers(row, activeTo)) : null;
    for (const day of runDays) {
      const direct = rows.find((row) => assignmentCovers(row, day));
      const policyRow = direct
        || (activeFrom && day < activeFrom ? firstActive : null)
        || (activeTo && day > activeTo ? lastActive : null);
      if (policyRow) full += policyRow.entitlement_amount / calendarMonthDays(day);
      if (direct && isActiveDay(day)) {
        active += direct.entitlement_amount / calendarMonthDays(day);
      }
    }
  }
  return {
    full: Number(full.toFixed(6)),
    active: Number(active.toFixed(6)),
    source: 'leave_assignment',
  };
}

// Exact full-policy and clipped active/to-date schedule counts. Holiday and
// weekly-off overlap is counted once. Effective shift history is used when the
// optional history table has been installed; otherwise users.shift_id is the
// stable fallback.
async function loadPayrollPeriodDaysByUser(db, tenantId, userIds, from, to) {
  const out = new Map();
  if (userIds.length === 0) return out;
  const historyReady = (await db.query(
    "SELECT to_regclass('anvatrix.user_shift_assignments') AS t"
  )).rows[0].t != null;
  const historyJoin = historyReady
    ? `LEFT JOIN LATERAL (
         SELECT s.weekly_off_days
           FROM anvatrix.user_shift_assignments usa
           JOIN anvatrix.shifts s
             ON s.id = usa.shift_id AND s.tenant_id = usa.tenant_id
          WHERE usa.tenant_id = $1 AND usa.user_id = emp.user_id
            AND usa.effective_from <= d.day
          ORDER BY usa.effective_from DESC, usa.updated_at DESC, usa.created_at DESC
          LIMIT 1
       ) hist ON TRUE`
    : `LEFT JOIN LATERAL (SELECT NULL::int[] AS weekly_off_days) hist ON TRUE`;
  const { rows } = await db.query(
    `WITH emp AS (
       SELECT u.id AS user_id, u.branch_id, u.shift_id,
              GREATEST($3::date, COALESCE(u.date_of_joining,$3::date)) AS active_from,
              LEAST($4::date, COALESCE(u.date_of_leaving,$4::date),
                    (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date) AS active_to
         FROM anvatrix.users u
         LEFT JOIN anvatrix.branches b
           ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
        WHERE u.tenant_id = $1 AND u.id = ANY($2::uuid[])
     ), d AS (
       SELECT gs::date AS day
         FROM generate_series($3::date,$4::date,INTERVAL '1 day') gs
     ), marked AS (
       SELECT emp.user_id, emp.active_from, emp.active_to, d.day,
              (EXTRACT(DOW FROM d.day)::int = ANY(
                 COALESCE(hist.weekly_off_days, cur.weekly_off_days, ARRAY[]::int[])
               ) OR EXISTS (
                 SELECT 1 FROM anvatrix.holidays h
                  WHERE h.tenant_id = $1 AND h.date = d.day
                    AND (h.branch_id IS NULL OR h.branch_id = emp.branch_id)
               )) AS is_non_working
         FROM emp CROSS JOIN d
         LEFT JOIN anvatrix.shifts cur
           ON cur.id = emp.shift_id AND cur.tenant_id = $1
         ${historyJoin}
     )
     SELECT user_id,
            to_char(MIN(active_from),'YYYY-MM-DD') AS active_from,
            to_char(MIN(active_to),'YYYY-MM-DD') AS active_to,
            COUNT(*)::int AS full_calendar_days,
            COUNT(*) FILTER (WHERE NOT is_non_working)::int AS full_working_days,
            COUNT(*) FILTER (WHERE day BETWEEN active_from AND active_to)::int AS active_calendar_days,
            COUNT(*) FILTER (
              WHERE day BETWEEN active_from AND active_to AND NOT is_non_working
            )::int AS active_working_days
       FROM marked GROUP BY user_id`,
    [tenantId, userIds, from, to]
  );
  for (const row of rows) {
    out.set(row.user_id, {
      active_from: row.active_from,
      active_to: row.active_to,
      full_calendar_days: Number(row.full_calendar_days) || 0,
      full_working_days: Number(row.full_working_days) || 0,
      active_calendar_days: Number(row.active_calendar_days) || 0,
      active_working_days: Number(row.active_working_days) || 0,
    });
  }
  return out;
}

function stableJson(value) {
  if (value === null || typeof value !== 'object') return JSON.stringify(value);
  if (value instanceof Date) return JSON.stringify(value.toISOString());
  if (Array.isArray(value)) return `[${value.map(stableJson).join(',')}]`;
  return `{${Object.keys(value).sort().map((key) => (
    `${JSON.stringify(key)}:${stableJson(value[key])}`
  )).join(',')}}`;
}

// Finalization freshness is based on the values that can change payroll, not
// merely on a recompute timestamp. This catches direct SQL/import changes too,
// unlike mutation-side dirty flags. Every query is tenant/scope bounded and
// explicitly ordered before stable JSON + SHA-256.
async function payrollInputFingerprint(db, tenantId, run, branchIds) {
  const relationProbe = (await db.query(
    `SELECT to_regclass('anvatrix.employee_compensation_versions') AS compensation,
            to_regclass('anvatrix.payroll_run_adjustments') AS adjustments,
            to_regclass('anvatrix.employee_leave_assignments') AS leave_assignments,
            EXISTS (
              SELECT 1 FROM information_schema.columns
               WHERE table_schema='anvatrix'
                 AND table_name='employee_leave_assignments'
                 AND column_name='cancelled_at'
            ) AS leave_assignments_support_cancel,
            to_regclass('anvatrix.user_shift_assignments') AS shift_assignments,
            to_regclass('anvatrix.employee_loans') AS loans,
            to_regclass('anvatrix.employee_arrears') AS arrears,
            to_regclass('anvatrix.fnf_settlements') AS fnf`
  )).rows[0] || {};
  const payload = {
    version: 1,
    run: {
      id: run.id,
      period_start: run.period_start,
      period_end: run.period_end,
      branch_id: run.branch_id,
      group_id: run.group_id,
      branch_ids: [...branchIds].sort(),
    },
  };
  const put = async (key, sql, params) => {
    const { rows } = await db.query(sql, params);
    payload[key] = rows.map((row) => row.input ?? row);
  };

  await put('tenant_settings',
    `SELECT jsonb_build_object(
              'id',id,
              'overtime_enabled',settings->'overtime_enabled',
              'overtime_threshold_min',settings->'overtime_threshold_min',
              'compoff_enabled',settings->'compoff_enabled'
            ) AS input
       FROM anvatrix.tenants WHERE id=$1`, [tenantId]);
  await put('branches',
    `SELECT to_jsonb(b) AS input FROM anvatrix.branches b
      WHERE b.tenant_id=$1 AND b.id=ANY($2::uuid[]) ORDER BY b.id`,
    [tenantId, branchIds]);
  await put('users',
    `SELECT jsonb_build_object(
              'id',u.id,'branch_id',u.branch_id,'shift_id',u.shift_id,
              'role',u.role,'is_active',u.is_active,
              'date_of_joining',to_jsonb(u)->'date_of_joining',
              'date_of_leaving',to_jsonb(u)->'date_of_leaving',
              'salary_type',to_jsonb(u)->'salary_type',
              'monthly_salary',to_jsonb(u)->'monthly_salary',
              'pf_applicable',to_jsonb(u)->'pf_applicable',
              'esi_applicable',to_jsonb(u)->'esi_applicable',
              'gender',to_jsonb(u)->'gender',
              'payroll_group_id',to_jsonb(u)->'payroll_group_id'
            ) AS input FROM anvatrix.users u
      WHERE u.tenant_id=$1 AND u.branch_id=ANY($2::uuid[])
        AND u.role <> 'super_admin' ORDER BY u.id`,
    [tenantId, branchIds]);
  const scopedUsers = (await db.query(
    `SELECT id FROM anvatrix.users
      WHERE tenant_id=$1 AND branch_id=ANY($2::uuid[]) AND role <> 'super_admin'
      ORDER BY id`, [tenantId, branchIds]
  )).rows.map((row) => row.id);
  await put('shifts',
    `SELECT to_jsonb(s) AS input FROM anvatrix.shifts s
      WHERE s.tenant_id=$1 ORDER BY s.id`, [tenantId]);
  await put('groups',
    `SELECT to_jsonb(g) AS input FROM anvatrix.payroll_groups g
      WHERE g.tenant_id=$1 ORDER BY g.id`, [tenantId]);
  await put('attendance',
    `SELECT to_jsonb(ar) AS input FROM anvatrix.attendance_records ar
      WHERE ar.tenant_id=$1 AND ar.user_id=ANY($2::uuid[])
        AND ar.attendance_date BETWEEN $3::date AND $4::date
      ORDER BY ar.user_id, ar.attendance_date, ar.id`,
    [tenantId, scopedUsers, run.period_start, run.period_end]);
  await put('holidays',
    `SELECT to_jsonb(h) AS input FROM anvatrix.holidays h
      WHERE h.tenant_id=$1 AND h.date BETWEEN $3::date AND $4::date
        AND (h.branch_id IS NULL OR h.branch_id=ANY($2::uuid[]))
      ORDER BY h.date, h.branch_id NULLS FIRST, h.id`,
    [tenantId, branchIds, run.period_start, run.period_end]);
  await put('leave_requests',
    `SELECT to_jsonb(lr) AS input FROM anvatrix.leave_requests lr
      WHERE lr.tenant_id=$1 AND lr.user_id=ANY($2::uuid[])
        AND lr.from_date <= $4::date AND lr.to_date >= $3::date
      ORDER BY lr.user_id, lr.from_date, lr.id`,
    [tenantId, scopedUsers, run.period_start, run.period_end]);
  await put('leave_types',
    `SELECT to_jsonb(lt) AS input FROM anvatrix.leave_types lt
      WHERE lt.tenant_id=$1 ORDER BY lt.id`, [tenantId]);
  await put('pt_slabs',
    `SELECT to_jsonb(pt) AS input FROM anvatrix.professional_tax_slabs pt
      WHERE pt.effective_from <= $1::date
      ORDER BY pt.state_code, pt.effective_from, pt.gender, pt.income_from`,
    [run.period_end]);
  await put('other_open_runs',
    `SELECT jsonb_build_object(
              'id',r.id,'status',r.status,'period_start',r.period_start,
              'period_end',r.period_end,'updated_at',r.updated_at,
              'recoveries',COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                         'user_id',rl.user_id,
                         'recovery',rl.snapshot->'recovery_applied') ORDER BY rl.user_id)
                  FROM anvatrix.payroll_run_lines rl WHERE rl.run_id=r.id
              ),'[]'::jsonb)
            ) AS input
       FROM anvatrix.payroll_runs r
      WHERE r.tenant_id=$1 AND r.id <> $2
        AND r.status IN ('draft','finalized')
        AND r.period_start <= $4::date AND r.period_end >= $3::date
      ORDER BY r.id`,
    [tenantId, run.id, run.period_start, run.period_end]);
  await put('line_overrides',
    `SELECT jsonb_build_object(
              'user_id',user_id,
              'overrides',COALESCE(snapshot->'overrides','{}'::jsonb)
            ) AS input
       FROM anvatrix.payroll_run_lines
      WHERE tenant_id=$1 AND run_id=$2
        AND COALESCE(snapshot->'overrides','{}'::jsonb) <> '{}'::jsonb
      ORDER BY user_id`,
    [tenantId, run.id]);

  if (relationProbe.compensation) {
    await put('compensation',
      `SELECT to_jsonb(c) AS input FROM anvatrix.employee_compensation_versions c
        WHERE c.tenant_id=$1 AND c.user_id=ANY($2::uuid[])
          AND c.effective_from <= $4::date
          AND (c.effective_to IS NULL OR c.effective_to >= $3::date)
        ORDER BY c.user_id, c.effective_from, c.id`,
      [tenantId, scopedUsers, run.period_start, run.period_end]);
  }
  if (relationProbe.adjustments) {
    await put('adjustments',
      `SELECT to_jsonb(a) AS input FROM anvatrix.payroll_run_adjustments a
        WHERE a.tenant_id=$1 AND a.run_id=$2
        ORDER BY a.user_id, a.kind`, [tenantId, run.id]);
  }
  if (relationProbe.leave_assignments
      && relationProbe.leave_assignments_support_cancel === true) {
    await put('leave_assignments',
      `SELECT to_jsonb(a) AS input FROM anvatrix.employee_leave_assignments a
       WHERE a.tenant_id=$1 AND a.user_id=ANY($2::uuid[])
          AND a.cancelled_at IS NULL
          AND a.effective_from <= $4::date
          AND (a.effective_to IS NULL OR a.effective_to >= $3::date)
        ORDER BY a.user_id, a.leave_type_id, a.effective_from`,
      [tenantId, scopedUsers, run.period_start, run.period_end]);
  }
  if (relationProbe.shift_assignments) {
    await put('shift_assignments',
      `SELECT to_jsonb(a) AS input FROM anvatrix.user_shift_assignments a
        WHERE a.tenant_id=$1 AND a.user_id=ANY($2::uuid[])
          AND a.effective_from <= $3::date
        ORDER BY a.user_id, a.effective_from`,
      [tenantId, scopedUsers, run.period_end]);
  }
  if (relationProbe.loans) {
    await put('loans',
      `SELECT to_jsonb(l) AS input FROM anvatrix.employee_loans l
        WHERE l.tenant_id=$1 AND l.user_id=ANY($2::uuid[])
        ORDER BY l.user_id, l.id`, [tenantId, scopedUsers]);
  }
  if (relationProbe.arrears) {
    await put('arrears',
      `SELECT to_jsonb(a) AS input FROM anvatrix.employee_arrears a
        WHERE a.tenant_id=$1 AND a.user_id=ANY($2::uuid[])
        ORDER BY a.user_id, a.id`, [tenantId, scopedUsers]);
  }
  if (relationProbe.fnf) {
    await put('open_fnf',
      `SELECT to_jsonb(f) AS input FROM anvatrix.fnf_settlements f
        WHERE f.tenant_id=$1 AND f.user_id=ANY($2::uuid[])
          AND f.status='finalized' ORDER BY f.user_id, f.id`,
      [tenantId, scopedUsers]);
  }

  return crypto.createHash('sha256').update(stableJson(payload)).digest('hex');
}

// Resolve, per employee, the effective group (users.payroll_group_id ?? branches.payroll_group_id;
// otherwise no_group) + the employee profile (salary/flags/state) + the muster days. Returns
// { lines:[{user_id, line, overrides}], excluded:[{user_id, name, reason}] } — NO DB writes. The
// run route persists the lines in a txn. `existingByUser` carries the prior lines' stored overrides so
// a recompute re-applies them (D5.2).
async function computeRunLinesLegacy(db, tenantId, run, branchIds, existingByUser, recovery, hrPolicy, otByUser) {
  const loanByUser = (recovery && recovery.loanByUser) || new Map();
  const arrearsByUser = (recovery && recovery.arrearsByUser) || new Map();
  const policy = hrPolicy || { overtime_enabled: false, compoff_enabled: false, overtime_threshold_min: OT_GRACE_MIN };
  const otMinutesByUser = otByUser || new Map();
  // 1) Tenant default group (used when neither the employee nor the branch resolves one). The FIRST
  //    active group by name is the deterministic tenant fallback (no dedicated "is_default" column in
  //    Phase 3 — LOCKED resolution order ends at "tenant default").
  // No explicit tenant-default field exists. Never select an arbitrary policy
  // by alphabetical order; an unassigned employee is excluded as no_group.
  const tenantDefault = null;

  // 2) Every in-scope ACTIVE non-super_admin employee + their resolved group config + PT state. The
  //    group is resolved IN SQL via COALESCE(user override, branch default) and LEFT-JOINed to its
  //    config; the tenant default is applied in JS when both are null. PT state = the branch state.
  const { rows: emps } = await db.query(
    `SELECT u.id AS user_id, u.name, u.emp_code,
            u.monthly_salary, u.pf_applicable, u.esi_applicable, u.gender,
            COALESCE(u.payroll_group_id, b.payroll_group_id) AS resolved_group_id,
            g.config AS group_config,
            UPPER(NULLIF(TRIM(b.state), '')) AS pt_state
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
       LEFT JOIN anvatrix.payroll_groups g
              ON g.id = COALESCE(u.payroll_group_id, b.payroll_group_id) AND g.tenant_id = u.tenant_id
      WHERE u.tenant_id = $1
        AND (u.is_active OR u.date_of_leaving BETWEEN $3::date AND $4::date)
        AND u.role <> 'super_admin'
        AND u.branch_id = ANY($2::uuid[])
      ORDER BY u.name ASC, u.id ASC`,
    [tenantId, branchIds, run.period_start, run.period_end]
  );

  // 3) The split-aware muster summary (ONE classifier, reused from attendance.js). Keyed by user_id.
  const muster = await buildMusterSummary(db, tenantId, branchIds, run.period_start, run.period_end, null);
  const musterByUser = new Map(muster.rows.map((r) => [r.user_id, r]));

  const ptCache = new Map(); // state_code → slabs (one PT load per state per recompute)
  const month = Number(run.period_start.slice(5, 7)); // 1–12, for PT special-month awareness

  const lines = [];
  const excluded = [];
  for (const e of emps) {
    // D5.1 SKIP-and-FLAG: no salary or no resolvable group → excluded[], never a silent 0/NaN line.
    if (e.monthly_salary == null) { excluded.push({ user_id: e.user_id, name: e.name, reason: 'no_salary' }); continue; }
    const effectiveGroupId = e.resolved_group_id || (tenantDefault && tenantDefault.id);
    if (run.group_id && effectiveGroupId !== run.group_id) continue;
    const groupConfig = e.group_config != null ? e.group_config : (tenantDefault ? tenantDefault.config : null);
    if (groupConfig == null) { excluded.push({ user_id: e.user_id, name: e.name, reason: 'no_group' }); continue; }

    const m = musterByUser.get(e.user_id);
    const s = (m && m.summary) || {};
    // D9.1/R5 — OT minutes RE-DERIVED at run time from raw punches + tenant threshold (split into
    // weekday vs weekend+holiday for the day-aware model). Falls back to the muster's per-row SUM only
    // if the re-derive map is absent (back-compat). The re-derived total is authoritative.
    const ot = otMinutesByUser.get(e.user_id);
    const otTotal = ot ? ot.total : (m ? m.overtime_minutes : 0);
    const attendance = {
      full_days: Number(s.full) || 0,
      half_days: Number(s.half) || 0,
      off_days: Number(s.week_off) || 0,
      off_days_worked: m ? m.off_days_worked : 0,
      paid_leave_days: Number(s.paid_leave) || 0,
      paid_half_day_topup: Number(s.paid_half_day_topup) || 0,
      unpaid_days: Number(s.unpaid_leave) || 0,    // LWP — the ONLY leave that docks pay
      absent_days: Number(s.absent) || 0,
      holiday_days: m ? m.holiday_days : 0,
      calendar_days: m ? m.calendar_days : 0,
      working_days: m ? m.working_days : 0,
      overtime_minutes: otTotal,                    // legacy total (= weekday + weekend) for back-compat
      overtime_minutes_weekday: ot ? ot.weekday : otTotal, // no split → treat legacy total as weekday
      overtime_minutes_weekend: ot ? ot.weekend : 0,
      // D5.3 penalties single-source: SUM(attendance_records.late_fine_amount) for the window.
      penalty_amount: m ? m.late_fine_amount : 0,
    };

    // PT slabs for the branch state (cached), dated to the run's period — the slab in force DURING
    // the wage month, not today's. No state → empty slabs (computePt yields 0).
    let ptSlabs = [];
    if (e.pt_state) {
      if (!ptCache.has(e.pt_state)) ptCache.set(e.pt_state, await loadPtSlabs(db, e.pt_state, run.period_end));
      ptSlabs = ptCache.get(e.pt_state);
    }

    // D5.2 — re-apply the prior line's stored overrides so a recompute does not wipe them.
    const overrides = (existingByUser && existingByUser.get(e.user_id)) || {};

    // D7 — the PROPOSED loan installment + arrears payout for this employee (computed input; the
    // engine caps the loan at net + rolls forward, and lineOverrides.loan_recovery/.arrears_paid win).
    const loanProp = loanByUser.get(e.user_id) || { amount: 0, loans: [] };
    const arrearsProp = arrearsByUser.get(e.user_id) || { amount: 0, arrears: [] };

    const line = computePayrollLine({
      employee: {
        monthly_salary: Number(e.monthly_salary),
        pf_applicable: e.pf_applicable,
        esi_applicable: e.esi_applicable,
        gender: e.gender || 'all',
      },
      groupConfig: toEngineGroupConfig(groupConfig, policy),
      attendance,
      ptSlabs,
      loanRecovery: loanProp.amount,
      arrearsPaid: arrearsProp.amount,
      lineOverrides: overrides,
      month,
    });
    // Carry the per-loan / per-arrears breakdown so the `pay` ledger can debit each source idempotently.
    lines.push({ user_id: e.user_id, line, overrides, attendance, loanProp, arrearsProp });
  }
  return { lines, excluded };
}

// D7 — apportion the FROZEN per-line loan_recovery / arrears_paid across the source loan/arrears rows
// the resolver proposed, so the `pay` ledger debits each source by exactly its share and the per-row
// debits SUM to the frozen line amount. The frozen amount can differ from the proposed sum when the
// engine capped the loan at net (D7.4) OR an admin overrode loan_recovery/arrears_paid; we distribute
// the frozen total proportionally (largest-remainder), oldest-first, and never exceed a source's share.
// Payroll V2 resolver. Before the owner-run migration it delegates byte-for-byte
// to the legacy path, keeping the deploy window and existing tenants operational.
// After migration, compensation versions become the sole rate source.
async function computeRunLines(db, tenantId, run, branchIds, existingByUser, recovery, hrPolicy, otByUser) {
  const v2 = await payrollV2TablesReady(db);
  if (!v2.compensation) {
    return computeRunLinesLegacy(
      db, tenantId, run, branchIds, existingByUser, recovery, hrPolicy, otByUser
    );
  }

  const loanByUser = (recovery && recovery.loanByUser) || new Map();
  const arrearsByUser = (recovery && recovery.arrearsByUser) || new Map();
  const policy = hrPolicy || {
    overtime_enabled: false, compoff_enabled: false, overtime_threshold_min: OT_GRACE_MIN,
  };
  const otMinutesByUser = otByUser || new Map();
  const { rows: groups } = await db.query(
    `SELECT id, config FROM anvatrix.payroll_groups
      WHERE tenant_id = $1 AND is_active ORDER BY name ASC`,
    [tenantId]
  );
  const groupsById = new Map(groups.map((g) => [g.id, g]));

  const { rows: emps } = await db.query(
    `SELECT u.id AS user_id, u.name, u.emp_code,
            u.salary_type, u.monthly_salary,
            to_char(u.date_of_joining,'YYYY-MM-DD') AS date_of_joining,
            to_char(u.date_of_leaving,'YYYY-MM-DD') AS date_of_leaving,
            u.pf_applicable, u.esi_applicable, u.gender,
            u.payroll_group_id AS user_group_id,
            b.payroll_group_id AS branch_group_id,
            UPPER(NULLIF(TRIM(b.state), '')) AS pt_state
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b
              ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
      WHERE u.tenant_id = $1
        AND (u.is_active OR u.date_of_leaving BETWEEN $3::date AND $4::date)
        AND u.role <> 'super_admin'
        AND u.branch_id = ANY($2::uuid[])
      ORDER BY u.name ASC, u.id ASC`,
    [tenantId, branchIds, run.period_start, run.period_end]
  );
  const userIds = emps.map((e) => e.user_id);
  const compensationByUser = await loadCompensationByUser(
    db, tenantId, userIds, run.period_start, run.period_end, true
  );
  const flexByUser = await loadFlexibleOffsByUser(
    db, tenantId, userIds, run.period_start, run.period_end
  );
  const periodDaysByUser = await loadPayrollPeriodDaysByUser(
    db, tenantId, userIds, run.period_start, run.period_end
  );
  const adjustmentByUser = await loadAdjustmentsByUser(
    db, tenantId, run.id, v2.adjustments, v2.adjustmentEvents
  );
  const muster = await buildMusterSummary(
    db, tenantId, branchIds, run.period_start, run.period_end, null
  );
  const musterByUser = new Map(muster.rows.map((r) => [r.user_id, r]));
  const ptCache = new Map();
  const month = Number(run.period_start.slice(5, 7));
  const lines = [];
  const excluded = [];
  let compoffEligibility = null;

  for (const e of emps) {
    const versions = compensationByUser.get(e.user_id) || [];
    const periodDays = periodDaysByUser.get(e.user_id) || {
      active_from: run.period_start, active_to: run.period_end,
      full_calendar_days: 0, full_working_days: 0,
      active_calendar_days: 0, active_working_days: 0,
    };
    const activeVersions = versions.filter((version) => (
      periodDays.active_calendar_days > 0
      && version.effective_from <= periodDays.active_to
      && (!version.effective_to || version.effective_to >= periodDays.active_from)
    ));
    // Group assignment is a single, independent control. A current employee or
    // branch assignment must take effect without creating a second salary
    // version; the compensation snapshot is only the historical fallback.
    const resolvedGroupId = e.user_group_id || e.branch_group_id || null;
    const groupResolutionSource = e.user_group_id
      ? 'employee_assignment'
      : e.branch_group_id
        ? 'branch_assignment'
        : 'unresolved';
    // Apply the selected group before recording compensation errors so a G1
    // run never reports unrelated G2 employees in excluded[].
    if (run.group_id && resolvedGroupId !== run.group_id) continue;
    if (periodDays.active_calendar_days <= 0) {
      excluded.push({ user_id: e.user_id, name: e.name, reason: 'no_active_payable_span' });
      continue;
    }
    if (activeVersions.length === 0) {
      excluded.push({
        user_id: e.user_id, name: e.name,
        reason: e.salary_type === 'hourly' ? 'legacy_hourly_unmigrated' : 'no_compensation',
      });
      continue;
    }
    if (activeVersions.length !== 1) {
      excluded.push({ user_id: e.user_id, name: e.name, reason: 'compensation_change_in_period' });
      continue;
    }
    const compensation = activeVersions[0];
    // A first compensation starting at DOJ is valid. Two versions intersecting
    // the active span remain a genuine mid-period revision and were rejected
    // above; a single version only needs to cover the payable employment span.
    if (compensation.effective_from > periodDays.active_from
      || (compensation.effective_to && compensation.effective_to < periodDays.active_to)) {
      excluded.push({ user_id: e.user_id, name: e.name, reason: 'compensation_not_cover_period' });
      continue;
    }
    if (compensation.pay_basis === 'monthly'
      && !isCompleteCalendarMonth(run.period_start, run.period_end)) {
      const err = new Error('monthly_period_must_be_calendar_month');
      err.status = 422;
      err.code = 'monthly_period_must_be_calendar_month';
      throw err;
    }
    const group = resolvedGroupId ? groupsById.get(resolvedGroupId) : null;
    if (!group) {
      excluded.push({ user_id: e.user_id, name: e.name, reason: 'no_group' });
      continue;
    }
    const engineConfig = toEngineGroupConfig(group.config, policy);
    const m = musterByUser.get(e.user_id);
    const s = (m && m.summary) || {};
    const ot = otMinutesByUser.get(e.user_id);
    const otTotal = ot ? ot.total : (m ? m.overtime_minutes : 0);
    const assignedFlex = flexByUser.get(e.user_id);
    if (engineConfig.daily_wage_basis === 'flexible_entitlement'
      && flexByUser.assignmentsReady !== true) {
      throw payrollGateError('flex_leave_assignments_not_migrated', 422);
    }
    // V2 entitlement is authoritative only through Leave Type -> effective
    // employee assignment. Group config remains readable for legacy runs but
    // never grants leave to an unassigned employee.
    const flexEntitlement = resolveFlexibleEntitlement({
      assignedFlex,
      fallbackMonthly: 0,
      runFrom: run.period_start,
      runTo: run.period_end,
      activeFrom: periodDays.active_from,
      activeTo: periodDays.active_to,
    });
    const paidLeaveDays = Number(s.paid_leave) || 0;
    const attendance = {
      full_days: Number(s.full) || 0,
      half_days: Number(s.half) || 0,
      off_days: Number(s.week_off) || 0,
      off_days_worked: m ? m.off_days_worked : 0,
      paid_leave_days: paidLeaveDays,
      paid_half_day_topup: Number(s.paid_half_day_topup) || 0,
      unpaid_days: Number(s.unpaid_leave) || 0,
      absent_days: Number(s.absent) || 0,
      holiday_days: m ? m.holiday_days : 0,
      calendar_days: m ? m.calendar_days : 0,
      working_days: m ? m.working_days : 0,
      overtime_minutes: otTotal,
      overtime_minutes_weekday: ot ? ot.weekday : otTotal,
      overtime_minutes_weekend: ot ? ot.weekend : 0,
      penalty_amount: m ? m.late_fine_amount : 0,
      full_calendar_days: periodDays.full_calendar_days,
      active_calendar_days: periodDays.active_calendar_days,
      full_working_days: periodDays.full_working_days,
      active_working_days: periodDays.active_working_days,
      full_flex_off_entitlement: flexEntitlement.full,
      active_flex_off_entitlement: flexEntitlement.active,
      flex_off_entitlement: flexEntitlement.full,
      flex_off_taken: assignedFlex ? assignedFlex.taken : 0,
    };

    let ptSlabs = [];
    if (e.pt_state) {
      if (!ptCache.has(e.pt_state)) {
        ptCache.set(e.pt_state, await loadPtSlabs(db, e.pt_state, run.period_end));
      }
      ptSlabs = ptCache.get(e.pt_state);
    }

    const overrides = (existingByUser && existingByUser.get(e.user_id)) || {};
    const adjustment = adjustmentByUser.get(e.user_id) || { values: {}, rows: [], events: [] };
    const loanProp = loanByUser.get(e.user_id) || { amount: 0, loans: [] };
    const arrearsProp = arrearsByUser.get(e.user_id) || { amount: 0, arrears: [] };
    const line = computePayrollLine({
      employee: {
        pay_basis: compensation.pay_basis,
        rate_amount: Number(compensation.rate_amount),
        pf_applicable: e.pf_applicable,
        esi_applicable: e.esi_applicable,
        gender: e.gender || 'all',
      },
      groupConfig: engineConfig,
      attendance,
      ptSlabs,
      loanRecovery: loanProp.amount,
      arrearsPaid: arrearsProp.amount,
      lineOverrides: overrides,
      adjustments: adjustment.values,
      month,
    });
    if (line.compoff_days_credited > 0) {
      if (!compoffEligibility) {
        compoffEligibility = await loadCompoffEligibility(
          db, tenantId, userIds, run.period_start, run.period_end
        );
      }
      if (!compoffEligibility.ready) {
        throw payrollGateError(compoffEligibility.notReadyError, 422);
      }
      if (compoffEligibility.invalidType) {
        throw payrollGateError('compoff_leave_type_invalid', 422);
      }
      if (!compoffEligibility.typeId) {
        throw payrollGateError('compoff_leave_type_unavailable', 422);
      }
      if (compoffEligibility.invalidUserIds.has(e.user_id)) {
        throw payrollGateError('compoff_assignment_invalid', 422, {
          userId: e.user_id, employeeName: e.name,
        });
      }
      if (!compoffEligibility.eligibleUserIds.has(e.user_id)) {
        throw payrollGateError('compoff_assignment_required', 422, {
          userId: e.user_id, employeeName: e.name,
        });
      }
    }
    line.snapshot.compensation = {
      id: compensation.id,
      version: compensation.version,
      effective_from: compensation.effective_from,
      effective_to: compensation.effective_to,
      pay_basis: compensation.pay_basis,
      rate_amount: Number(compensation.rate_amount),
      payroll_group_id: compensation.payroll_group_id,
      reason: compensation.reason,
      source: compensation.source,
    };
    line.snapshot.payroll_group_id = resolvedGroupId;
    line.snapshot.payroll_group_resolution_source = groupResolutionSource;
    line.snapshot.active_span = {
      from: periodDays.active_from,
      to: periodDays.active_to,
      full_calendar_days: periodDays.full_calendar_days,
      active_calendar_days: periodDays.active_calendar_days,
      full_working_days: periodDays.full_working_days,
      active_working_days: periodDays.active_working_days,
    };
    line.snapshot.flexible_off.entitlement_source = flexEntitlement.source;
    line.snapshot.adjustments = adjustment.rows;
    line.snapshot.adjustment_audit = adjustment.events.length
      ? adjustment.events : adjustment.rows;
    lines.push({ user_id: e.user_id, line, overrides, attendance, loanProp, arrearsProp });
  }
  return { lines, excluded };
}

function apportionFrozen(frozenTotal, sources) {
  const total = round2(Number(frozenTotal) || 0);
  const props = (sources || []).filter((s) => Number(s.amount) > 0);
  const out = [];
  if (total <= 0 || props.length === 0) return out;
  const proposedSum = round2(props.reduce((s, p) => s + Number(p.amount), 0));
  let remaining = total;
  for (let i = 0; i < props.length; i += 1) {
    const p = props[i];
    let share;
    if (i === props.length - 1) {
      share = round2(remaining); // last source absorbs the rounding residual
    } else if (proposedSum > 0) {
      share = round2(Math.min(remaining, total * (Number(p.amount) / proposedSum)));
    } else {
      share = 0;
    }
    if (share > 0) out.push({ ...p, amount: share });
    remaining = round2(remaining - share);
  }
  return out;
}
function apportionRecovery(line, loanProp, arrearsProp) {
  return {
    loans: apportionFrozen(line.loan_recovery, (loanProp && loanProp.loans) || []),
    arrears: apportionFrozen(line.arrears_paid, (arrearsProp && arrearsProp.arrears) || []),
  };
}

// Persist (delete+reinsert) the run's lines + write totals, in the caller's tenantContext txn. The
// snapshot stored at COMPUTE carries the line's frozen heads/flags PLUS its overrides (so a recompute
// re-reads them). At finalize the snapshot is the immutable read source (D5.4) — but it is written
// here too so a draft line is never snapshot-less. Returns the run-level totals object.
async function persistLines(db, tenantId, runId, computed, inputFingerprint) {
  await db.query('DELETE FROM anvatrix.payroll_run_lines WHERE run_id = $1 AND tenant_id = $2', [runId, tenantId]);
  const exactFractionalDays = (await payrollV2TablesReady(db)).compensation;

  let netSum = 0;
  let grossSum = 0;
  if (computed.lines.length) {
    const params = [];
    const tuples = [];
    for (const { user_id, line, overrides, attendance, loanProp, arrearsProp } of computed.lines) {
      netSum = round2(netSum + line.net_payable);
      grossSum = round2(grossSum + line.gross_earnings);
      // The snapshot persisted with the line: the Day-4 frozen snapshot + the line overrides (D5.2)
      // + the day inputs used, so a recompute can re-read overrides and a payslip has the breakup. D7:
      // also carry the resolved loan/arrears breakdown (which loan/arrears row each fed the line) so
      // the `pay` ledger can debit each source idempotently — apportioned to the FROZEN recovered
      // amount (which may be < proposed after the engine's cap-at-net).
      const recoveryBreakdown = apportionRecovery(line, loanProp, arrearsProp);
      const snapshot = {
        ...line.snapshot, overrides: overrides || {}, attendance_used: attendance,
        recovery_applied: recoveryBreakdown,
      };
      const vals = [
        tenantId, runId, user_id,
        attendance.full_days, attendance.half_days, attendance.off_days, line.off_days_worked,
        // Payroll V2 stores exact fractional day credits. Before the owner-run V2
        // migration, retain the legacy INTEGER compatibility rounding.
        exactFractionalDays ? attendance.paid_leave_days : Math.round(attendance.paid_leave_days),
        exactFractionalDays ? attendance.unpaid_days : Math.round(attendance.unpaid_days),
        exactFractionalDays ? line.paid_days : Math.round(line.paid_days),
        line.daily_wage ?? 0, line.gross_wages, line.earned_wages, line.arrears_paid, line.other_earnings, line.overtime,
        line.extras, line.gross_earnings, line.epf, line.esi, line.pt, line.tds, line.penalties,
        line.other_deductions, line.loan_recovery, line.net_payable, JSON.stringify(snapshot),
      ];
      const base = params.length;
      tuples.push(`(${vals.map((_, i) => `$${base + i + 1}`).join(', ')})`);
      params.push(...vals);
    }
    await db.query(
      `INSERT INTO anvatrix.payroll_run_lines
         (tenant_id, run_id, user_id,
          full_days, half_days, off_days, off_days_worked, paid_leave_days, unpaid_days, paid_days,
          daily_wage, gross_wages, earned_wages, arrears_paid, other_earnings, overtime, extras, gross_earnings,
          epf, esi, pt, tds, penalties, other_deductions, loan_recovery, net_payable, snapshot)
       VALUES ${tuples.join(', ')}`,
      params
    );
  }

  const totals = {
    employee_count: computed.lines.length,
    net_payable: netSum,
    gross_earnings: grossSum,
    excluded: computed.excluded,
    excluded_count: computed.excluded.length,
    recomputed_at: new Date().toISOString(),
    recompute_required: false,
    input_fingerprint: inputFingerprint,
    input_fingerprint_algorithm: 'sha256-v1',
  };
  await db.query(
    'UPDATE anvatrix.payroll_runs SET totals = $3::jsonb, updated_at = now() WHERE tenant_id = $1 AND id = $2',
    [tenantId, runId, JSON.stringify(totals)]
  );
  return totals;
}

// Pull the prior lines' overrides keyed by user_id (so a recompute re-applies them — D5.2). Reads
// snapshot.overrides off the existing rows. Empty map on the first compute.
async function existingOverrides(db, runId) {
  const { rows } = await db.query(
    'SELECT user_id, snapshot FROM anvatrix.payroll_run_lines WHERE run_id = $1',
    [runId]
  );
  const map = new Map();
  for (const r of rows) {
    const ov = r.snapshot && r.snapshot.overrides;
    if (r.user_id && ov && typeof ov === 'object') map.set(r.user_id, ov);
  }
  return map;
}

// ── POST /v1/payroll-runs  (create a DRAFT) ─────────────────────────────────────────
router.post('/preview', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const d = parsed.data;
  if (d.period_end < d.period_start) return res.status(400).json({ error: 'invalid_date_range' });
  const spanMs = Date.parse(`${d.period_end}T00:00:00Z`) - Date.parse(`${d.period_start}T00:00:00Z`);
  if (spanMs / 86400000 + 1 > RUN_MAX_SPAN_DAYS) {
    return res.status(400).json({ error: 'range_too_large' });
  }
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const scope = await resolveRunScope(req, d.branch_id ?? null);
    if (scope.error) return res.status(scope.status).json({ error: scope.error });
    if (!(await selectedGroupExists(req.db, tenantId, d.group_id ?? null))) {
      return res.status(400).json({ error: 'invalid_payroll_group' });
    }
    const run = {
      id: null,
      tenant_id: tenantId,
      period_start: d.period_start,
      period_end: d.period_end,
      type: d.type ?? null,
      status: 'preview',
      branch_id: scope.branchId,
      group_id: d.group_id ?? null,
    };
    const previewRunId = '00000000-0000-0000-0000-000000000000';
    const recovery = (await loanTablesReady(req.db))
      ? await resolveRecovery(req.db, tenantId, previewRunId, scope.branchIds,
          { from: run.period_start, to: run.period_end })
      : null;
    const hrPolicy = await loadHrPolicy(req.db, tenantId);
    const otByUser = await rederiveOvertime(
      req.db, tenantId, scope.branchIds, run.period_start, run.period_end,
      hrPolicy.overtime_threshold_min
    );
    const computed = await computeRunLines(
      req.db, tenantId, run, scope.branchIds, new Map(), recovery, hrPolicy, otByUser
    );
    const lines = computed.lines.map(({ user_id, line }) => ({ user_id, ...line }));
    const totals = {
      employee_count: lines.length,
      gross_earnings: round2(lines.reduce((s, l) => s + Number(l.gross_earnings || 0), 0)),
      net_payable: round2(lines.reduce((s, l) => s + Number(l.net_payable || 0), 0)),
      excluded_count: computed.excluded.length,
      excluded: computed.excluded,
    };
    return res.json({ run, lines, totals, excluded: computed.excluded });
  } catch (e) {
    if (e && e.status === 422) return res.status(422).json(payrollGateBody(e));
    return next(e);
  }
});

router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  if (d.period_end < d.period_start) return res.status(400).json({ error: 'invalid_date_range' });
  const spanMs = Date.UTC(+d.period_end.slice(0, 4), +d.period_end.slice(5, 7) - 1, +d.period_end.slice(8, 10))
    - Date.UTC(+d.period_start.slice(0, 4), +d.period_start.slice(5, 7) - 1, +d.period_start.slice(8, 10));
  if (spanMs / 86400000 + 1 > RUN_MAX_SPAN_DAYS) return res.status(400).json({ error: 'range_too_large' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const scope = await resolveRunScope(req, d.branch_id ?? null);
    if (scope.error) return res.status(scope.status).json({ error: scope.error });
    if (!(await selectedGroupExists(req.db, tenantId, d.group_id ?? null))) {
      return res.status(400).json({ error: 'invalid_payroll_group' });
    }

    // The Day-1 partial-unique indexes (uq_payroll_runs_open + …_allbranch) enforce "one open run per
    // window" — a duplicate (draft/finalized, same period × branch, incl. the NULL-branch all-branch
    // case) hits a 23505 → clean 409 (Risk H-NULLBR-1). No advisory lock (mirrors salaryStructures).
    const ins = await req.db.query(
      `INSERT INTO anvatrix.payroll_runs
         (tenant_id, period_start, period_end, type, status, branch_id, group_id, created_by)
       VALUES ($1,$2,$3,$4,'draft',$5,$6,$7)
       RETURNING id`,
      [tenantId, d.period_start, d.period_end, d.type ?? null, scope.branchId, d.group_id ?? null, req.auth.userId]
    );
    const run = await fetchRun(req.db, tenantId, ins.rows[0].id);
    return res.status(201).json({ run, lines: [] });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'run_exists_for_period' });
    return next(e);
  }
});

// ── POST /v1/payroll-runs/:id/recompute  (idempotent while draft) ───────────────────
router.post('/:id/recompute', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id, { forUpdate: true });
    if (!run) return res.status(404).json({ error: 'not_found' });
    // D5.4 — recompute is structurally gated to draft so a finalized/paid line is NEVER recomputed.
    if (run.status !== 'draft') return res.status(409).json({ error: 'run_locked' });

    // The run's own scope (a stored branch_id) re-derives the branchIds; an all-branch run (NULL)
    // fans out over every in-scope branch — but a manager run was created scoped, so its
    // stored branch_id is their branch (the resolver below re-asserts the scope from the token too).
    let branchIds;
    if (run.branch_id) {
      branchIds = [run.branch_id];
    } else {
      const scope = await resolveRunScope(req, null);
      if (scope.error) return res.status(scope.status).json({ error: scope.error });
      branchIds = scope.branchIds;
    }

    const inputFingerprintBefore = await payrollInputFingerprint(
      req.db, tenantId, run, branchIds
    );

    const prior = await existingOverrides(req.db, id);
    // D7 — resolve the proposed loan installment + arrears payout from the schedule, reading
    // "outstanding − already-recovered-by-THIS-run" so the delete+reinsert recompute is idempotent
    // (no double-deduct on re-run). Skipped entirely if the Day-7 tables aren't migrated yet (→ 0).
    const recovery = (await loanTablesReady(req.db))
      ? await resolveRecovery(req.db, tenantId, id, branchIds,
          { from: run.period_start, to: run.period_end })
      : null;
    // D9 — tenant OT/comp-off policy + RE-DERIVED OT minutes (raw punches + tenant threshold, R5) so a
    // mid-month threshold change is consistent for the whole run (no 30-vs-60 blend).
    const hrPolicy = await loadHrPolicy(req.db, tenantId);
    const otByUser = await rederiveOvertime(
      req.db, tenantId, branchIds, run.period_start, run.period_end, hrPolicy.overtime_threshold_min
    );
    const computed = await computeRunLines(req.db, tenantId, run, branchIds, prior, recovery, hrPolicy, otByUser);
    const inputFingerprintAfter = await payrollInputFingerprint(
      req.db, tenantId, run, branchIds
    );
    if (inputFingerprintAfter !== inputFingerprintBefore) {
      return res.status(409).json({ error: 'payroll_inputs_changed_retry_recompute' });
    }
    const totals = await persistLines(
      req.db, tenantId, id, computed, inputFingerprintAfter
    );

    const fresh = await fetchRun(req.db, tenantId, id);
    const lines = await fetchLines(req.db, id);
    return res.json({ run: fresh, lines, totals, excluded: computed.excluded });
  } catch (e) {
    if (e && e.status === 422) return res.status(422).json(payrollGateBody(e));
    return next(e);
  }
});

// ── GET /v1/payroll-runs ─────────────────────────────────────────────────────────────
router.put('/:id/employees/:userId/adjustments', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    const { id, userId } = req.params;
    if (!UUID_RE.test(id) || !UUID_RE.test(userId)) {
      return res.status(400).json({ error: 'invalid_id' });
    }
    const parsed = adjustmentWriteSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const tenantId = req.auth.tenantId;
    try {
      const v2 = await payrollV2TablesReady(req.db);
      if (!v2.adjustments) return res.status(503).json({ error: 'adjustments_not_migrated' });
      const run = await fetchRun(req.db, tenantId, id, { forUpdate: true });
      if (!run) return res.status(404).json({ error: 'not_found' });
      if (run.status !== 'draft') return res.status(409).json({ error: 'run_locked' });
      const line = (await req.db.query(
        `SELECT 1 FROM anvatrix.payroll_run_lines
          WHERE tenant_id = $1 AND run_id = $2 AND user_id = $3`,
        [tenantId, id, userId]
      )).rows[0];
      if (!line) return res.status(404).json({ error: 'employee_not_in_run' });

      // PUT is replacement semantics. Upsert retained kinds first so their
      // original created_by/created_at survive; delete only omitted kinds.
      const existingRows = (await req.db.query(
        `SELECT kind, amount, reason
           FROM anvatrix.payroll_run_adjustments
          WHERE tenant_id=$1 AND run_id=$2 AND user_id=$3
          ORDER BY kind FOR UPDATE`,
        [tenantId, id, userId]
      )).rows;
      const existingByKind = new Map(existingRows.map((row) => [row.kind, row]));

      for (const a of parsed.data.adjustments) {
        // eslint-disable-next-line no-await-in-loop
        await req.db.query(
          `INSERT INTO anvatrix.payroll_run_adjustments
             (tenant_id, run_id, user_id, kind, amount, reason, created_by, updated_by)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$7)
           ON CONFLICT (run_id, user_id, kind)
           DO UPDATE SET amount = EXCLUDED.amount, reason = EXCLUDED.reason,
                         updated_by = EXCLUDED.updated_by, updated_at = now()`,
          [tenantId, id, userId, a.kind, a.amount, a.reason, req.auth.userId]
        );
        const old = existingByKind.get(a.kind);
        if (v2.adjustmentEvents && (!old
          || Number(old.amount) !== Number(a.amount) || old.reason !== a.reason)) {
          // eslint-disable-next-line no-await-in-loop
          await req.db.query(
            `INSERT INTO anvatrix.payroll_run_adjustment_events
               (tenant_id,run_id,user_id,kind,action,old_amount,old_reason,
                new_amount,new_reason,actor_id)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
            [tenantId, id, userId, a.kind, old ? 'update' : 'create',
              old ? old.amount : null, old ? old.reason : null,
              a.amount, a.reason, req.auth.userId]
          );
        }
      }
      const requestedKinds = parsed.data.adjustments.map((a) => a.kind);
      const omittedRows = existingRows.filter((row) => !requestedKinds.includes(row.kind));
      if (v2.adjustmentEvents) {
        for (const old of omittedRows) {
          // eslint-disable-next-line no-await-in-loop
          await req.db.query(
            `INSERT INTO anvatrix.payroll_run_adjustment_events
               (tenant_id,run_id,user_id,kind,action,old_amount,old_reason,actor_id)
             VALUES ($1,$2,$3,$4,'delete',$5,$6,$7)`,
            [tenantId, id, userId, old.kind, old.amount, old.reason, req.auth.userId]
          );
        }
      }
      await req.db.query(
        `DELETE FROM anvatrix.payroll_run_adjustments
          WHERE tenant_id=$1 AND run_id=$2 AND user_id=$3
            AND NOT (kind = ANY($4::text[]))`,
        [tenantId, id, userId, requestedKinds]
      );
      await req.db.query(
        `UPDATE anvatrix.payroll_runs
            SET totals = COALESCE(totals, '{}'::jsonb)
                         || '{"recompute_required":true}'::jsonb,
                updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [tenantId, id]
      );
      const loaded = await loadAdjustmentsByUser(
        req.db, tenantId, id, true, v2.adjustmentEvents
      );
      const current = loaded.get(userId) || { rows: [], events: [] };
      return res.json({ adjustments: current.rows, adjustment_audit: current.events });
    } catch (e) { return next(e); }
  });

router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const {
    status,
    period_start_from: periodStartFrom,
    period_start_to: periodStartTo,
    module: payrollModule,
    group_scope: groupScope,
    page,
    limit,
  } = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const where = ['tenant_id = $1'];
    const params = [tenantId];
    if (status) { params.push(status); where.push(`status = $${params.length}`); }
    if (periodStartFrom) {
      params.push(periodStartFrom);
      where.push(`period_start >= $${params.length}::date`);
    }
    if (periodStartTo) {
      params.push(periodStartTo);
      where.push(`period_start <= $${params.length}::date`);
    }
    if (payrollModule) {
      params.push(payrollModule.toLowerCase());
      where.push(
        `lower(COALESCE(NULLIF(BTRIM(type), ''), 'Monthly Payroll')) = $${params.length}`
      );
    }
    if (groupScope === 'group_scoped') {
      where.push('group_id IS NOT NULL');
    } else if (groupScope === 'all_branches') {
      where.push('group_id IS NULL AND branch_id IS NULL');
    } else if (groupScope === 'branch') {
      where.push('group_id IS NULL AND branch_id IS NOT NULL');
    }
    // A manager sees ONLY their own branch's runs — never an all-branch (NULL) run,
    // which carries other branches' employees + org-wide totals (owner's rule:
    // "bs uski assigned branch ka").
    if (req.auth.role === 'manager') {
      if (req.auth.branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      params.push(req.auth.branchId);
      where.push(`branch_id = $${params.length}`);
    }
    const countResult = await req.db.query(
      `SELECT count(*)::int AS total FROM anvatrix.payroll_runs
        WHERE ${where.join(' AND ')}`,
      params
    );
    const listParams = [...params, limit, (page - 1) * limit];
    const { rows } = await req.db.query(
      `SELECT ${RUN_COLS} FROM anvatrix.payroll_runs
        WHERE ${where.join(' AND ')}
        ORDER BY period_end DESC, period_start DESC,
                 COALESCE(finalized_at, created_at) DESC, id DESC
        LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
      listParams
    );
    return res.json({
      data: rows,
      page,
      limit,
      total: Number(countResult.rows[0].total),
    });
  } catch (e) { return next(e); }
});

// ── GET /v1/payroll-runs/:id  (run + lines; post-finalize reads = persisted columns + snapshot) ──
router.get('/:id', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (req.auth.role === 'manager') {
      if (req.auth.branchId == null) return res.status(404).json({ error: 'not_found' });
      // Only their OWN branch's run — an all-branch (NULL) run is 404 for a manager
      // too (they must never see other branches' pay, even the aggregate totals).
      if (run.branch_id !== req.auth.branchId) return res.status(404).json({ error: 'not_found' });
    }
    // D5.4 IMMUTABILITY: lines are read STRAIGHT from the persisted columns + snapshot — NEVER a live
    // computePayrollLine. A group edited after finalize cannot change a finalized line here.
    // A manager may open an all-branch run (it's in their list + shows aggregate
    // totals by design), but must only see their OWN branch's employee lines —
    // never other branches' per-employee net pay.
    const lines = await fetchLines(req.db, id, {
      branchId: req.auth.role === 'manager' ? req.auth.branchId : null,
    });
    return res.json({ run, lines });
  } catch (e) { return next(e); }
});

// ── POST /v1/payroll-runs/:id/finalize  (draft → finalized; LOCK + write per-line snapshot) ──────
router.post('/:id/finalize', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id, { forUpdate: true });
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status === 'finalized') return res.status(409).json({ error: 'already_finalized' });
    if (run.status !== 'draft') return res.status(409).json({ error: 'run_locked' }); // paid

    // Never lock a current/future wage period while attendance can still change.
    // Preview/recompute remain available throughout the month.
    const periodOpen = (await req.db.query(
      'SELECT ($1::date >= CURRENT_DATE) AS open', [run.period_end]
    )).rows[0].open;
    if (periodOpen) return res.status(409).json({ error: 'payroll_period_not_closed' });

    const totals = run.totals && typeof run.totals === 'object' ? run.totals : {};
    if (!totals.recomputed_at || totals.recompute_required === true) {
      return res.status(409).json({ error: 'recompute_required' });
    }
    if (Number(totals.employee_count) <= 0) {
      return res.status(409).json({ error: 'no_payroll_lines' });
    }
    // A calculation made while the wage period was still open cannot be the
    // closing calculation. Require one recompute after the period boundary.
    const recomputedAt = Date.parse(totals.recomputed_at);
    const closeBoundary = Date.parse(`${run.period_end}T00:00:00Z`) + 86400000;
    if (!Number.isFinite(recomputedAt) || recomputedAt < closeBoundary) {
      return res.status(409).json({ error: 'recompute_required_after_period_close' });
    }

    if (!totals.input_fingerprint) {
      return res.status(409).json({ error: 'recompute_required' });
    }
    let branchIds;
    if (run.branch_id) {
      branchIds = [run.branch_id];
    } else {
      const scope = await resolveRunScope(req, null);
      if (scope.error) return res.status(scope.status).json({ error: scope.error });
      branchIds = scope.branchIds;
    }
    const currentInputFingerprint = await payrollInputFingerprint(
      req.db, tenantId, run, branchIds
    );
    if (currentInputFingerprint !== totals.input_fingerprint) {
      await req.db.query(
        `UPDATE anvatrix.payroll_runs
            SET totals = COALESCE(totals,'{}'::jsonb)
                         || '{"recompute_required":true}'::jsonb,
                updated_at = now()
          WHERE tenant_id=$1 AND id=$2 AND status='draft'`,
        [tenantId, id]
      );
      return res.status(409).json({ error: 'recompute_required' });
    }

    // The snapshot is written at COMPUTE (persistLines). Finalize FREEZES the run + records who/when;
    // it does NOT recompute (so finalize captures exactly what the admin reviewed). Guard against a
    // snapshot-less line (a draft that was never recomputed) so the immutability invariant holds.
    const empty = (await req.db.query(
      'SELECT 1 FROM anvatrix.payroll_run_lines WHERE run_id = $1 AND (snapshot IS NULL OR snapshot = \'{}\'::jsonb) LIMIT 1',
      [id]
    )).rowCount;
    if (empty) return res.status(409).json({ error: 'recompute_required' });

    const upd = await req.db.query(
      `UPDATE anvatrix.payroll_runs
          SET status = 'finalized', finalized_by = $3, finalized_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'draft'
        RETURNING id`,
      [tenantId, id, req.auth.userId]
    );
    if (upd.rowCount === 0) return res.status(409).json({ error: 'run_locked' }); // lost a race
    const fresh = await fetchRun(req.db, tenantId, id);
    const lines = await fetchLines(req.db, id);
    return res.json({ run: fresh, lines });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'run_exists_for_period' });
    return next(e);
  }
});

// ── POST /v1/payroll-runs/:id/definalize  (finalized → draft; paid → 409 already_paid) ───────────
router.post('/:id/definalize', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status === 'paid') return res.status(409).json({ error: 'already_paid' }); // IRREVERSIBLE
    if (run.status !== 'finalized') return res.status(409).json({ error: 'not_finalized' });

    await req.db.query(
      `UPDATE anvatrix.payroll_runs
          SET status = 'draft', finalized_by = NULL, finalized_at = NULL, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'finalized'`,
      [tenantId, id]
    );
    const fresh = await fetchRun(req.db, tenantId, id);
    const lines = await fetchLines(req.db, id);
    return res.json({ run: fresh, lines });
  } catch (e) { return next(e); }
});

// ── POST /v1/payroll-runs/:id/pay  (finalized → paid; draft → 409 not_finalized; IRREVERSIBLE) ───
router.post('/:id/pay', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status === 'paid') return res.status(409).json({ error: 'already_paid' });
    if (run.status !== 'finalized') return res.status(409).json({ error: 'not_finalized' });

    // Read-only preflight before the guarded status flip. Older finalized runs
    // may predate the recompute-time assignment gate, so pay re-validates the
    // effective COMP_OFF assignment and balance readiness.
    const compoffPlan = await prepareCompoffCredits(req.db, tenantId, run);

    // The status flip is GUARDED on status='finalized' — only the txn that wins this UPDATE proceeds
    // to debit the ledger, so a concurrent double-pay can't both reach the ledger. tenantContext
    // COMMITs the WHOLE thing (status + ledger) together or ROLLBACKs all of it on any error.
    const flip = await req.db.query(
      `UPDATE anvatrix.payroll_runs
          SET status = 'paid', paid_by = $3, paid_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'finalized'
        RETURNING id`,
      [tenantId, id, req.auth.userId]
    );
    if (flip.rowCount === 0) return res.status(409).json({ error: 'not_finalized' }); // lost the race

    // D7 — debit the loan/arrears ledger ONLY at this `pay` transition (the one irreversible hop), in
    // the SAME txn, idempotently keyed (loan_id, run_id) / (arrears_id, run_id). Reads the FROZEN
    // per-line recovery_applied breakdown off the snapshot (never a live recompute). The ledger INSERT
    // is ON CONFLICT DO NOTHING — only when a row was actually inserted (xmax-tagged) do we debit the
    // source, so a re-pay / overlapping run can NEVER double-deduct. Skipped if Day-7 not migrated.
    if (await loanTablesReady(req.db)) {
      await applyRecoveryLedger(req.db, tenantId, id);
    }

    // D9.3 — credit COMP_OFF leave balances from the frozen per-line counts, in the SAME guarded txn.
    // The XOR (cash vs credit) was decided in the engine at compute; here we only materialize the
    // credit. Readiness/assignment was preflighted before the status flip.
    await applyCompoffCredits(req.db, tenantId, compoffPlan);

    const fresh = await fetchRun(req.db, tenantId, id);
    const lines = await fetchLines(req.db, id);
    return res.json({ run: fresh, lines });
  } catch (e) {
    if (e && e.status === 409) return res.status(409).json(payrollGateBody(e));
    return next(e);
  }
});

// ── GET /v1/payroll-runs/:id/payout.csv  (Risk M-PAYOUT-1 — the bank-transfer sheet) ─────────────
// A minimal payout artifact handed to the bank: name, bank A/C, IFSC, net_payable per finalized line.
// Allowed only on a LOCKED run (finalized/paid) — a draft's numbers can still change. FROZEN read:
// net_payable comes STRAIGHT off the persisted line column (D5.4/L-IMMUT-1), never a recompute. NOTE
// (M-PAYOUT-1): other_deductions/extras are OWNER-ENTERED line overrides; loan_recovery/arrears_paid are
// the Phase-4 Day-7 COMPUTED recovery dimension (frozen into the line + snapshot at finalize). net_payable
// already nets all of them, so the bank sheet stays a single frozen column read.
// Declared as the literal `/:id/payout.csv` (matched ahead of nothing ambiguous; :id is a UUID).
const csvCell = (v) => {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;            // §7.10 formula-injection guard
  if (/[",\r\n]/.test(s)) s = `"${s.replace(/"/g, '""')}"`;
  return s;
};
const csvLine = (arr) => arr.map(csvCell).join(',');

router.get('/:id/payout.csv', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const run = await fetchRun(req.db, tenantId, id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status !== 'finalized' && run.status !== 'paid') {
      return res.status(409).json({ error: 'not_finalized' });
    }
    // FROZEN read: persisted net_payable + the employee's bank fields (live identifiers). Ordered by
    // name for a human-readable bank sheet. user_id may be NULL on an offboarded line → skipped.
    const { rows } = await req.db.query(
      `SELECT u.name, u.emp_code, u.bank_account_no, u.bank_ifsc, u.bank_holder_name, l.net_payable
         FROM anvatrix.payroll_run_lines l
         JOIN anvatrix.users u ON u.id = l.user_id AND u.tenant_id = $1
        WHERE l.run_id = $2 AND l.tenant_id = $1 AND l.user_id IS NOT NULL
        ORDER BY u.name ASC, u.id ASC`,
      [tenantId, id]
    );
    const lines = [csvLine(['Employee Name', 'Employee Code', 'Account Holder', 'Bank A/C No', 'IFSC', 'Net Payable'])];
    for (const r of rows) {
      lines.push(csvLine([
        r.name || '', r.emp_code || '', r.bank_holder_name || '',
        r.bank_account_no || '', r.bank_ifsc || '', Number(r.net_payable || 0).toFixed(2),
      ]));
    }
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', `attachment; filename="payout-${run.period_start}.csv"`);
    return res.send(`﻿${lines.join('\r\n')}`); // BOM → Excel reads UTF-8
  } catch (e) { return next(e); }
});

module.exports = router;
// Test seam — expose the OT re-derivation helper so a test can assert an auto-closed ABSENT day
// contributes ZERO overtime (the phantom-OT regression guard). Not used by the mounted route.
module.exports.rederiveOvertime = rederiveOvertime;
module.exports.isCanonicalCompoffType = isCanonicalCompoffType;
module.exports.isCanonicalCompoffAssignment = isCanonicalCompoffAssignment;
