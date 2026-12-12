// ============================================================================
// Anvatrix AI CRM — Employee arrears (back-pay owed) CRUD  (HRMS Phase 4 · Day 7 · §5.8 item 17 · R3)
// ============================================================================
//   GET    /v1/arrears?user_id=&status=  list arrears (manager-tier; LEFT JOIN users for identity)
//   POST   /v1/arrears                   record arrears owed (admin-tier; seeds outstanding=amount_created)
//   PATCH  /v1/arrears/:id               changed-fields-only edit amount_created/status/reason (admin-tier)
//   GET    /v1/arrears/:id/logs          the payout ledger for this arrears (manager-tier)
//
// MODEL — one row per arrears owed to an employee (backend/db/migrate-employee-arrears.sql). The FROZEN
// Phase-3 engine PAYS it through the run as a typed earning (arrears_paid); `outstanding` (= created −
// paid) is the running balance and is the ONLY engine-owned money column — bumped solely at the run
// `pay` transition (keyed (arrears_id, run_id)). This route NEVER does money math and NEVER client-sets
// amount_paid/outstanding; editing amount_created re-seeds outstanding (only while still unpaid).
//
// Sibling of loans.js — same admin-tier write / manager-tier read rules, same branch force-scope.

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
  status: z.enum(['pending', 'paid', 'cancelled']).optional(),
});

const createSchema = z
  .object({
    user_id: z.string().uuid(),
    amount_created: z.coerce.number().min(0).max(99999999),
    reason: z.string().trim().max(500).nullable().optional(),
    effective_on: isoDate.nullable().optional(),
  })
  .strict();

// changed-fields-only PATCH (§2.8). amount_paid/outstanding are engine-owned — NOT here. Editing
// amount_created re-seeds outstanding (handled below, only while still pending/unpaid).
const patchSchema = z
  .object({
    amount_created: z.coerce.number().min(0).max(99999999).optional(),
    status: z.enum(['pending', 'paid', 'cancelled']).optional(),
    reason: z.string().trim().max(500).nullable().optional(),
  })
  .strict()
  .refine((o) => Object.keys(o).length > 0, 'empty_patch');

async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_arrears') AS t");
  return rows[0] && rows[0].t != null;
}

const ARR_COLS = `ea.id, ea.tenant_id, ea.user_id, ea.amount_created, ea.amount_paid, ea.outstanding,
  ea.status, ea.reason,
  to_char(ea.effective_on,'YYYY-MM-DD') AS effective_on,
  ea.created_at, ea.updated_at,
  u.name AS employee_name, u.emp_code, b.name AS branch_name`;

async function fetchScopedArrears(req, id) {
  const { tenantId, role, branchId } = req.auth;
  const params = [tenantId, id];
  let branchFilter = '';
  if (role === 'manager') {
    if (branchId == null) return { error: 'no_branch_assigned' };
    params.push(branchId);
    branchFilter = `AND u.branch_id = $${params.length}`;
  }
  const { rows } = await req.db.query(
    `SELECT ${ARR_COLS}
       FROM anvatrix.employee_arrears ea
       LEFT JOIN anvatrix.users u    ON u.id = ea.user_id AND u.tenant_id = ea.tenant_id
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = ea.tenant_id
      WHERE ea.tenant_id = $1 AND ea.id = $2 ${branchFilter}`,
    params
  );
  return rows[0] ? { arrears: rows[0] } : { error: 'not_found' };
}

// ── GET /v1/arrears  (manager-tier list) ──────────────────────────────────────────────
router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const { user_id, status } = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const where = ['ea.tenant_id = $1'];
    const params = [tenantId];
    if (user_id) { params.push(user_id); where.push(`ea.user_id = $${params.length}`); }
    if (status) { params.push(status); where.push(`ea.status = $${params.length}`); }
    if (req.auth.role === 'manager') {
      if (req.auth.branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      params.push(req.auth.branchId);
      where.push(`u.branch_id = $${params.length}`);
    }
    const { rows } = await req.db.query(
      `SELECT ${ARR_COLS}
         FROM anvatrix.employee_arrears ea
         LEFT JOIN anvatrix.users u    ON u.id = ea.user_id AND u.tenant_id = ea.tenant_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = ea.tenant_id
        WHERE ${where.join(' AND ')}
        ORDER BY ea.created_at DESC, ea.id DESC`,
      params
    );
    return res.json({ data: rows });
  } catch (e) { return next(e); }
});

// ── POST /v1/arrears  (admin-tier; seeds outstanding = amount_created, status = pending) ──
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const emp = (await req.db.query(
      'SELECT id FROM anvatrix.users WHERE id = $1 AND tenant_id = $2',
      [d.user_id, tenantId]
    )).rows[0];
    if (!emp) return res.status(404).json({ error: 'employee_not_found' });

    // outstanding seeds to amount_created; amount_paid 0; status pending — engine-owned, NOT client-set.
    const ins = await req.db.query(
      `INSERT INTO anvatrix.employee_arrears
         (tenant_id, user_id, amount_created, amount_paid, outstanding, status, reason, effective_on, created_by)
       VALUES ($1,$2,$3,0,$3,'pending',$4,$5,$6)
       RETURNING id`,
      [tenantId, d.user_id, d.amount_created, d.reason ?? null, d.effective_on ?? null, req.auth.userId]
    );
    const r = await fetchScopedArrears(req, ins.rows[0].id);
    return res.status(201).json({ arrears: r.arrears });
  } catch (e) { return next(e); }
});

// ── PATCH /v1/arrears/:id  (admin-tier; changed-fields-only) ──────────────────────────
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
      'SELECT amount_paid, status FROM anvatrix.employee_arrears WHERE tenant_id = $1 AND id = $2',
      [tenantId, id]
    )).rows[0];
    if (!existing) return res.status(404).json({ error: 'not_found' });

    const sets = [];
    const params = [tenantId, id];
    if (d.amount_created !== undefined) {
      // Re-seed outstanding (= new created − already-paid) since the engine owns amount_paid. Reject a
      // shrink below what's already been paid out (would force a negative outstanding the CHECK rejects).
      const paid = Number(existing.amount_paid) || 0;
      if (d.amount_created < paid) return res.status(409).json({ error: 'below_paid' });
      params.push(d.amount_created); sets.push(`amount_created = $${params.length}`);
      params.push(d.amount_created - paid); sets.push(`outstanding = $${params.length}`);
    }
    if (d.status !== undefined) { params.push(d.status); sets.push(`status = $${params.length}`); }
    if (d.reason !== undefined) { params.push(d.reason); sets.push(`reason = $${params.length}`); }
    sets.push('updated_at = now()');
    await req.db.query(
      `UPDATE anvatrix.employee_arrears SET ${sets.join(', ')} WHERE tenant_id = $1 AND id = $2`,
      params
    );
    const r = await fetchScopedArrears(req, id);
    return res.json({ arrears: r.arrears });
  } catch (e) { return next(e); }
});

// ── GET /v1/arrears/:id/logs  (manager-tier; the payout ledger, newest first) ─────────
router.get('/:id/logs', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const scoped = await fetchScopedArrears(req, id);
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
        WHERE lra.tenant_id = $1 AND lra.arrears_id = $2
        ORDER BY lra.applied_at DESC, lra.id DESC`,
      [tenantId, id]
    );
    return res.json({ data: rows });
  } catch (e) { return next(e); }
});

module.exports = router;
