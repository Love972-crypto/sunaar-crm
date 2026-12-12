// ============================================================================
// Anvatrix AI CRM — Shift endpoints  (apptask Day 29 T3 · §7.13)
// ============================================================================
//   GET    /v1/shifts       list (+ search / active) → +employee_count
//   GET    /v1/shifts/:id   one shift + its assigned (active) employees
//   POST   /v1/shifts       create (name, start/end time, grace/fine/thresholds, weekly_offs)
//   PATCH  /v1/shifts/:id   partial update
//   DELETE /v1/shifts/:id   DEACTIVATE (is_active=false) — guarded if active users assigned
//
// Shifts are TENANT-level (no branch/department). start/end are TIME; end may be < start
// (an overnight shift) — only a ZERO-length shift (start == end) is rejected. Soft-delete
// uses the is_active column added by the Day-29 T3 migration. READS = manager-tier,
// WRITES = admin-tier; RLS pins every row to the tenant.

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const {
  MAX_SLABS, slabSchema, LADDER_DEFAULTS, effectiveSpine, validateLadder, toParam,
} = require('../services/shiftFines');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/; // HH:MM (24h)

// The tiered-fine model, validation (validateLadder) + engine live in services/shiftFines.js
// (DB-free + unit-tested + reused by the Flutter preview). slabSchema/MAX_SLABS are used in the
// zod shape below; LADDER_DEFAULTS/effectiveSpine/validateLadder/toParam in the handlers.

// start/end as HH:MM (to_char) — clean for the client time picker. late_fine_slabs is JSONB
// (node-pg returns it already parsed as an array of objects; each `fine` stays a String —
// no cast). late_fine_per_min is deprecated (replaced by the ladder) and no longer read.
const SHIFT_COLS = `s.id, s.tenant_id, s.name,
  to_char(s.start_time, 'HH24:MI') AS start_time,
  to_char(s.end_time,   'HH24:MI') AS end_time,
  s.break_minutes, s.late_grace_min,
  s.late_fine_slabs,
  s.half_day_after_late_min, s.absent_after_late_min,
  s.weekly_off_days, s.is_active, s.created_at,
  (SELECT count(*)::int FROM anvatrix.users u
     WHERE u.tenant_id = s.tenant_id AND u.shift_id = s.id AND u.is_active
       AND u.role <> 'super_admin') AS employee_count`;

// A zero-length shift (start == end) is meaningless; end < start is a valid overnight
// shift, so we only reject equality.
const differentTimes = (d) =>
  d.start_time === undefined || d.end_time === undefined || d.start_time !== d.end_time;
const TIME_MSG = { message: 'start_time and end_time must differ', path: ['end_time'] };

const baseShape = {
  name: z.string().trim().min(1).max(120),
  start_time: z.string().regex(TIME_RE, 'expected HH:MM'),
  end_time: z.string().regex(TIME_RE, 'expected HH:MM'),
  break_minutes: z.number().int().min(0).max(720),
  late_grace_min: z.number().int().min(0).max(240),
  // The fine ladder: 0..8 slabs. Empty [] is a valid "no-fine" policy. Per-slab type/range/
  // money form is z (slabSchema); the cross-slab relationships (ascending, coherence with
  // grace/half-day/absent) are enforced by validateLadder() after parse (it needs the spine).
  late_fine_slabs: z.array(slabSchema).max(MAX_SLABS),
  // Min tightened 0 → 1: a threshold at 0 minutes-late is nonsense (lateMin 0 is on time).
  half_day_after_late_min: z.number().int().min(1).max(1440),
  absent_after_late_min: z.number().int().min(1).max(1440),
  // Raw cap of 14 (normalize() de-dupes to ≤7 distinct) so a duplicate-heavy but
  // semantically-valid array isn't falsely rejected before dedup.
  weekly_off_days: z.array(z.number().int().min(0).max(6)).max(14),
  is_active: z.boolean(),
};

const createSchema = z
  .object({
    ...baseShape,
    break_minutes: baseShape.break_minutes.optional(),
    late_grace_min: baseShape.late_grace_min.optional(),
    late_fine_slabs: baseShape.late_fine_slabs.optional(),
    half_day_after_late_min: baseShape.half_day_after_late_min.optional(),
    absent_after_late_min: baseShape.absent_after_late_min.optional(),
    weekly_off_days: baseShape.weekly_off_days.optional(),
    is_active: baseShape.is_active.optional(),
  })
  .strict()
  .refine(differentTimes, TIME_MSG);

const patchSchema = z.object(baseShape).partial().strict().refine(differentTimes, TIME_MSG);

const listSchema = z.object({
  search: z.string().trim().min(1).max(120).optional(),
  active: z.enum(['true', 'false']).optional(),
  overnight: z.enum(['true', 'false']).optional(),
  weekly_off_day: z.enum(['none', '0', '1', '2', '3', '4', '5', '6']).optional(),
  staffing: z.enum(['assigned', 'unassigned']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

const WRITE_COLS = ['name', 'start_time', 'end_time', 'break_minutes', 'late_grace_min',
  'late_fine_slabs', 'half_day_after_late_min', 'absent_after_late_min',
  'weekly_off_days', 'is_active'];

// De-dupe + sort weekly_off_days, and sort the fine ladder ascending, so storage is canonical.
function normalize(data) {
  if (Array.isArray(data.weekly_off_days)) {
    data.weekly_off_days = [...new Set(data.weekly_off_days)].sort((a, b) => a - b);
  }
  if (Array.isArray(data.late_fine_slabs)) {
    // Sort ascending by ceiling (a no-op once R8 holds) + keep only the two canonical keys.
    // fine is already canonical 2dp (MONEY_RE), so this is byte-stable: create→read→edit→save
    // round-trips identically. NEVER sort BEFORE validation — that would mask an order mistake.
    data.late_fine_slabs = data.late_fine_slabs
      .map((s) => ({ upto_min: s.upto_min, fine: s.fine }))
      .sort((a, b) => a.upto_min - b.upto_min);
  }
  return data;
}

async function fetchShift(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${SHIFT_COLS} FROM anvatrix.shifts s WHERE s.tenant_id = $1 AND s.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

async function activeUserCount(db, tenantId, shiftId) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM anvatrix.users
      WHERE tenant_id = $1 AND shift_id = $2 AND is_active`,
    [tenantId, shiftId]
  );
  return rows[0].n;
}

// ── GET /v1/shifts ─────────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const { search, active, overnight, weekly_off_day: weeklyOffDay, staffing, page, limit } = parsed.data;

    const where = ['s.tenant_id = $1'];
    const params = [req.auth.tenantId];
    if (search) { params.push(`%${search}%`); where.push(`s.name ILIKE $${params.length}`); }
    if (active === 'true') where.push('s.is_active = TRUE');
    else if (active === 'false') where.push('s.is_active = FALSE');
    if (overnight === 'true') where.push('s.end_time < s.start_time');
    else if (overnight === 'false') where.push('s.end_time >= s.start_time');
    if (weeklyOffDay === 'none') {
      where.push('cardinality(COALESCE(s.weekly_off_days, ARRAY[]::int[])) = 0');
    } else if (weeklyOffDay !== undefined) {
      params.push(Number(weeklyOffDay));
      where.push(`$${params.length}::int = ANY(COALESCE(s.weekly_off_days, ARRAY[]::int[]))`);
    }
    const staffed = `EXISTS (
      SELECT 1 FROM anvatrix.users u
       WHERE u.tenant_id = s.tenant_id
         AND u.shift_id = s.id
         AND u.is_active
         AND u.role <> 'super_admin'
    )`;
    if (staffing === 'assigned') where.push(staffed);
    else if (staffing === 'unassigned') where.push(`NOT ${staffed}`);

    params.push(limit, (page - 1) * limit);
    try {
      const { rows } = await req.db.query(
        `SELECT ${SHIFT_COLS}, COUNT(*) OVER() AS total_count
           FROM anvatrix.shifts s
          WHERE ${where.join(' AND ')}
          ORDER BY s.is_active DESC, s.start_time ASC, s.name ASC, s.id ASC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
      // D206 - the window count lies on an empty page (total 0 past the last page);
      // fall back to a plain COUNT over the same filter only in that rare case.
      if (rows.length === 0 && page > 1) {
        const { rows: cnt } = await req.db.query(
          `SELECT count(*)::int AS total FROM anvatrix.shifts s WHERE ${where.join(' AND ')}`,
          params.slice(0, -2)
        );
        total = cnt[0].total;
      }
      const data = rows.map(({ total_count, ...s }) => s); // eslint-disable-line no-unused-vars
      return res.json({ data, page, limit, total });
    } catch (e) {
      return next(e);
    }
  });

// ── GET /v1/shifts/:id ─────────────────────────────────────────────────────────
router.get('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const shift = await fetchShift(req.db, tenantId, id);
      if (!shift) return res.status(404).json({ error: 'not_found' });
      const { rows: employees } = await req.db.query(
        `SELECT id, name, email, mobile, role, branch_id, department_id, last_login_at
           FROM anvatrix.users
          WHERE tenant_id = $1 AND shift_id = $2 AND is_active
            AND role <> 'super_admin'
          ORDER BY name ASC`,
        [tenantId, id]
      );
      return res.json({ shift, employees });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/shifts ────────────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    // Validate the ladder on the AS-SUBMITTED slab order — R8 must SEE a descending/transposed
    // typo and REJECT it; normalize() canonicalizes (sorts) ONLY AFTER validation passes.
    const ladderErr = validateLadder(effectiveSpine(parsed.data, LADDER_DEFAULTS));
    if (ladderErr) return res.status(400).json({ error: 'invalid_body', details: ladderErr });
    const data = normalize(parsed.data);
    const tenantId = req.auth.tenantId;
    try {
      const cols = ['tenant_id'];
      const vals = ['$1'];
      const params = [tenantId];
      const addP = (c, v) => { params.push(v); cols.push(c); vals.push(`$${params.length}`); };
      addP('name', data.name);
      addP('start_time', data.start_time);
      addP('end_time', data.end_time);
      for (const c of WRITE_COLS) {
        if (c === 'name' || c === 'start_time' || c === 'end_time') continue;
        if (data[c] !== undefined) addP(c, toParam(c, data[c]));
      }
      const ins = await req.db.query(
        `INSERT INTO anvatrix.shifts (${cols.join(', ')}) VALUES (${vals.join(', ')}) RETURNING id`,
        params
      );
      const shift = await fetchShift(req.db, tenantId, ins.rows[0].id);
      return res.status(201).json({ shift });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── PATCH /v1/shifts/:id ───────────────────────────────────────────────────────
router.patch('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const tenantId = req.auth.tenantId;
    // A partial PATCH can violate a cross-field rule even if each field is individually
    // valid (e.g. absent=50 over a stored half-day=91), so re-validate against the STORED
    // row whenever the times OR any ladder field is touched. Validate the AS-SUBMITTED slab
    // order (before normalize sorts it) so a descending/transposed ladder is REJECTED, not auto-fixed.
    const oneTimeOnly = (parsed.data.start_time === undefined) !== (parsed.data.end_time === undefined);
    const touchesLadder = parsed.data.late_fine_slabs !== undefined
      || parsed.data.late_grace_min !== undefined
      || parsed.data.half_day_after_late_min !== undefined
      || parsed.data.absent_after_late_min !== undefined;
    try {
      let cur = null;
      if (oneTimeOnly || touchesLadder) {
        cur = await fetchShift(req.db, tenantId, id);
        if (!cur) return res.status(404).json({ error: 'not_found' });
      }
      // If a PATCH supplies exactly ONE time, re-check start!=end against the STORED other
      // time so a partial patch can't persist a zero-length shift.
      if (oneTimeOnly && (parsed.data.start_time ?? cur.start_time) === (parsed.data.end_time ?? cur.end_time)) {
        return res.status(400).json({ error: 'invalid_body' });
      }
      // Ladder coherence on the MERGED row (R17). cur carries grace/half/absent as numbers
      // and late_fine_slabs as a parsed array — the same shapes effectiveSpine/validateLadder expect.
      if (touchesLadder) {
        const ladderErr = validateLadder(effectiveSpine(parsed.data, cur));
        if (ladderErr) return res.status(400).json({ error: 'invalid_body', details: ladderErr });
      }
      const data = normalize(parsed.data); // canonicalize for storage AFTER validation
      const sets = [];
      const params = [];
      for (const col of WRITE_COLS) {
        if (data[col] !== undefined) { params.push(toParam(col, data[col])); sets.push(`${col} = $${params.length}`); }
      }
      if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });

      params.push(tenantId, id);
      const tenantIdx = params.length - 1;
      const idIdx = params.length;
      const deactivating = data.is_active === false;
      const guard = deactivating
        ? ` AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $${tenantIdx} AND shift_id = $${idIdx} AND is_active)`
        : '';
      const upd = await req.db.query(
        `UPDATE anvatrix.shifts SET ${sets.join(', ')}
          WHERE tenant_id = $${tenantIdx} AND id = $${idIdx}${guard}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) {
        if (deactivating) {
          const n = await activeUserCount(req.db, tenantId, id);
          if (n > 0) return res.status(409).json({ error: 'shift_has_users', count: n });
        }
        return res.status(404).json({ error: 'not_found' });
      }
      const shift = await fetchShift(req.db, tenantId, id);
      return res.json({ shift });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
      return next(e);
    }
  });

// ── DELETE /v1/shifts/:id  (soft DEACTIVATE) ───────────────────────────────────
router.delete('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      const upd = await req.db.query(
        `UPDATE anvatrix.shifts SET is_active = FALSE
          WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
            AND NOT EXISTS (SELECT 1 FROM anvatrix.users
              WHERE tenant_id = $1 AND shift_id = $2 AND is_active)
          RETURNING id`,
        [tenantId, id]
      );
      if (upd.rows.length === 0) {
        const n = await activeUserCount(req.db, tenantId, id);
        if (n > 0) return res.status(409).json({ error: 'shift_has_users', count: n });
        return res.status(404).json({ error: 'not_found' });
      }
      (req.log || console).info?.({ shiftId: id, by: req.auth.userId }, '[shifts] deactivated');
      return res.json({ ok: true, id });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
