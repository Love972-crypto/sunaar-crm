// ============================================================================
// Anvatrix AI CRM — per-employee Attendance Permissions  (HRMS Phase 4 · Day 1 · §5.7)
// ============================================================================
//   GET   /v1/attendance/permissions?branch_id=   matrix: a row per in-scope employee with the
//                                                  EFFECTIVE flags (override row OR the global
//                                                  baseline default). admin → all branches;
//                                                  manager → OWN branch only (force-scoped).
//   PATCH /v1/attendance/permissions/:userId       changed-fields-only upsert for ONE employee.
//   POST  /v1/attendance/permissions/bulk          optional 207 mirror for matrix saves.
//
// MODEL — employee_attendance_settings holds ONE OPTIONAL override row per employee. The ABSENCE of
// a row is the baseline (today's behaviour). The matrix therefore LEFT JOINs users → settings and
// COALESCEs every flag to the migration default, so a never-touched employee shows exactly the
// baseline (mobile on, geofencing on, auto-punch-out off, biometric not-registered, method 'mobile').
// The punch flow (attendance.js) reads the same row with the same COALESCE fallback.
//
// SCOPING — this route reuses the EXISTING register force-scope guard (resolveRegisterScope, attached
// to the attendance router export): manager is hard-scoped to their own branch (a crafted
// ?branch_id can't widen it; a null-branch manager 400s); admin/super_admin may pass a branch_id or
// omit it for the all-branches fan-out. WRITES re-check the target employee's branch is in scope.
//
// HARD DEP — Day 1 owns the ONLY DDL (migrate-attendance-permissions.sql), applied BY HAND by the
// owner. Until then every handler 503s `not_migrated` via the to_regclass gate and the suite
// self-skips (mirrors payrollGroups.js tablesReady + userDocuments.js).

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
// The register's shared role/branch scope resolver is attached to the attendance router export.
const attendanceRouter = require('./attendance');
const resolveRegisterScope = attendanceRouter.resolveRegisterScope;

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ATTENDANCE_METHODS = ['mobile', 'biometric', 'web', 'kiosk'];
const MANAGER = requireRole('super_admin', 'admin', 'manager');

// The migration DEFAULTS, mirrored here so the matrix can synthesise an effective row for an employee
// who has NO settings row yet (absent row = baseline). Single source of truth for the COALESCE below.
const BASELINE = Object.freeze({
  mobile_attendance: true,
  geofencing: true,
  auto_punch_out: false,
  biometric_registered: false,
  attendance_method: 'mobile',
});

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

// True once Day-1's migration has been applied by hand (mirrors payrollGroups.js tablesReady).
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_attendance_settings') AS t");
  return rows[0] && rows[0].t != null;
}

// One changed-fields-only PATCH body. Every key optional; at least one required (empty_patch guard).
const patchSchema = z
  .object({
    mobile_attendance: z.boolean().optional(),
    geofencing: z.boolean().optional(),
    auto_punch_out: z.boolean().optional(),
    biometric_registered: z.boolean().optional(),
    attendance_method: z.enum(ATTENDANCE_METHODS).optional(),
  })
  .strict();

// Bulk = an array of { user_id, ...changed fields } items, each independently validated (207).
const bulkSchema = z
  .object({
    items: z
      .array(
        patchSchema.extend({ user_id: z.string().uuid() }).strict()
      )
      .min(1)
      .max(500),
  })
  .strict();

// ── GET /v1/attendance/permissions ───────────────────────────────────────────────
// A row per in-scope employee (active, non-super_admin) with the EFFECTIVE flags = override OR
// baseline. manager → own branch; admin → all-in-scope (or ?branch_id). The COALESCE makes a
// never-touched employee render the baseline without ever inserting a row.
router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    // OPTIONAL branch_id (admin) — validate shape so a junk value 400s, not 500s.
    if (req.query.branch_id !== undefined && !UUID_RE.test(String(req.query.branch_id))) {
      return res.status(400).json({ error: 'invalid_branch_id' });
    }
    const scope = await resolveRegisterScope(req, { branch_id: req.query.branch_id });
    if (scope.error) return res.status(scope.status).json({ error: scope.error });

    const { rows } = await req.db.query(
      `SELECT u.id AS user_id, u.name, u.emp_code, u.branch_id,
              b.name AS branch_name,
              COALESCE(s.mobile_attendance,    TRUE)     AS mobile_attendance,
              COALESCE(s.geofencing,           TRUE)     AS geofencing,
              COALESCE(s.auto_punch_out,       FALSE)    AS auto_punch_out,
              COALESCE(s.biometric_registered, FALSE)    AS biometric_registered,
              COALESCE(s.attendance_method,    'mobile') AS attendance_method,
              (s.id IS NOT NULL) AS has_override
         FROM anvatrix.users u
         JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
         LEFT JOIN anvatrix.employee_attendance_settings s
                ON s.tenant_id = u.tenant_id AND s.user_id = u.id
        WHERE u.tenant_id = $1 AND u.is_active AND u.role <> 'super_admin'
          AND u.branch_id = ANY($2::uuid[])
        ORDER BY b.name ASC, u.name ASC`,
      [req.auth.tenantId, scope.branchIds]
    );

    return res.json({ data: rows, defaults: BASELINE });
  } catch (e) {
    return next(e);
  }
});

// Resolve + scope-check ONE target employee, then upsert the changed fields. Returns
// { status, error } on failure, else { row } with the persisted effective settings. Shared by PATCH
// (single) and the bulk loop so the SAME force-scope + same upsert run on both paths.
async function applyPermissionPatch(db, req, allowed, userId, changed) {
  // The employee must exist in this tenant AND sit in an in-scope branch.
  const { rows } = await db.query(
    'SELECT id, branch_id FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND role <> $3',
    [req.auth.tenantId, userId, 'super_admin']
  );
  const u = rows[0];
  if (!u) return { status: 404, error: 'user_not_found' };
  if (u.branch_id == null || !allowed.has(u.branch_id)) return { status: 403, error: 'out_of_scope' };

  // Changed-fields-only upsert: INSERT the new row (untouched columns fall to the migration DEFAULTS
  // = baseline) or, on a pre-existing row, UPDATE ONLY the supplied columns (DO UPDATE references the
  // EXCLUDED values for the keys we passed, never the others). One round-trip, idempotent.
  const cols = ['tenant_id', 'user_id'];
  const vals = [req.auth.tenantId, userId];
  const setClauses = [];
  for (const [k, v] of Object.entries(changed)) {
    cols.push(k);
    vals.push(v);
    setClauses.push(`${k} = EXCLUDED.${k}`);
  }
  setClauses.push('updated_at = now()');
  const placeholders = vals.map((_, i) => `$${i + 1}`).join(', ');

  const { rows: out } = await db.query(
    `INSERT INTO anvatrix.employee_attendance_settings (${cols.join(', ')})
       VALUES (${placeholders})
     ON CONFLICT (tenant_id, user_id) DO UPDATE SET ${setClauses.join(', ')}
     RETURNING user_id, mobile_attendance, geofencing, auto_punch_out,
               biometric_registered, attendance_method`,
    vals
  );
  return { row: out[0] };
}

// ── PATCH /v1/attendance/permissions/:userId ──────────────────────────────────────
router.patch('/:userId', writeLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { userId } = req.params;
  if (!UUID_RE.test(userId)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const changed = parsed.data;
  if (Object.keys(changed).length === 0) return res.status(400).json({ error: 'empty_patch' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    const scope = await resolveRegisterScope(req, {});
    if (scope.error) return res.status(scope.status).json({ error: scope.error });
    const allowed = new Set(scope.branchIds);

    const r = await applyPermissionPatch(req.db, req, allowed, userId, changed);
    if (r.error) return res.status(r.status).json({ error: r.error });
    return res.json({ settings: r.row });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/attendance/permissions/bulk  (207 mirror for matrix saves) ────────────
// Each item is applied with the SAME force-scope + upsert as the single PATCH; a per-id failure is
// local (its own { ok:false, error }), never aborts the batch. 207 when mixed, 200 when all ok.
router.post('/bulk', writeLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = bulkSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const { items } = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    const scope = await resolveRegisterScope(req, {});
    if (scope.error) return res.status(scope.status).json({ error: scope.error });
    const allowed = new Set(scope.branchIds);

    const results = [];
    let applied = 0;
    for (let i = 0; i < items.length; i += 1) {
      const { user_id: userId, ...changed } = items[i];
      if (Object.keys(changed).length === 0) {
        results.push({ index: i, user_id: userId, ok: false, error: 'empty_patch' });
        continue;
      }
      try {
        const r = await applyPermissionPatch(req.db, req, allowed, userId, changed);
        if (r.error) { results.push({ index: i, user_id: userId, ok: false, error: r.error }); continue; }
        applied += 1;
        results.push({ index: i, user_id: userId, ok: true });
      } catch (e) {
        // A per-id DB failure is reported in its own row; the loop continues (never 5xx the batch).
        results.push({ index: i, user_id: userId, ok: false, error: 'write_failed' });
      }
    }

    const failed = results.length - applied;
    const code = failed > 0 ? 207 : 200;
    return res.status(code).json({ applied, failed, results });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
