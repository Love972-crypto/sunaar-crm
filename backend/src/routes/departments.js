// ============================================================================
// Anvatrix AI CRM — Department endpoints  (apptask Day 29 T1 · §7.13)
// ============================================================================
//   GET    /v1/departments       list (+ branch filter / search / active) → +branch_name +head_name +employee_count
//   GET    /v1/departments/:id   one department + its assigned (active) employees
//   POST   /v1/departments       create (name, branch_id, head_user_id?)
//   PATCH  /v1/departments/:id   partial update (whitelisted columns)
//   DELETE /v1/departments/:id   DEACTIVATE (is_active=false) — guarded if active users assigned
//
// A department belongs to ONE branch. Mirrors the branch CRUD: READS = manager-tier,
// WRITES = admin-tier; RLS (tenantContext) pins every row to the caller's tenant.
// NO MIGRATION — departments already exist in db/schema.sql + are RLS-enabled.

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const DEPT_COLS = `d.id, d.tenant_id, d.branch_id, d.name, d.head_user_id, d.is_active, d.created_at,
  b.name AS branch_name,
  h.name AS head_name,
  (SELECT count(*)::int FROM anvatrix.users u
     WHERE u.tenant_id = d.tenant_id AND u.department_id = d.id AND u.is_active
       AND u.role <> 'super_admin') AS employee_count`;
const DEPT_FROM = `FROM anvatrix.departments d
  LEFT JOIN anvatrix.branches b ON b.tenant_id = d.tenant_id AND b.id = d.branch_id
  LEFT JOIN anvatrix.users   h ON h.tenant_id = d.tenant_id AND h.id = d.head_user_id`;

const createSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    branch_id: z.string().uuid(),
    head_user_id: z.string().uuid().nullable().optional(),
    is_active: z.boolean().optional(),
  })
  .strict();

const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    branch_id: z.string().uuid(),
    head_user_id: z.string().uuid().nullable(),
    is_active: z.boolean(),
  })
  .partial()
  .strict();

const listSchema = z.object({
  branch_id: z.string().uuid().optional(),
  search: z.string().trim().min(1).max(120).optional(),
  active: z.enum(['true', 'false']).optional(),
  head_state: z.enum(['assigned', 'unassigned']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

// A branch_id MUST be an ACTIVE branch of THIS tenant (clean 400 vs an FK 500 / a
// cross-tenant leak). A head_user_id, if given, must be an active user of the tenant.
async function branchValid(db, tenantId, branchId) {
  const r = await db.query(
    `SELECT 1 FROM anvatrix.branches WHERE tenant_id = $1 AND id = $2 AND is_active LIMIT 1`,
    [tenantId, branchId]
  );
  return r.rowCount > 0;
}
async function userValid(db, tenantId, userId) {
  const r = await db.query(
    `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND is_active LIMIT 1`,
    [tenantId, userId]
  );
  return r.rowCount > 0;
}
// A department head, if given, must be an ACTIVE user of the tenant who is NOT in a
// DIFFERENT branch (Day-48 — mirrors the UI's same-branch filter; closes a crafted
// POST/PATCH pinning a CROSS-branch head the org chart would then mis-render). A
// branch-UNASSIGNED user is allowed (benign; the UI won't offer them) so a head without a
// branch keeps working — only a head belonging to ANOTHER branch is rejected.
async function headValid(db, tenantId, userId, branchId) {
  const r = await db.query(
    `SELECT 1 FROM anvatrix.users
       WHERE tenant_id = $1 AND id = $2 AND is_active
         AND (branch_id IS NULL OR branch_id = $3) LIMIT 1`,
    [tenantId, userId, branchId]
  );
  return r.rowCount > 0;
}

async function fetchDept(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${DEPT_COLS} ${DEPT_FROM} WHERE d.tenant_id = $1 AND d.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// Active users still assigned to a department — ONE source of truth for the "can't
// retire a department that still has people" invariant (used by DELETE + PATCH).
async function activeUserCount(db, tenantId, deptId) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM anvatrix.users
      WHERE tenant_id = $1 AND department_id = $2 AND is_active`,
    [tenantId, deptId]
  );
  return rows[0].n;
}

// ── GET /v1/departments ──────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const { branch_id, search, active, head_state: headState, page, limit } = parsed.data;

    const where = ['d.tenant_id = $1'];
    const params = [req.auth.tenantId];
    if (branch_id) { params.push(branch_id); where.push(`d.branch_id = $${params.length}`); }
    if (search) {
      params.push(`%${search}%`);
      where.push(`(d.name ILIKE $${params.length}
        OR b.name ILIKE $${params.length}
        OR h.name ILIKE $${params.length})`);
    }
    if (active === 'true') where.push('d.is_active = TRUE');
    else if (active === 'false') where.push('d.is_active = FALSE');
    if (headState === 'assigned') where.push('d.head_user_id IS NOT NULL');
    else if (headState === 'unassigned') where.push('d.head_user_id IS NULL');

    params.push(limit, (page - 1) * limit);
    try {
      const { rows } = await req.db.query(
        `SELECT ${DEPT_COLS}, COUNT(*) OVER() AS total_count ${DEPT_FROM}
          WHERE ${where.join(' AND ')}
          ORDER BY d.is_active DESC, d.name ASC, d.id ASC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
      // D206 - the window count lies on an empty page (total 0 past the last page);
      // fall back to a plain COUNT over the same filter only in that rare case.
      if (rows.length === 0 && page > 1) {
        const { rows: cnt } = await req.db.query(
          `SELECT count(*)::int AS total ${DEPT_FROM} WHERE ${where.join(' AND ')}`,
          params.slice(0, -2)
        );
        total = cnt[0].total;
      }
      const data = rows.map(({ total_count, ...d }) => d); // eslint-disable-line no-unused-vars
      return res.json({ data, page, limit, total });
    } catch (e) {
      return next(e);
    }
  });

// ── GET /v1/departments/:id  (department + its active employees) ──────────────────
router.get('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const department = await fetchDept(req.db, tenantId, id);
      if (!department) return res.status(404).json({ error: 'not_found' });
      const { rows: employees } = await req.db.query(
        `SELECT id, name, email, mobile, role, designation_id, last_login_at
           FROM anvatrix.users
          WHERE tenant_id = $1 AND department_id = $2 AND is_active
            AND role <> 'super_admin'
          ORDER BY name ASC`,
        [tenantId, id]
      );
      return res.json({ department, employees });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/departments ──────────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;
    try {
      if (!(await branchValid(req.db, tenantId, data.branch_id))) {
        return res.status(400).json({ error: 'invalid_branch' });
      }
      if (data.head_user_id &&
          !(await headValid(req.db, tenantId, data.head_user_id, data.branch_id))) {
        return res.status(400).json({ error: 'invalid_head' });
      }
      const cols = ['tenant_id'];
      const vals = ['$1'];
      const params = [tenantId];
      const addP = (c, v) => { params.push(v); cols.push(c); vals.push(`$${params.length}`); };
      addP('name', data.name);
      addP('branch_id', data.branch_id);
      for (const c of ['head_user_id', 'is_active']) {
        if (data[c] !== undefined) addP(c, data[c]);
      }
      const ins = await req.db.query(
        `INSERT INTO anvatrix.departments (${cols.join(', ')}) VALUES (${vals.join(', ')}) RETURNING id`,
        params
      );
      const department = await fetchDept(req.db, tenantId, ins.rows[0].id);
      return res.status(201).json({ department });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── PATCH /v1/departments/:id ──────────────────────────────────────────────────────
router.patch('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;
    try {
      if (data.branch_id && !(await branchValid(req.db, tenantId, data.branch_id))) {
        return res.status(400).json({ error: 'invalid_branch' });
      }
      if (data.head_user_id) {
        // The head must sit in the department's EFFECTIVE branch (the patch's branch_id if
        // present, else the dept's current one) — closes a cross-branch-head PATCH.
        let effBranch = data.branch_id;
        if (!effBranch) {
          const { rows } = await req.db.query(
            `SELECT branch_id FROM anvatrix.departments WHERE tenant_id = $1 AND id = $2`,
            [tenantId, id]
          );
          if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
          effBranch = rows[0].branch_id;
        }
        if (!(await headValid(req.db, tenantId, data.head_user_id, effBranch))) {
          return res.status(400).json({ error: 'invalid_head' });
        }
      } else if (data.branch_id && !Object.prototype.hasOwnProperty.call(data, 'head_user_id')) {
        // F1: a branch change that does NOT also set head_user_id must not strand the dept's
        // EXISTING head in another branch. Re-validate the current head against the NEW branch and
        // reject (admin clears/reassigns the head first) — mirrors the explicit-head guard above.
        const { rows } = await req.db.query(
          `SELECT head_user_id FROM anvatrix.departments WHERE tenant_id = $1 AND id = $2`,
          [tenantId, id]
        );
        if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
        const headId = rows[0].head_user_id;
        if (headId && !(await headValid(req.db, tenantId, headId, data.branch_id))) {
          return res.status(400).json({ error: 'invalid_head' });
        }
      }
      const sets = [];
      const params = [];
      for (const [col, val] of Object.entries(data)) {
        params.push(val);
        sets.push(`${col} = $${params.length}`);
      }
      if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });

      params.push(tenantId, id);
      const tenantIdx = params.length - 1;
      const idIdx = params.length;
      // Deactivating via PATCH honours the SAME guard as DELETE — never strand active
      // users on a retired department. Folded into the WHERE so it's atomic.
      const deactivating = data.is_active === false;
      const guard = deactivating
        ? ` AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $${tenantIdx} AND department_id = $${idIdx} AND is_active)`
        : '';
      const upd = await req.db.query(
        `UPDATE anvatrix.departments SET ${sets.join(', ')}
          WHERE tenant_id = $${tenantIdx} AND id = $${idIdx}${guard}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) {
        if (deactivating) {
          const n = await activeUserCount(req.db, tenantId, id);
          if (n > 0) return res.status(409).json({ error: 'department_has_users', count: n });
        }
        return res.status(404).json({ error: 'not_found' });
      }
      const department = await fetchDept(req.db, tenantId, id);
      return res.json({ department });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── DELETE /v1/departments/:id  (soft DEACTIVATE — reversible) ─────────────────────
// Soft, not hard: a hard DELETE would cascade-drop its designations (schema FK) and
// NULL every user's department_id. Flip is_active=false instead — reversible via
// PATCH {is_active:true}. Guard: refuse while ACTIVE users are still assigned.
router.delete('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const upd = await req.db.query(
        `UPDATE anvatrix.departments SET is_active = FALSE
          WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
            AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $1 AND department_id = $2 AND is_active)
          RETURNING id`,
        [tenantId, id]
      );
      if (upd.rows.length === 0) {
        const n = await activeUserCount(req.db, tenantId, id);
        if (n > 0) return res.status(409).json({ error: 'department_has_users', count: n });
        return res.status(404).json({ error: 'not_found' });
      }
      (req.log || console).info?.({ departmentId: id, by: req.auth.userId }, '[departments] deactivated');
      return res.json({ ok: true, id });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
