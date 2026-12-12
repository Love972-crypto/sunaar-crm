// ============================================================================
// Holiday calendar — company-wide / per-branch holiday CRUD  (§7.16 · Sprint 13, Day 64)
// ============================================================================
// Built on the Day-61 schema (anvatrix.holidays, two PARTIAL unique indexes:
// uq_holidays_company WHERE branch_id IS NULL, uq_holidays_branch WHERE branch_id IS NOT NULL).
// A brand-new route mounted at /v1/holidays. Mirrors the branches CRUD shape: own rate
// limiters, authRequired + tenantContext (RLS pins every row to the caller's tenant), zod
// schemas, requireRole gates. holidays is ALREADY in db/rls.sql's loop (Day 61) — no rls change.
//
// Day 64 is READ-TIME — holidays are config rows; the attendance calendar/summary/roster JOIN
// them at query time. NO synthetic attendance_records rows are written here (creating/deleting a
// holiday only changes what those reads compute).
//
// total_days on an already-approved leave is FROZEN at request time — deleting or editing a
// holiday does NOT retroactively recompute leave balances (intentional; the snapshot stands).
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

// OWN limiters — readLimiter/writeLimiter are module-local in attendance.js/leave.js (not
// exported). `config.isTest ? 100000 : N` so the suite's burst of HTTP calls never trips them.
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Canonical RFC-4122 8-4-4-4-12 — a loose /[0-9a-f-]{36}/ would let junk through into a PG
// uuid cast (22P02 → noisy 500) instead of a clean 400 invalid_id. (Mirrors branches.js.)
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// date is to_char'd back to a plain string so node-pg's Date object never leaks into JSON.
const HOLIDAY_COLS = `id, tenant_id, branch_id,
  to_char(date, 'YYYY-MM-DD') AS date,
  name, type, is_paid, created_at, updated_at`;

const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'expected YYYY-MM-DD');

const createSchema = z.object({
  date: ymd,
  name: z.string().trim().min(1).max(120),
  // `type` is recorded for reference; restricted/optional quota rules arrive with payroll — no
  // behavioural difference in V1 (every type is just a non-working / paid-flag day for now).
  type: z.enum(['gazetted', 'restricted', 'optional']).default('gazetted'),
  is_paid: z.boolean().default(true),
  branch_id: z.string().uuid().nullable().optional(), // null/omitted = company-wide
}).strict();

// PATCH: name/type/is_paid only. `date` is IMMUTABLE — a date change is semantically a
// delete + recreate (it moves the row into a different uniqueness slot), so it is NOT editable
// here; the client deletes the old row and POSTs a new one. branch_id is likewise fixed.
const patchSchema = z.object({
  name: z.string().trim().min(1).max(120),
  type: z.enum(['gazetted', 'restricted', 'optional']),
  is_paid: z.boolean(),
}).partial().strict();

const listSchema = z.object({
  branch_id: z.string().uuid().optional(),
  year: z.string().regex(/^\d{4}$/, 'expected YYYY').optional(),
  month: z.string().regex(/^\d{4}-\d{2}$/, 'expected YYYY-MM').optional(),
}).strict();

async function fetchHoliday(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${HOLIDAY_COLS} FROM anvatrix.holidays WHERE tenant_id = $1 AND id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// ── GET /v1/holidays  (list, optionally scoped to a branch + a year/month) ──────────
// A manager is FORCE-scoped to their own branch (a client-supplied branch_id is
// ignored), mirroring the corrections/leave branch-force pattern → 400 no_branch_assigned
// if they have none. When a branch is in scope, rows are returned via the OR form
// `(branch_id IS NULL OR branch_id = $branch)` — NEVER `=` alone, which would hide every
// company-wide holiday (e.g. Diwali) from a branch view.
router.get('/', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const { year, month } = parsed.data;
    const { tenantId, role, branchId } = req.auth;

    // Resolve the branch in scope: a manager is pinned to their own branch (their
    // client value is ignored); admins/super_admins may pass ?branch_id to scope, else see all.
    let scopeBranch = null;
    if (role === 'manager') {
      if (branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      scopeBranch = branchId;
    } else {
      scopeBranch = parsed.data.branch_id ?? null;
    }

    const where = ['tenant_id = $1'];
    const params = [tenantId];
    if (scopeBranch != null) {
      // branch-specific OR company-wide — the OR keeps Diwali (branch_id NULL) visible.
      params.push(scopeBranch);
      where.push(`(branch_id IS NULL OR branch_id = $${params.length})`);
    }
    if (year) {
      params.push(year);
      where.push(`EXTRACT(YEAR FROM date)::text = $${params.length}`);
    }
    if (month) {
      params.push(month);
      where.push(`to_char(date, 'YYYY-MM') = $${params.length}`);
    }

    try {
      const { rows } = await req.db.query(
        `SELECT ${HOLIDAY_COLS} FROM anvatrix.holidays
          WHERE ${where.join(' AND ')}
          ORDER BY date ASC`,
        params
      );
      return res.json({ holidays: rows });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/holidays  (create) ─────────────────────────────────────────────────────
router.post('/', writeLimiter, authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;
    const branchId = data.branch_id ?? null;

    try {
      // Serialize concurrent creates of the SAME (tenant, date, scope) so two requests can't
      // both pass the pre-check and double-insert. The scope key folds company-vs-branch in so
      // a company-wide and a branch-specific holiday on the same date don't block each other.
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
        [`holiday:${tenantId}:${data.date}:${branchId ?? 'company'}`]);

      // PRE-CHECK → clean 409. `(branch_id IS NULL) = ($3 IS NULL)` pins the comparison to the
      // SAME scope (company-wide vs this branch); the trailing OR then matches the row in scope.
      const dup = await req.db.query(
        `SELECT 1 FROM anvatrix.holidays
          WHERE tenant_id = $1 AND date = $2::date
            AND (branch_id IS NULL) = ($3::uuid IS NULL)
            AND (branch_id IS NULL OR branch_id = $3)
          LIMIT 1`,
        [tenantId, data.date, branchId]
      );
      if (dup.rowCount > 0) return res.status(409).json({ error: 'holiday_already_exists' });

      const ins = await req.db.query(
        `INSERT INTO anvatrix.holidays (tenant_id, branch_id, date, name, type, is_paid)
         VALUES ($1, $2, $3::date, $4, $5, $6) RETURNING id`,
        [tenantId, branchId, data.date, data.name, data.type, data.is_paid]
      );
      const holiday = await fetchHoliday(req.db, tenantId, ins.rows[0].id);
      return res.status(201).json({ holiday });
    } catch (e) {
      // Backstop for the lock-gap / cross-connection race: the partial unique index fires a
      // 23505. e.constraint on a partial index is unreliable (it can be empty), so DON'T switch
      // on it — both indexes mean the same thing here: a holiday already exists for this slot.
      if (e.code === '23505') return res.status(409).json({ error: 'holiday_already_exists' });
      return next(e);
    }
  });

// ── PATCH /v1/holidays/:id  (name / type / is_paid — date is immutable) ──────────────
router.patch('/:id', writeLimiter, authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });

    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;

    const sets = ['updated_at = now()'];
    const params = [];
    for (const [col, val] of Object.entries(data)) {
      params.push(val);
      sets.push(`${col} = $${params.length}`);
    }
    // Only updated_at staged → nothing to change.
    if (params.length === 0) return res.status(400).json({ error: 'empty_patch' });

    params.push(tenantId, id);
    try {
      const upd = await req.db.query(
        `UPDATE anvatrix.holidays SET ${sets.join(', ')}
          WHERE tenant_id = $${params.length - 1} AND id = $${params.length}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) return res.status(404).json({ error: 'not_found' });
      const holiday = await fetchHoliday(req.db, tenantId, id);
      return res.json({ holiday });
    } catch (e) {
      return next(e);
    }
  });

// ── DELETE /v1/holidays/:id ──────────────────────────────────────────────────────────
// A pure config delete — NO attendance-row cleanup (Day 64 is read-time, so removing the row
// just stops it appearing in the calendar/summary). Approved-leave balances stay frozen.
router.delete('/:id', writeLimiter, authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const del = await req.db.query(
        `DELETE FROM anvatrix.holidays WHERE tenant_id = $1 AND id = $2 RETURNING id`,
        [tenantId, id]
      );
      if (del.rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ ok: true });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
