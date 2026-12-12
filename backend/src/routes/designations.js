// ============================================================================
// Anvatrix AI CRM — Designation endpoints  (apptask Day 29 T2 · §7.13)
// ============================================================================
//   GET    /v1/designations       list (+ department filter / search / active)
//   GET    /v1/designations/:id   one designation + its assigned (active) employees
//   POST   /v1/designations       create (name, department_id, level?)
//   PATCH  /v1/designations/:id   partial update
//   DELETE /v1/designations/:id   DEACTIVATE (is_active=false) — guarded if active users assigned
//
// A designation (job title) belongs to ONE department. Mirrors the department CRUD:
// READS = manager-tier, WRITES = admin-tier; RLS pins every row to the tenant.
// NO MIGRATION — designations already exist in db/schema.sql + are RLS-enabled.

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// g = desiGnation. Joined to its department (+ that department's branch) for display.
const DESG_COLS = `g.id, g.tenant_id, g.department_id, g.name, g.level, g.is_active, g.created_at,
  d.name AS department_name,
  d.branch_id AS branch_id,
  b.name AS branch_name,
  (SELECT count(*)::int FROM anvatrix.users u
     WHERE u.tenant_id = g.tenant_id AND u.designation_id = g.id AND u.is_active
       AND u.role <> 'super_admin') AS employee_count`;
const DESG_FROM = `FROM anvatrix.designations g
  LEFT JOIN anvatrix.departments d ON d.tenant_id = g.tenant_id AND d.id = g.department_id
  LEFT JOIN anvatrix.branches    b ON b.tenant_id = g.tenant_id AND b.id = d.branch_id`;

const createSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    department_id: z.string().uuid(),
    level: z.number().int().min(1).max(99).nullable().optional(),
    is_active: z.boolean().optional(),
  })
  .strict();

const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    department_id: z.string().uuid(),
    level: z.number().int().min(1).max(99).nullable(),
    is_active: z.boolean(),
  })
  .partial()
  .strict();

const listSchema = z.object({
  department_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  search: z.string().trim().min(1).max(120).optional(),
  active: z.enum(['true', 'false']).optional(),
  level_band: z.enum(['one_to_three', 'four_to_six', 'seven_plus', 'unset']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

// department_id MUST be an ACTIVE department of THIS tenant (clean 400 vs FK 500 /
// cross-tenant leak).
async function departmentValid(db, tenantId, departmentId) {
  const r = await db.query(
    `SELECT 1 FROM anvatrix.departments WHERE tenant_id = $1 AND id = $2 AND is_active LIMIT 1`,
    [tenantId, departmentId]
  );
  return r.rowCount > 0;
}

async function fetchDesg(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${DESG_COLS} ${DESG_FROM} WHERE g.tenant_id = $1 AND g.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

async function activeUserCount(db, tenantId, designationId) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM anvatrix.users
      WHERE tenant_id = $1 AND designation_id = $2 AND is_active`,
    [tenantId, designationId]
  );
  return rows[0].n;
}

// ── GET /v1/designations ───────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const {
      department_id,
      branch_id,
      search,
      active,
      level_band: levelBand,
      page,
      limit,
    } = parsed.data;

    const where = ['g.tenant_id = $1'];
    const params = [req.auth.tenantId];
    if (department_id) { params.push(department_id); where.push(`g.department_id = $${params.length}`); }
    if (branch_id) { params.push(branch_id); where.push(`d.branch_id = $${params.length}`); }
    if (search) { params.push(`%${search}%`); where.push(`g.name ILIKE $${params.length}`); }
    if (active === 'true') where.push('g.is_active = TRUE');
    else if (active === 'false') where.push('g.is_active = FALSE');
    if (levelBand === 'one_to_three') where.push('g.level BETWEEN 1 AND 3');
    else if (levelBand === 'four_to_six') where.push('g.level BETWEEN 4 AND 6');
    else if (levelBand === 'seven_plus') where.push('g.level >= 7');
    else if (levelBand === 'unset') where.push('g.level IS NULL');

    params.push(limit, (page - 1) * limit);
    try {
      const { rows } = await req.db.query(
        `SELECT ${DESG_COLS}, COUNT(*) OVER() AS total_count ${DESG_FROM}
          WHERE ${where.join(' AND ')}
          ORDER BY g.is_active DESC, g.level ASC NULLS LAST, g.name ASC, g.id ASC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
      // D206 - the window count lies on an empty page (total 0 past the last page);
      // fall back to a plain COUNT over the same filter only in that rare case.
      if (rows.length === 0 && page > 1) {
        const { rows: cnt } = await req.db.query(
          `SELECT count(*)::int AS total ${DESG_FROM} WHERE ${where.join(' AND ')}`,
          params.slice(0, -2)
        );
        total = cnt[0].total;
      }
      const data = rows.map(({ total_count, ...g }) => g); // eslint-disable-line no-unused-vars
      return res.json({ data, page, limit, total });
    } catch (e) {
      return next(e);
    }
  });

// ── GET /v1/designations/:id ───────────────────────────────────────────────────
router.get('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const designation = await fetchDesg(req.db, tenantId, id);
      if (!designation) return res.status(404).json({ error: 'not_found' });
      const { rows: employees } = await req.db.query(
        `SELECT id, name, email, mobile, role, department_id, last_login_at
           FROM anvatrix.users
          WHERE tenant_id = $1 AND designation_id = $2 AND is_active
            AND role <> 'super_admin'
          ORDER BY name ASC`,
        [tenantId, id]
      );
      return res.json({ designation, employees });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/designations ──────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;
    try {
      if (!(await departmentValid(req.db, tenantId, data.department_id))) {
        return res.status(400).json({ error: 'invalid_department' });
      }
      const cols = ['tenant_id'];
      const vals = ['$1'];
      const params = [tenantId];
      const addP = (c, v) => { params.push(v); cols.push(c); vals.push(`$${params.length}`); };
      addP('name', data.name);
      addP('department_id', data.department_id);
      for (const c of ['level', 'is_active']) {
        if (data[c] !== undefined) addP(c, data[c]);
      }
      const ins = await req.db.query(
        `INSERT INTO anvatrix.designations (${cols.join(', ')}) VALUES (${vals.join(', ')}) RETURNING id`,
        params
      );
      const designation = await fetchDesg(req.db, tenantId, ins.rows[0].id);
      return res.status(201).json({ designation });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── PATCH /v1/designations/:id ─────────────────────────────────────────────────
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
      if (data.department_id && !(await departmentValid(req.db, tenantId, data.department_id))) {
        return res.status(400).json({ error: 'invalid_department' });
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
      const deactivating = data.is_active === false;
      const guard = deactivating
        ? ` AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $${tenantIdx} AND designation_id = $${idIdx} AND is_active)`
        : '';
      const upd = await req.db.query(
        `UPDATE anvatrix.designations SET ${sets.join(', ')}
          WHERE tenant_id = $${tenantIdx} AND id = $${idIdx}${guard}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) {
        if (deactivating) {
          const n = await activeUserCount(req.db, tenantId, id);
          if (n > 0) return res.status(409).json({ error: 'designation_has_users', count: n });
        }
        return res.status(404).json({ error: 'not_found' });
      }
      const designation = await fetchDesg(req.db, tenantId, id);
      return res.json({ designation });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── DELETE /v1/designations/:id  (soft DEACTIVATE — reversible) ────────────────────
router.delete('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const upd = await req.db.query(
        `UPDATE anvatrix.designations SET is_active = FALSE
          WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
            AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $1 AND designation_id = $2 AND is_active)
          RETURNING id`,
        [tenantId, id]
      );
      if (upd.rows.length === 0) {
        const n = await activeUserCount(req.db, tenantId, id);
        if (n > 0) return res.status(409).json({ error: 'designation_has_users', count: n });
        return res.status(404).json({ error: 'not_found' });
      }
      (req.log || console).info?.({ designationId: id, by: req.auth.userId }, '[designations] deactivated');
      return res.json({ ok: true, id });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
