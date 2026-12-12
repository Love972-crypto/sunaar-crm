// ============================================================================
// Anvatrix AI CRM — Branch (org structure) endpoints  (apptask Day 26 · §7.13/§7.14)
// ============================================================================
//   GET    /v1/branches       list (+ search, active filter) → each + manager_name + employee_count
//   GET    /v1/branches/:id   one branch + its assigned (active) employees
//   POST   /v1/branches       create (name, address, geofence lat/lng/radius, timezone, manager)
//   PATCH  /v1/branches/:id   partial update (whitelisted columns)
//   DELETE /v1/branches/:id   DEACTIVATE (is_active=false) — guarded if active users assigned
//
// RBAC (apptask Day-27 T5 / Day-30 T2): READS need a manager-tier role; WRITES are
// admin/super_admin only — an agent ('user') gets 403 on every branch endpoint. RLS
// (tenantContext) still pins every row to the caller's tenant on top of this gate.
//
// NO MIGRATION: branches already exist in db/schema.sql WITH the geofence columns
// (latitude/longitude/geofence_radius_m/timezone) and are RLS-enabled (db/rls.sql).

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

// Canonical RFC-4122 8-4-4-4-12 layout — a loose /[0-9a-f-]{36}/ would let junk
// like 36 dashes through the guard and into PG as a uuid cast → 22P02 → a noisy 500
// instead of a clean 400 invalid_id.
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Geofence radius: the UI slider spans 50 m–5 km; the server FLOORS at 10 m (below
// consumer-GPS accuracy) and hard-CAPS at 5 km (apptask Day-26 T4 "max enforced
// server-side at 5km"). A value outside [10, 5000] is rejected with a 400.
const GEOFENCE_MIN_M = 10;
const GEOFENCE_MAX_M = 5000;

// Validate an IANA timezone via a runtime PROBE — works on small-ICU builds, unlike
// `Intl.supportedValuesOf('timeZone')` which can omit Asia/Kolkata/UTC and would 400 every
// branch write. Stored now; consumed by GPS attendance (Day 51+). Bad tz → clean 400.
const isValidTimezone = (tz) => {
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz });
    return true;
  } catch {
    return false;
  }
};
const TZ_MSG = { message: 'invalid_timezone' };

// lat/lng are NUMERIC in PG (node-pg would serialise them as STRINGS); cast to
// double precision so the JSON carries real numbers. employee_count via ::int (not
// raw BIGINT) for the same reason — keeps the Flutter parse trivial + crash-free.
const BRANCH_COLS = `b.id, b.tenant_id, b.name, b.code, b.address, b.city, b.state, b.pincode,
  b.manager_user_id,
  b.latitude::double precision  AS latitude,
  b.longitude::double precision AS longitude,
  b.geofence_radius_m, b.timezone, b.is_active, b.is_default, b.created_at,
  m.name AS manager_name,
  (SELECT count(*)::int FROM anvatrix.users u
     WHERE u.tenant_id = b.tenant_id AND u.branch_id = b.id AND u.is_active
       AND u.role <> 'super_admin') AS employee_count`;
const BRANCH_FROM = `FROM anvatrix.branches b
  LEFT JOIN anvatrix.users m ON m.tenant_id = b.tenant_id AND m.id = b.manager_user_id`;

// lat/lng must be set together or not at all — a half-set point is meaningless.
// `== null` matches BOTH undefined (key absent) and null (explicit clear).
const pairedLocation = (d) => (d.latitude == null) === (d.longitude == null);
const PAIR_MSG = { message: 'latitude and longitude must be set together', path: ['latitude'] };

const createSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    // MANDATORY — every branch must carry a short code (UNIQUE per tenant, upper-cased).
    code: z.string().trim().min(1).max(32).regex(/^[A-Za-z0-9-]+$/).transform((s) => s.toUpperCase()),
    address: z.string().max(500).nullable().optional(),
    city: z.string().max(120).nullable().optional(),
    state: z.string().max(120).nullable().optional(),
    pincode: z.string().trim().regex(/^([0-9]{6})?$/).nullable().optional(),
    manager_user_id: z.string().uuid().nullable().optional(),
    latitude: z.number().min(-90).max(90).nullable().optional(),
    longitude: z.number().min(-180).max(180).nullable().optional(),
    geofence_radius_m: z.number().int().min(GEOFENCE_MIN_M).max(GEOFENCE_MAX_M).optional(),
    timezone: z.string().trim().min(1).max(60).refine(isValidTimezone, TZ_MSG).optional(),
    is_active: z.boolean().optional(),
  })
  .strict()
  .refine(pairedLocation, PAIR_MSG);

// PATCH: every field optional (.partial()), but the SAME pairing rule applies — if
// the body touches latitude or longitude, it must carry both (the form always does).
const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    // Code stays MANDATORY on edit too: if present it must be a non-empty value (the
    // .partial() below still lets an unrelated PATCH omit it — it just can't be cleared).
    code: z.string().trim().min(1).max(32).regex(/^[A-Za-z0-9-]+$/).transform((s) => s.toUpperCase()),
    address: z.string().max(500).nullable(),
    city: z.string().max(120).nullable(),
    state: z.string().max(120).nullable(),
    pincode: z.string().trim().regex(/^([0-9]{6})?$/).nullable(),
    manager_user_id: z.string().uuid().nullable(),
    latitude: z.number().min(-90).max(90).nullable(),
    longitude: z.number().min(-180).max(180).nullable(),
    geofence_radius_m: z.number().int().min(GEOFENCE_MIN_M).max(GEOFENCE_MAX_M),
    timezone: z.string().trim().min(1).max(60).refine(isValidTimezone, TZ_MSG),
    is_active: z.boolean(),
  })
  .partial()
  .strict()
  .refine(pairedLocation, PAIR_MSG);

const listSchema = z.object({
  search: z.string().trim().min(1).max(120).optional(),
  // 16-Jul-2026 owner order: the BRANCH column's header text funnel —
  // an independent contains-match on the branch name only (search still ORs across
  // name/code/city/manager). Applied before the window COUNT and the page rows.
  name: z.string().trim().min(1).max(120).optional(),
  active: z.enum(['true', 'false']).optional(),
  geofence: z.enum(['configured', 'missing']).optional(),
  branch_type: z.enum(['default', 'standard']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

// A manager_user_id, if given, must be an ACTIVE user of THIS tenant — otherwise the
// branch would point at a dangling/foreign user (manager_user_id has no FK in schema).
async function managerValid(db, tenantId, managerId) {
  const r = await db.query(
    `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND is_active LIMIT 1`,
    [tenantId, managerId]
  );
  return r.rowCount > 0;
}

async function fetchBranch(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${BRANCH_COLS} ${BRANCH_FROM} WHERE b.tenant_id = $1 AND b.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// Active (non-disabled) users still assigned to a branch. ONE source of truth for
// the "can't decommission a branch that still has people" invariant — used by BOTH
// DELETE and the PATCH is_active:false path (else PATCH silently orphans users).
async function activeUserCount(db, tenantId, branchId) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM anvatrix.users
      WHERE tenant_id = $1 AND branch_id = $2 AND is_active`,
    [tenantId, branchId]
  );
  return rows[0].n;
}

// True when the branch is the tenant's DEFAULT (the auto-created "Head Office" anchor).
// A default branch can be renamed but NEVER deactivated — it backs the super_admin's
// branch_id FK created at signup. Returns false for a missing id (caller then 404s).
async function isDefaultBranch(db, tenantId, branchId) {
  const { rows } = await db.query(
    `SELECT is_default FROM anvatrix.branches WHERE tenant_id = $1 AND id = $2`,
    [tenantId, branchId]
  );
  return rows.length > 0 && rows[0].is_default === true;
}

// ── GET /v1/branches ──────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const { search, name, active, geofence, branch_type: branchType, page, limit } = parsed.data;

    const where = ['b.tenant_id = $1'];
    const params = [req.auth.tenantId];
    if (search) {
      params.push(`%${search}%`);
      where.push(`(b.name ILIKE $${params.length}
        OR b.code ILIKE $${params.length}
        OR b.city ILIKE $${params.length}
        OR m.name ILIKE $${params.length})`);
    }
    if (name) {
      params.push(`%${name}%`);
      where.push(`b.name ILIKE $${params.length}`);
    }
    if (active === 'true') where.push('b.is_active = TRUE');
    else if (active === 'false') where.push('b.is_active = FALSE');
    if (geofence === 'configured') {
      where.push('b.latitude IS NOT NULL AND b.longitude IS NOT NULL');
    } else if (geofence === 'missing') {
      where.push('(b.latitude IS NULL OR b.longitude IS NULL)');
    }
    if (branchType === 'default') where.push('b.is_default = TRUE');
    else if (branchType === 'standard') where.push('b.is_default = FALSE');

    params.push(limit, (page - 1) * limit);
    try {
      const { rows } = await req.db.query(
        `SELECT ${BRANCH_COLS}, COUNT(*) OVER() AS total_count
           ${BRANCH_FROM}
          WHERE ${where.join(' AND ')}
          ORDER BY b.is_active DESC, b.is_default DESC, b.name ASC, b.id ASC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
      // D206 - the window count lies on an empty page (total 0 past the last page);
      // fall back to a plain COUNT over the same filter only in that rare case.
      if (rows.length === 0 && page > 1) {
        const { rows: cnt } = await req.db.query(
          `SELECT count(*)::int AS total ${BRANCH_FROM} WHERE ${where.join(' AND ')}`,
          params.slice(0, -2)
        );
        total = cnt[0].total;
      }
      const data = rows.map(({ total_count, ...b }) => b); // eslint-disable-line no-unused-vars
      return res.json({ data, page, limit, total });
    } catch (e) {
      return next(e);
    }
  });

// ── GET /v1/branches/:id  (branch + its active employees) ──────────────────────
router.get('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const branch = await fetchBranch(req.db, tenantId, id);
      if (!branch) return res.status(404).json({ error: 'not_found' });

      const { rows: employees } = await req.db.query(
        `SELECT id, name, email, mobile, role, designation_id, department_id, last_login_at
           FROM anvatrix.users
          WHERE tenant_id = $1 AND branch_id = $2 AND is_active
            AND role <> 'super_admin'
          ORDER BY name ASC`,
        [tenantId, id]
      );
      return res.json({ branch, employees });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/branches ──────────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    const tenantId = req.auth.tenantId;

    try {
      if (data.manager_user_id && !(await managerValid(req.db, tenantId, data.manager_user_id))) {
        return res.status(400).json({ error: 'invalid_manager' });
      }

      // Build the INSERT from provided fields only, so DB defaults (geofence_radius_m
      // = 100, timezone = 'Asia/Kolkata', is_active = TRUE) apply to anything omitted.
      const cols = ['tenant_id'];
      const vals = ['$1'];
      const params = [tenantId];
      const addP = (col, val) => { params.push(val); cols.push(col); vals.push(`$${params.length}`); };
      addP('name', data.name);
      for (const c of ['code', 'address', 'city', 'state', 'pincode', 'manager_user_id',
        'latitude', 'longitude', 'geofence_radius_m', 'timezone', 'is_active']) {
        if (data[c] !== undefined) addP(c, data[c]);
      }

      const ins = await req.db.query(
        `INSERT INTO anvatrix.branches (${cols.join(', ')}) VALUES (${vals.join(', ')}) RETURNING id`,
        params
      );
      const branch = await fetchBranch(req.db, tenantId, ins.rows[0].id);
      return res.status(201).json({ branch });
    } catch (e) {
      if (e.code === '23505') {
        const dup = e.constraint && e.constraint.includes('code') ? 'duplicate_code' : 'duplicate_name';
        return res.status(409).json({ error: dup });
      }
      return next(e);
    }
  });

// ── PATCH /v1/branches/:id ──────────────────────────────────────────────────────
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
      if (data.manager_user_id && !(await managerValid(req.db, tenantId, data.manager_user_id))) {
        return res.status(400).json({ error: 'invalid_manager' });
      }

      // A default branch can be edited/renamed but never deactivated (it anchors the
      // super_admin). Reject the deactivation up front with a clear, mappable code.
      if (data.is_active === false && (await isDefaultBranch(req.db, tenantId, id))) {
        return res.status(409).json({ error: 'cannot_deactivate_default_branch' });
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
      // Deactivating via PATCH must honour the SAME guard as DELETE — never strand
      // active users on an inactive branch. Fold it into the UPDATE's WHERE so the
      // check-and-act is atomic (closes the count-then-update race). Reactivation
      // (is_active:true) is never gated.
      const deactivating = data.is_active === false;
      const guard = deactivating
        ? ` AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $${tenantIdx} AND branch_id = $${idIdx} AND is_active)`
        : '';
      const upd = await req.db.query(
        `UPDATE anvatrix.branches SET ${sets.join(', ')}
          WHERE tenant_id = $${tenantIdx} AND id = $${idIdx}${guard}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) {
        // 0 rows: if we were deactivating, distinguish "still has users" (409) from
        // "no such branch" (404). Otherwise it's simply not found.
        if (deactivating) {
          const n = await activeUserCount(req.db, req.auth.tenantId, id);
          if (n > 0) return res.status(409).json({ error: 'branch_has_users', count: n });
        }
        return res.status(404).json({ error: 'not_found' });
      }
      const branch = await fetchBranch(req.db, tenantId, id);
      return res.json({ branch });
    } catch (e) {
      if (e.code === '23505') {
        const dup = e.constraint && e.constraint.includes('code') ? 'duplicate_code' : 'duplicate_name';
        return res.status(409).json({ error: dup });
      }
      return next(e);
    }
  });

// ── DELETE /v1/branches/:id  (soft DEACTIVATE — reversible, never cascades) ──────
// Soft, not hard: a hard DELETE would cascade-drop departments/designations and
// NULL every user's branch_id (schema FKs). Instead we flip is_active=false — fully
// reversible via PATCH {is_active:true}, and safe per the "risk mt lena" rule.
// Guard: refuse while ACTIVE users are still assigned (reassign them first).
router.delete('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      // The default branch (the signup "Head Office") anchors the super_admin and can
      // never be decommissioned — reject before the write with a clear, mappable code.
      if (await isDefaultBranch(req.db, tenantId, id)) {
        return res.status(409).json({ error: 'cannot_deactivate_default_branch' });
      }
      // Atomic guard: deactivate ONLY when no active user is still assigned. Folding
      // the NOT EXISTS into the UPDATE's WHERE closes the count-then-update race — a
      // user assigned in the gap between a separate count and the write would
      // otherwise be silently orphaned on an inactive branch.
      const upd = await req.db.query(
        `UPDATE anvatrix.branches SET is_active = FALSE
          WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
            AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $1 AND branch_id = $2 AND is_active)
          RETURNING id`,
        [tenantId, id]
      );
      if (upd.rows.length === 0) {
        // 0 rows → either it still has active users (guard), or it's gone/already off.
        const n = await activeUserCount(req.db, tenantId, id);
        if (n > 0) return res.status(409).json({ error: 'branch_has_users', count: n });
        return res.status(404).json({ error: 'not_found' });
      }
      (req.log || console).info?.({ branchId: id, by: req.auth.userId }, '[branches] deactivated');
      return res.json({ ok: true, id });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
