// ============================================================================
// Anvatrix AI CRM — Employee loans / advances CRUD  (HRMS Phase 4 · Day 7 · §5.8 item 17 · R3)
// ============================================================================
//   GET    /v1/loans?user_id=&status=   list loans (manager-tier; LEFT JOIN users for identity)
//   POST   /v1/loans                    record a loan/advance (admin-tier; seeds outstanding=principal)
//   PATCH  /v1/loans/:id                changed-fields-only edit installment/status/reason (admin-tier)
//   GET    /v1/loans/:id/logs           the recovery-applications ledger for this loan (manager-tier)
//
// MODEL — one row per granted loan/advance (backend/db/migrate-employee-loans.sql). The FROZEN Phase-3
// engine recovers it in installments at the monthly run; `outstanding` is the running balance and is the
// ONLY engine-owned money column — debited solely at the run `pay` transition (keyed (loan_id, run_id)).
// This route NEVER does money math and NEVER client-sets principal/outstanding/total_debit; it only
// records the loan-of-record + the per-run installment the engine proposes (admin-overridable per run).
//
// SCOPING — reads are manager-tier; a manager sees ONLY their own branch's employees' loans
// (force-scoped, a crafted ?user_id can't widen it). WRITES are admin-tier. tenantContext RLS already
// fences cross-tenant; the branch filter is the in-tenant narrowing for managers.
//
// HARD DEP — Day 7 owns the DDL (migrate-employee-loans.sql), applied BY HAND by the owner. Until then
// every handler 503s `not_migrated` via the to_regclass gate and the suite self-skips (mirrors
// payrollRuns.js / attendancePermissions.js).

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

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

const listSchema = z.object({
  user_id: z.string().uuid().optional(),
  status: z.enum(['active', 'closed', 'cancelled']).optional(),
});

const createSchema = z
  .object({
    user_id: z.string().uuid(),
    principal: z.coerce.number().min(0).max(99999999),
    installment: z.coerce.number().min(0).max(99999999).default(0),
    reason: z.string().trim().max(500).nullable().optional(),
    disbursed_on: isoDate.nullable().optional(),
  })
  .strict();

// changed-fields-only PATCH (§2.8). principal/outstanding/total_debit are engine-owned — NOT here.
const patchSchema = z
  .object({
    installment: z.coerce.number().min(0).max(99999999).optional(),
    status: z.enum(['active', 'closed', 'cancelled']).optional(),
    reason: z.string().trim().max(500).nullable().optional(),
  })
  .strict()
  .refine((o) => Object.keys(o).length > 0, 'empty_patch');

// True once Day-7's migration has run by hand (mirrors payrollRuns.loanTablesReady).
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_loans') AS t");
  return rows[0] && rows[0].t != null;
}

const LOAN_COLS = `el.id, el.tenant_id, el.user_id, el.principal, el.installment, el.total_debit,
  el.outstanding, el.status, el.reason,
  to_char(el.disbursed_on,'YYYY-MM-DD') AS disbursed_on,
  el.created_at, el.updated_at,
  u.name AS employee_name, u.emp_code, b.name AS branch_name`;

// Fetch one loan (tenant-scoped + identity-joined), enforcing the manager branch scope. Returns the
// row or null (→ 404; never a cross-branch probe — a manager out of scope sees not_found).
async function fetchScopedLoan(req, id) {
  const { tenantId, role, branchId } = req.auth;
  const params = [tenantId, id];
  let branchFilter = '';
  if (role === 'manager') {
    if (branchId == null) return { error: 'no_branch_assigned' };
    params.push(branchId);
    branchFilter = `AND u.branch_id = $${params.length}`;
  }
  const { rows } = await req.db.query(
    `SELECT ${LOAN_COLS}
       FROM anvatrix.employee_loans el
       LEFT JOIN anvatrix.users u    ON u.id = el.user_id AND u.tenant_id = el.tenant_id
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = el.tenant_id
      WHERE el.tenant_id = $1 AND el.id = $2 ${branchFilter}`,
    params
  );
  return rows[0] ? { loan: rows[0] } : { error: 'not_found' };
}

// ── GET /v1/loans  (manager-tier list) ───────────────────────────────────────────────
router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const { user_id, status } = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const where = ['el.tenant_id = $1'];
    const params = [tenantId];
    if (user_id) { params.push(user_id); where.push(`el.user_id = $${params.length}`); }
    if (status) { params.push(status); where.push(`el.status = $${params.length}`); }
    // A manager sees ONLY their own branch's employees' loans (force-scoped).
    if (req.auth.role === 'manager') {
      if (req.auth.branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      params.push(req.auth.branchId);
      where.push(`u.branch_id = $${params.length}`);
    }
    const { rows } = await req.db.query(
      `SELECT ${LOAN_COLS}
         FROM anvatrix.employee_loans el
         LEFT JOIN anvatrix.users u    ON u.id = el.user_id AND u.tenant_id = el.tenant_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = el.tenant_id
        WHERE ${where.join(' AND ')}
        ORDER BY el.created_at DESC, el.id DESC`,
      params
    );
    return res.json({ data: rows });
  } catch (e) { return next(e); }
});

// ── POST /v1/loans  (admin-tier; seeds outstanding = principal, status = active) ──────
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    // The target employee must exist in-tenant AND (for a manager-created loan — not allowed at
    // admin tier, but the check keeps the user-in-tenant invariant) be reachable. Admin tier: any
    // in-tenant active-or-inactive user. RLS already fences cross-tenant.
    const emp = (await req.db.query(
      'SELECT id FROM anvatrix.users WHERE id = $1 AND tenant_id = $2',
      [d.user_id, tenantId]
    )).rows[0];
    if (!emp) return res.status(404).json({ error: 'employee_not_found' });

    // outstanding seeds to principal; total_debit 0; status active — all engine-owned, NEVER client-set.
    const ins = await req.db.query(
      `INSERT INTO anvatrix.employee_loans
         (tenant_id, user_id, principal, installment, total_debit, outstanding, status, reason, disbursed_on, created_by)
       VALUES ($1,$2,$3,$4,0,$3,'active',$5,$6,$7)
       RETURNING id`,
      [tenantId, d.user_id, d.principal, d.installment, d.reason ?? null, d.disbursed_on ?? null, req.auth.userId]
    );
    const r = await fetchScopedLoan(req, ins.rows[0].id);
    return res.status(201).json({ loan: r.loan });
  } catch (e) { return next(e); }
});

// ── PATCH /v1/loans/:id  (admin-tier; changed-fields-only) ────────────────────────────
router.patch('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const existing = (await req.db.query(
      'SELECT id FROM anvatrix.employee_loans WHERE tenant_id = $1 AND id = $2',
      [tenantId, id]
    )).rows[0];
    if (!existing) return res.status(404).json({ error: 'not_found' });

    const sets = [];
    const params = [tenantId, id];
    if (d.installment !== undefined) { params.push(d.installment); sets.push(`installment = $${params.length}`); }
    if (d.status !== undefined) { params.push(d.status); sets.push(`status = $${params.length}`); }
    if (d.reason !== undefined) { params.push(d.reason); sets.push(`reason = $${params.length}`); }
    sets.push('updated_at = now()');
    await req.db.query(
      `UPDATE anvatrix.employee_loans SET ${sets.join(', ')} WHERE tenant_id = $1 AND id = $2`,
      params
    );
    const r = await fetchScopedLoan(req, id);
    return res.json({ loan: r.loan });
  } catch (e) { return next(e); }
});

// ── GET /v1/loans/:id/logs  (manager-tier; the recovery-applications ledger, newest first) ──
router.get('/:id/logs', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const scoped = await fetchScopedLoan(req, id);
    if (scoped.error) {
      const code = scoped.error === 'no_branch_assigned' ? 400 : 404;
      return res.status(code).json({ error: scoped.error });
    }
    const { rows } = await req.db.query(
      `SELECT lra.id, lra.amount, lra.run_id, lra.applied_at,
              to_char(r.period_start,'YYYY-MM-DD') AS period_start,
              to_char(r.period_end,'YYYY-MM-DD')   AS period_end,
              r.status AS run_status
         FROM anvatrix.loan_recovery_applications lra
         LEFT JOIN anvatrix.payroll_runs r ON r.id = lra.run_id AND r.tenant_id = lra.tenant_id
        WHERE lra.tenant_id = $1 AND lra.loan_id = $2
        ORDER BY lra.applied_at DESC, lra.id DESC`,
      [tenantId, id]
    );
    return res.json({ data: rows });
  } catch (e) { return next(e); }
});

module.exports = router;
