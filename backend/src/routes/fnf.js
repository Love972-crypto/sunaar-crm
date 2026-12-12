// ============================================================================
// Anvatrix AI CRM — Full-&-Final (FnF) settlement engine (HRMS Phase 4 · Day 8 · §5.8 item 17 · R15)
// ============================================================================
//   POST   /v1/fnf                  create a DRAFT settlement for an employee (admin-tier)
//   POST   /v1/fnf/:id/recompute    (re)resolve inputs + compute every line, IDEMPOTENT while draft (admin)
//   GET    /v1/fnf                  list settlements (manager-tier)
//   GET    /v1/fnf/:id              one settlement (manager-tier)
//   POST   /v1/fnf/:id/finalize     draft → finalized + freeze dues/recoveries snapshot (admin)
//   POST   /v1/fnf/:id/definalize   finalized → draft (409 already_paid if paid) (admin)
//   POST   /v1/fnf/:id/pay          finalized → paid + ACCELERATE the loan ledger (admin, IRREVERSIBLE)
//
// FnF is its OWN immutable draft → finalized → paid artifact (mirrors a payroll_run — the document an
// exiting employee is most likely to contest). It nets the SIX v1 components (earned salary + leave
// encashment + arrears − full outstanding loan − notice recovery − statutory). Gratuity is DEFERRED.
//
// REUSE, DO NOT DUPLICATE THE ENGINE (R15 / Day-plan Day 8 step 3):
//   • earned_salary is read FROZEN off a FINALIZED payroll_run_line (the DOJ/last-working-day clip +
//     LOP proration are already baked in by the Phase-3 run — never re-run the engine here).
//   • the money maths live in the PURE services/fnfSettlement.computeFnf (exhaustively unit-tested).
//   • statutory uses the SAME services/statutory/{epf,esi,pt} the run engine uses.
// This route only RESOLVES inputs (the source run line, the encashable leave balances, the outstanding
// loans/arrears, the PT slabs) and PERSISTS the result. NO money math here (mirrors payrollRuns.js).
//
// IMMUTABILITY (matches the run, application-gated — NO DB trigger, R-DECISION): recompute is gated to
// status='draft'; finalize freezes the dues/recoveries/recovery_applied JSONB; ALL post-finalize reads
// consume ONLY the frozen JSONB + net_settled. `paid` is IRREVERSIBLE and is the ONLY hop that debits
// the loan ledger — accelerating the FULL outstanding balance, in the SAME txn, idempotently (the
// status='finalized'→'paid' guarded flip means only the winning txn ever reaches the ledger).
//
// HARD DEP — Day 7 (loan/arrears + the shared loan_recovery_applications ledger) + the Day-8 migrations
// (fnf_settlements + the is_encashable leave_types flag), applied BY HAND by the owner. Until then every
// handler 503s `not_migrated` (the to_regclass gate); the integration suite self-skips.

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { computeFnf } = require('../services/fnfSettlement');
const assetFnf = require('../services/assetFnf');
const { round2 } = require('../services/statutory/money');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');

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

const isoDate = z.string().regex(DATE_RE).refine((v) => {
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}, 'invalid_date');

const createSchema = z
  .object({
    user_id: z.string().uuid(),
    last_working_day: isoDate,
    source_run_id: z.string().uuid().nullable().optional(), // the finalized run the earned salary comes from
    notice_recovery: z.coerce.number().min(0).max(99999999).optional(),
  })
  .strict();

// recompute may carry a fresh notice_recovery + an explicit source_run_id override (admin re-points it).
const recomputeSchema = z
  .object({
    source_run_id: z.string().uuid().nullable().optional(),
    notice_recovery: z.coerce.number().min(0).max(99999999).optional(),
  })
  .strict();

const listSchema = z.object({
  status: z.enum(['draft', 'finalized', 'paid']).optional(),
  q: z.string().trim().min(1).max(120).optional(),
  // 16-Jul-2026 owner order: per-column identity funnels — each an
  // independent case-insensitive contains-match on ONE atomic column (`q` still ORs
  // across name/code). Applied before the COUNT and the page query.
  emp_code: z.string().trim().min(1).max(60).optional(),
  name: z.string().trim().min(1).max(120).optional(),
  last_working_from: isoDate.optional(),
  last_working_to: isoDate.optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
}).strict().superRefine((value, ctx) => {
  if (value.last_working_from && value.last_working_to
      && value.last_working_from > value.last_working_to) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['last_working_to'],
      message: 'last_working_to must not precede last_working_from',
    });
  }
});

// f.-qualified: the LIST query joins users u, where a bare `id`/`tenant_id`/`created_at`
// is ambiguous (500 "column reference id is ambiguous" — found by the manager-list test).
// The un-joined fetch aliases its table to f so ONE column list serves both.
const FNF_COLS = `f.id, f.tenant_id, f.user_id, f.source_run_id,
  to_char(f.last_working_day,'YYYY-MM-DD') AS last_working_day,
  f.dues, f.recoveries, f.recovery_applied, f.net_settled, f.status, f.notice_recovery,
  f.finalized_by, f.finalized_at, f.paid_by, f.paid_at, f.created_by, f.created_at, f.updated_at`;

// True once the Day-8 fnf_settlements migration has been applied by hand.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.fnf_settlements') AS t");
  return rows[0] && rows[0].t != null;
}
// True once the Day-7 loan/arrears tables exist (the recovery dimension). When FALSE the FnF still
// settles earned salary + encashment + statutory; loan/arrears components stay 0 (pre-migration parity).
async function loanTablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_loans') AS t");
  return rows[0] && rows[0].t != null;
}
// True once the is_encashable leave_types flag exists (the Day-8 leave migration). When FALSE encashment
// is 0 (a pre-flag tenant encashes nothing — back-compat).
async function encashableColReady(db) {
  const { rows } = await db.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types' AND column_name='is_encashable'`
  );
  return rows.length > 0;
}

async function fetchFnf(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${FNF_COLS} FROM anvatrix.fnf_settlements f WHERE f.tenant_id = $1 AND f.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// A manager may only act within their own branch's employees. Returns the employee row (with
// branch_id + the profile fields FnF needs) or null when out of scope (→ 404, never cross-branch probe).
async function fetchScopedEmployee(req, userId) {
  const { tenantId, role, branchId: authBranchId } = req.auth;
  const params = [tenantId, userId];
  let branchFilter = '';
  if (role === 'manager') {
    if (authBranchId == null) return { error: 'no_branch_assigned' };
    params.push(authBranchId);
    branchFilter = `AND u.branch_id = $${params.length}`;
  }
  const { rows } = await req.db.query(
    `SELECT u.id AS user_id, u.name, u.emp_code, u.branch_id, u.monthly_salary,
            u.pf_applicable, u.esi_applicable, u.gender,
            to_char(u.date_of_leaving,'YYYY-MM-DD') AS date_of_leaving,
            COALESCE(u.payroll_group_id, b.payroll_group_id) AS resolved_group_id,
            g.config AS group_config,
            UPPER(NULLIF(TRIM(b.state), '')) AS pt_state
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
       LEFT JOIN anvatrix.payroll_groups g
              ON g.id = COALESCE(u.payroll_group_id, b.payroll_group_id) AND g.tenant_id = u.tenant_id
      WHERE u.tenant_id = $1 AND u.id = $2 ${branchFilter}`,
    params
  );
  return rows[0] ? { employee: rows[0] } : { error: 'employee_not_found' };
}

// PT slabs for a state (latest set effective on/before today) — mirrors payrollRuns.loadPtSlabs.
async function loadPtSlabs(db, stateCode) {
  const { rows } = await db.query(
    `SELECT state_code, gender, income_from, income_to, monthly_tax, special_month, special_month_tax
       FROM anvatrix.professional_tax_slabs
      WHERE state_code = $1
        AND effective_from = (
          SELECT max(effective_from) FROM anvatrix.professional_tax_slabs
           WHERE state_code = $1 AND effective_from <= CURRENT_DATE
        )
      ORDER BY gender, income_from`,
    [stateCode]
  );
  return rows;
}

// Map the stored payroll_groups.config JSONB to the flat statutory toggle shape (mirrors
// payrollRuns.toEngineGroupConfig but only the statutory keys FnF needs).
function statutoryFlags(cfg) {
  const st = (cfg && cfg.statutory) || {};
  return {
    pf_enabled: st.pf_enabled,
    esi_enabled: st.esi_enabled,
    pt_enabled: st.pt_enabled,
    apply_pf_ceiling: st.pf_apply_wage_ceiling,
  };
}

// Resolve EVERY FnF input for an employee from the DB (NO money math) and run the pure computeFnf.
// Returns { result, source_run_id } or { error } (e.g. no finalized source run line). The earned salary
// + the daily wage + the EPF/ESI bases are read FROZEN off a finalized run line's snapshot.
async function resolveAndCompute(req, settlement, employee, opts) {
  const { tenantId } = req.auth;
  const db = req.db;
  const noticeRecovery = opts.notice_recovery != null
    ? Number(opts.notice_recovery)
    : Number(settlement.notice_recovery) || 0;

  // 1) The FROZEN earned-salary source: a FINALIZED (or paid) run line for this employee. Prefer the
  //    explicit source_run_id; else the most recent finalized/paid run line. The clip + LOP are baked in.
  let sourceRunId = opts.source_run_id !== undefined ? opts.source_run_id : settlement.source_run_id;
  let lineParams = [tenantId, employee.user_id];
  let runFilter = `AND r.status IN ('finalized','paid')`;
  if (sourceRunId) {
    lineParams.push(sourceRunId);
    runFilter = `AND r.id = $3 AND r.status IN ('finalized','paid')`;
  }
  const { rows: lineRows } = await db.query(
    `SELECT l.run_id, l.earned_wages, l.net_payable, l.daily_wage, l.snapshot
       FROM anvatrix.payroll_run_lines l
       JOIN anvatrix.payroll_runs r ON r.id = l.run_id AND r.tenant_id = l.tenant_id
      WHERE l.tenant_id = $1 AND l.user_id = $2 ${runFilter}
      ORDER BY r.period_end DESC, r.finalized_at DESC NULLS LAST
      LIMIT 1`,
    lineParams
  );
  const line = lineRows[0];
  if (!line) return { error: 'no_finalized_run_line' };
  sourceRunId = line.run_id;

  const snap = line.snapshot || {};
  // Earned salary for FnF = the line's EARNED wages (the pro-rated base for this exit period). The daily
  // wage + the EPF/ESI bases come FROZEN off the snapshot so FnF statutory matches the run's basis.
  const earnedSalary = Number(line.earned_wages) || 0;
  const dailyWage = Number(line.daily_wage) || (snap && Number(snap.daily_wage)) || 0;
  const epfWage = snap && snap.pf_wage_earned != null ? Number(snap.pf_wage_earned) : 0;
  const esiWageFull = snap && snap.esi_gross_full != null ? Number(snap.esi_gross_full) : 0;
  const esiWageEarned = snap && snap.esi_gross_earned != null ? Number(snap.esi_gross_earned) : esiWageFull;
  const ptGross = snap && snap.pt_gross_full != null ? Number(snap.pt_gross_full) : (Number(employee.monthly_salary) || 0);

  // 2) Encashable leave balances — closing balance of every is_encashable PAID leave type, latest FY.
  //    Skipped (→ no encashment) when the is_encashable flag column isn't migrated yet (back-compat).
  let encashableBalances = [];
  if (await encashableColReady(db)) {
    const { rows: bal } = await db.query(
      `SELECT lt.key, lt.name, lb.closing
         FROM anvatrix.leave_balances lb
         JOIN anvatrix.leave_types lt ON lt.id = lb.leave_type_id AND lt.tenant_id = lb.tenant_id
        WHERE lb.tenant_id = $1 AND lb.user_id = $2
          AND lt.is_encashable = TRUE AND lt.is_paid = TRUE
          AND lb.fy_start_date = (
            SELECT max(fy_start_date) FROM anvatrix.leave_balances
             WHERE tenant_id = $1 AND user_id = $2
          )`,
      [tenantId, employee.user_id]
    );
    encashableBalances = bal.map((b) => ({ key: b.key, name: b.name, closing: Number(b.closing) || 0 }));
  }

  // 3) Outstanding loans (FULL balance each, accelerated) + arrears — only when Day-7 is migrated.
  let loans = [];
  let arrearsOutstanding = 0;
  if (await loanTablesReady(db)) {
    const { rows: loanRows } = await db.query(
      `SELECT id AS loan_id, outstanding FROM anvatrix.employee_loans
        WHERE tenant_id = $1 AND user_id = $2 AND status = 'active' AND outstanding > 0
        ORDER BY created_at ASC`,
      [tenantId, employee.user_id]
    );
    loans = loanRows.map((l) => ({ loan_id: l.loan_id, outstanding: Number(l.outstanding) || 0 }));
    const { rows: arrRows } = await db.query(
      `SELECT COALESCE(SUM(outstanding), 0) AS total FROM anvatrix.employee_arrears
        WHERE tenant_id = $1 AND user_id = $2 AND status = 'pending'`,
      [tenantId, employee.user_id]
    );
    arrearsOutstanding = Number(arrRows[0].total) || 0;
  }

  // 4) PT slabs for the employee's branch state (special-month aware via the last-working-day month).
  let ptSlabs = [];
  if (employee.pt_state) ptSlabs = await loadPtSlabs(db, employee.pt_state);
  const month = Number(settlement.last_working_day.slice(5, 7));

  const flags = statutoryFlags(employee.group_config);
  let result = computeFnf({
    earnedSalary,
    dailyWage,
    encashableBalances,
    arrearsOutstanding,
    loans,
    noticeRecovery,
    statutory: {
      epf_wage: epfWage,
      esi_wage_full: esiWageFull,
      esi_wage_earned: esiWageEarned,
      pt_gross: ptGross,
      gender: employee.gender || 'all',
      pf_enabled: flags.pf_enabled,
      esi_enabled: flags.esi_enabled,
      pt_enabled: flags.pt_enabled,
      pf_applicable: employee.pf_applicable,
      esi_applicable: employee.esi_applicable,
      apply_pf_ceiling: flags.apply_pf_ceiling,
      ptSlabs,
      month,
    },
  });

  // Asset recovery is deliberately applied after every existing FnF recovery.
  // It consumes only the remaining non-negative settlement amount and freezes
  // every eligible recovery id/revision/outstanding balance for drift checks.
  result = await assetFnf.augmentComputedResult(
    db, tenantId, employee.user_id, result,
  );

  return { result, source_run_id: sourceRunId, notice_recovery: round2(noticeRecovery) };
}

// Persist a computed FnF into its row (draft only — finalize freezes whatever is persisted here).
async function persistCompute(db, tenantId, id, computed) {
  await db.query(
    `UPDATE anvatrix.fnf_settlements
        SET dues = $3::jsonb, recoveries = $4::jsonb, recovery_applied = $5::jsonb,
            net_settled = $6, notice_recovery = $7, source_run_id = $8, updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND status = 'draft'`,
    [
      tenantId, id,
      JSON.stringify(computed.result.dues),
      JSON.stringify(computed.result.recoveries),
      JSON.stringify(computed.result.recovery_applied || {}),
      computed.result.net_settled,
      computed.notice_recovery,
      computed.source_run_id,
    ]
  );
}

// ── D7 ledger acceleration — runs ONCE at the FnF `paid` transition, in the request txn ──────────────
// Reads the settlement's FROZEN recovery_applied.loans (the per-loan accelerated shares) and debits each
// active loan by its frozen amount, then closes it (FnF recovers the FULL balance). Idempotency: the
// status='finalized'→'paid' guarded flip means ONLY the winning txn reaches here, so the debit happens
// exactly once per settlement; GREATEST(0, …) keeps outstanding non-negative even on an unexpected
// re-entry. The shared loan_recovery_applications ledger row is written with run_id = NULL (FnF has no
// payroll run) for the audit trail — the FnF status guard, not the (loan_id, run_id) index, is the fence.
async function accelerateLoans(db, tenantId, settlementId) {
  const { rows } = await db.query(
    'SELECT user_id, recovery_applied FROM anvatrix.fnf_settlements WHERE id = $1 AND tenant_id = $2',
    [settlementId, tenantId]
  );
  const s = rows[0];
  if (!s) return;
  const applied = (s.recovery_applied && s.recovery_applied.loans) || [];
  for (const ln of applied) {
    if (!ln.loan_id || !(Number(ln.amount) > 0)) continue;
    // QA-FIX (finding 2 — FnF double-recovery vs a concurrent regular run): the frozen amount was
    // captured at FnF FINALIZE off the THEN-live outstanding. Between finalize and pay a regular run's
    // pay can debit the same loan, so the frozen figure may now exceed what's actually owed. CLAMP the
    // debit (and the audit/ledger row) to the LIVE outstanding read FOR UPDATE inside this txn, so we
    // can never debit more than is owed (total_debit can never exceed principal) and the employee is
    // never double-deducted. Lock the row first so a concurrent run can't race the read.
    const live = (await db.query(
      `SELECT outstanding FROM anvatrix.employee_loans
        WHERE tenant_id = $1 AND id = $2 FOR UPDATE`,
      [tenantId, ln.loan_id]
    )).rows[0];
    if (!live) continue; // loan vanished (cancelled/deleted) — nothing to accelerate.
    const liveOutstanding = Number(live.outstanding) || 0;
    const amount = round2(Math.min(Number(ln.amount), liveOutstanding));
    if (!(amount > 0)) continue; // already fully recovered by a run in the offboarding window.
    // Audit ledger row (run_id NULL — this is an FnF acceleration, not a run recovery). The FnF status
    // guard already guarantees once-only, so a plain INSERT is safe inside the guarded txn. Amount is the
    // CLAMPED debit, so the ledger reconciles to the true recovered total.
    await db.query(
      `INSERT INTO anvatrix.loan_recovery_applications (tenant_id, loan_id, run_id, user_id, amount)
         VALUES ($1, $2, NULL, $3, $4)`,
      [tenantId, ln.loan_id, s.user_id, amount]
    );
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
}

// ── POST /v1/fnf  (create a DRAFT settlement) ────────────────────────────────────────
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const emp = await fetchScopedEmployee(req, d.user_id);
    if (emp.error) {
      const code = emp.error === 'no_branch_assigned' ? 400 : 404;
      return res.status(code).json({ error: emp.error });
    }
    // The partial-unique uq_fnf_settlements_open_user (one OPEN settlement per employee) makes a second
    // open draft/finalized FnF a 23505 → clean 409.
    const ins = await req.db.query(
      `INSERT INTO anvatrix.fnf_settlements
         (tenant_id, user_id, source_run_id, last_working_day, notice_recovery, status, created_by)
       VALUES ($1,$2,$3,$4,$5,'draft',$6)
       RETURNING id`,
      [tenantId, d.user_id, d.source_run_id ?? null, d.last_working_day, d.notice_recovery ?? 0, req.auth.userId]
    );
    const fnf = await fetchFnf(req.db, tenantId, ins.rows[0].id);
    return res.status(201).json({ fnf });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'open_settlement_exists' });
    return next(e);
  }
});

// ── POST /v1/fnf/:id/recompute  (idempotent while draft) ─────────────────────────────
router.post('/:id/recompute', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = recomputeSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const settlement = await fetchFnf(req.db, tenantId, id);
    if (!settlement) return res.status(404).json({ error: 'not_found' });
    if (settlement.status !== 'draft') return res.status(409).json({ error: 'fnf_locked' });
    if (settlement.user_id == null) return res.status(409).json({ error: 'employee_removed' });

    const emp = await fetchScopedEmployee(req, settlement.user_id);
    if (emp.error) {
      const code = emp.error === 'no_branch_assigned' ? 400 : 404;
      return res.status(code).json({ error: emp.error });
    }
    const computed = await resolveAndCompute(req, settlement, emp.employee, parsed.data);
    if (computed.error) return res.status(409).json({ error: computed.error });

    await persistCompute(req.db, tenantId, id, computed);
    const fresh = await fetchFnf(req.db, tenantId, id);
    return res.json({ fnf: fresh });
  } catch (e) { return next(e); }
});

// ── GET /v1/fnf ──────────────────────────────────────────────────────────────────────
router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const { status, q, emp_code: empCode, name, last_working_from: lastWorkingFrom,
    last_working_to: lastWorkingTo, page, limit } = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const where = ['f.tenant_id = $1'];
    const params = [tenantId];
    if (status) { params.push(status); where.push(`f.status = $${params.length}`); }
    if (q) {
      params.push(q.toLowerCase());
      where.push(`(
        position($${params.length} in lower(COALESCE(u.name, ''))) > 0
        OR position($${params.length} in lower(COALESCE(u.emp_code, ''))) > 0
      )`);
    }
    // Per-column identity funnels (16-Jul-2026): independent contains predicates that
    // AND with each other and with `q` — applied before BOTH the COUNT and the page rows.
    // COALESCE because u is LEFT JOINed (a settlement can outlive its user row).
    if (empCode) {
      params.push(`%${empCode}%`);
      where.push(`COALESCE(u.emp_code, '') ILIKE $${params.length}`);
    }
    if (name) {
      params.push(`%${name}%`);
      where.push(`COALESCE(u.name, '') ILIKE $${params.length}`);
    }
    if (lastWorkingFrom) {
      params.push(lastWorkingFrom);
      where.push(`f.last_working_day >= $${params.length}::date`);
    }
    if (lastWorkingTo) {
      params.push(lastWorkingTo);
      where.push(`f.last_working_day <= $${params.length}::date`);
    }
    // A manager sees only their own branch's employees' settlements.
    if (req.auth.role === 'manager') {
      if (req.auth.branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      params.push(req.auth.branchId);
      where.push(`u.branch_id = $${params.length}`);
    }
    const fromWhere = `FROM anvatrix.fnf_settlements f
      LEFT JOIN anvatrix.users u ON u.id = f.user_id AND u.tenant_id = f.tenant_id
      WHERE ${where.join(' AND ')}`;
    const countResult = await req.db.query(
      `SELECT count(*)::int AS total ${fromWhere}`,
      params
    );
    const listParams = [...params, limit, (page - 1) * limit];
    const { rows } = await req.db.query(
      `SELECT ${FNF_COLS}, u.name AS employee_name, u.emp_code
         ${fromWhere}
        ORDER BY f.created_at DESC, f.id DESC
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

// ── GET /v1/fnf/:id  (frozen read post-finalize: dues/recoveries/net straight off the row) ──
router.get('/:id', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const fnf = await fetchFnf(req.db, tenantId, id);
    if (!fnf) return res.status(404).json({ error: 'not_found' });
    if (req.auth.role === 'manager') {
      // Confirm the settlement's employee is in the manager's branch (404 otherwise — no cross-branch probe).
      if (req.auth.branchId == null) return res.status(404).json({ error: 'not_found' });
      if (fnf.user_id != null) {
        const ok = (await req.db.query(
          'SELECT 1 FROM anvatrix.users WHERE id = $1 AND tenant_id = $2 AND branch_id = $3',
          [fnf.user_id, tenantId, req.auth.branchId]
        )).rowCount;
        if (!ok) return res.status(404).json({ error: 'not_found' });
      }
    }
    return res.json({ fnf });
  } catch (e) { return next(e); }
});

// ── POST /v1/fnf/:id/finalize  (draft → finalized; freeze the snapshot) ──────────────
router.post('/:id/finalize', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const fnf = await fetchFnf(req.db, tenantId, id);
    if (!fnf) return res.status(404).json({ error: 'not_found' });
    if (fnf.status === 'finalized') return res.status(409).json({ error: 'already_finalized' });
    if (fnf.status !== 'draft') return res.status(409).json({ error: 'fnf_locked' }); // paid

    // Guard against finalizing a never-recomputed settlement (empty dues) so the immutability invariant
    // holds — a finalized FnF must carry the frozen figures the admin reviewed.
    const dues = Array.isArray(fnf.dues) ? fnf.dues : [];
    if (dues.length === 0) return res.status(409).json({ error: 'recompute_required' });

    if (fnf.user_id == null) return res.status(409).json({ error: 'employee_removed' });
    const outstandingAssets = await assetFnf.outstandingClearance(req.db, tenantId, fnf.user_id);
    if (outstandingAssets.length > 0) {
      return res.status(409).json({
        error: 'asset_clearance_required',
        assignments: outstandingAssets,
      });
    }
    if (!(await assetFnf.snapshotIsCurrent(
      req.db, tenantId, fnf.user_id, fnf.recovery_applied,
    ))) {
      return res.status(409).json({ error: 'asset_recovery_recompute_required' });
    }

    const upd = await req.db.query(
      `UPDATE anvatrix.fnf_settlements
          SET status = 'finalized', finalized_by = $3, finalized_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'draft'
        RETURNING id`,
      [tenantId, id, req.auth.userId]
    );
    if (upd.rowCount === 0) return res.status(409).json({ error: 'fnf_locked' }); // lost a race
    const fresh = await fetchFnf(req.db, tenantId, id);
    return res.json({ fnf: fresh });
  } catch (e) { return next(e); }
});

// ── POST /v1/fnf/:id/definalize  (finalized → draft; paid → 409 already_paid) ────────
router.post('/:id/definalize', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const fnf = await fetchFnf(req.db, tenantId, id);
    if (!fnf) return res.status(404).json({ error: 'not_found' });
    if (fnf.status === 'paid') return res.status(409).json({ error: 'already_paid' }); // IRREVERSIBLE
    if (fnf.status !== 'finalized') return res.status(409).json({ error: 'not_finalized' });

    await req.db.query(
      `UPDATE anvatrix.fnf_settlements
          SET status = 'draft', finalized_by = NULL, finalized_at = NULL, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'finalized'`,
      [tenantId, id]
    );
    const fresh = await fetchFnf(req.db, tenantId, id);
    return res.json({ fnf: fresh });
  } catch (e) { return next(e); }
});

// ── POST /v1/fnf/:id/pay  (finalized → paid; ACCELERATE loans; IRREVERSIBLE) ─────────
router.post('/:id/pay', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const fnf = await fetchFnf(req.db, tenantId, id);
    if (!fnf) return res.status(404).json({ error: 'not_found' });
    if (fnf.status === 'paid') return res.status(409).json({ error: 'already_paid' });
    if (fnf.status !== 'finalized') return res.status(409).json({ error: 'not_finalized' });

    // The status flip is GUARDED on status='finalized' — only the txn that wins it proceeds to debit the
    // loan ledger, so a concurrent double-pay can't both accelerate. tenantContext COMMITs the WHOLE
    // thing (status + ledger) together or ROLLBACKs all of it on any error.
    const flip = await req.db.query(
      `UPDATE anvatrix.fnf_settlements
          SET status = 'paid', paid_by = $3, paid_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'finalized'
        RETURNING id`,
      [tenantId, id, req.auth.userId]
    );
    if (flip.rowCount === 0) return res.status(409).json({ error: 'not_finalized' }); // lost the race

    // Accelerate the FULL outstanding loan via the Day-7 ledger ONLY at this irreversible hop. Skipped
    // when Day-7 isn't migrated (recovery_applied is empty then anyway).
    if (await loanTablesReady(req.db)) {
      await accelerateLoans(req.db, tenantId, id);
    }
    await assetFnf.applyPaidRecoveries(req.db, tenantId, id, req.auth.userId);

    const fresh = await fetchFnf(req.db, tenantId, id);
    return res.json({ fnf: fresh });
  } catch (e) { return next(e); }
});

module.exports = router;
