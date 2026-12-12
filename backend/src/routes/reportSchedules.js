'use strict';
// Day 177 — scheduled report-email CRUD (admin). Tenant-scoped on req.db (RLS). report_key / cadence are
// validated against the shared catalogs; recipients must be ACTIVE in-tenant users; next_run_at is
// computed from the cadence. The reportScheduleSweeper (adminPool) drains due rows + sends the email.
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { CADENCES, REPORT_KEYS, nextRunAt } = require('../services/reportScheduleTiming');

const router = express.Router();

const createSchema = z
  .object({
    report_key: z.enum(REPORT_KEYS),
    cadence: z.enum(CADENCES),
    recipient_user_ids: z.array(z.string().uuid()).min(1).max(50),
    format: z.literal('csv').default('csv'),
  })
  .strict();

const patchSchema = z
  .object({
    cadence: z.enum(CADENCES).optional(),
    recipient_user_ids: z.array(z.string().uuid()).min(1).max(50).optional(),
    is_active: z.boolean().optional(),
  })
  .strict();

// agent_productivity + sla_breach are BRANCH-SCOPED for a manager in-app, but a scheduled
// report is computed WHOLE-TENANT — so recipients of those two are restricted to admins (else a manager
// would be emailed cross-branch data they can't see in-app). funnel/source_performance are admin-only
// whole-tenant by design, so any active user may receive them.
const SCOPED_REPORT_KEYS = new Set(['agent_productivity', 'sla_breach']);

// All recipient ids must be ACTIVE users in THIS tenant (the sweeper later drops any without an email);
// for a scoped report_key they must also be super_admin/admin. count(DISTINCT id) tolerates a duplicate
// id in the request (a direct API caller could send one — the UI dedupes via a Set).
async function recipientsValid(db, tenantId, ids, reportKey) {
  const roleClause = SCOPED_REPORT_KEYS.has(reportKey) ? " AND role IN ('super_admin','admin')" : '';
  const { rows } = await db.query(
    `SELECT count(DISTINCT id)::int AS n FROM anvatrix.users
      WHERE tenant_id = $1 AND id = ANY($2::uuid[]) AND is_active = TRUE${roleClause}`,
    [tenantId, ids]
  );
  return rows[0].n === new Set(ids).size;
}

function shape(r) {
  return {
    id: r.id,
    report_key: r.report_key,
    cadence: r.cadence,
    recipient_user_ids: r.recipient_user_ids || [],
    format: r.format,
    is_active: r.is_active,
    next_run_at: r.next_run_at,
    last_run_at: r.last_run_at,
    last_status: r.last_status,
    created_at: r.created_at,
  };
}

const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

router.get('/', ...adminOnly, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT * FROM anvatrix.report_schedules WHERE tenant_id = $1 ORDER BY created_at DESC`,
      [req.auth.tenantId]
    );
    return res.json({ schedules: rows.map(shape) });
  } catch (e) {
    return next(e);
  }
});

router.post('/', ...adminOnly, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_params' });
  const d = parsed.data;
  try {
    if (!(await recipientsValid(req.db, req.auth.tenantId, d.recipient_user_ids, d.report_key))) {
      return res.status(400).json({ error: 'invalid_recipients' });
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.report_schedules
         (tenant_id, report_key, cadence, recipient_user_ids, format, next_run_at, created_by)
       VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING *`,
      [req.auth.tenantId, d.report_key, d.cadence, d.recipient_user_ids, d.format, nextRunAt(d.cadence, new Date()), req.auth.userId]
    );
    return res.status(201).json({ schedule: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

router.patch('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_params' });
  const d = parsed.data;
  if (Object.keys(d).length === 0) return res.status(400).json({ error: 'empty_patch' });
  try {
    if (d.recipient_user_ids) {
      // The report_key is immutable (not in the patch) but governs the recipient role rule — fetch it.
      const cur = await req.db.query(
        `SELECT report_key FROM anvatrix.report_schedules WHERE tenant_id = $1 AND id = $2`,
        [req.auth.tenantId, idP.data]
      );
      if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });
      if (!(await recipientsValid(req.db, req.auth.tenantId, d.recipient_user_ids, cur.rows[0].report_key))) {
        return res.status(400).json({ error: 'invalid_recipients' });
      }
    }
    const sets = [];
    const params = [];
    if (d.cadence) {
      params.push(d.cadence);
      sets.push(`cadence = $${params.length}`);
      // a cadence change re-bases the next send from now
      params.push(nextRunAt(d.cadence, new Date()));
      sets.push(`next_run_at = $${params.length}`);
    }
    if (d.recipient_user_ids) {
      params.push(d.recipient_user_ids);
      sets.push(`recipient_user_ids = $${params.length}`);
    }
    if (d.is_active !== undefined) {
      params.push(d.is_active);
      sets.push(`is_active = $${params.length}`);
      if (d.is_active === true) {
        // Re-activating clears the failure counter AND the stale error state, so the list stops showing
        // a red "last send failed" badge before the (possibly days-away) next run.
        sets.push('attempts = 0');
        sets.push('last_status = NULL');
        sets.push('last_error = NULL');
      }
    }
    sets.push('updated_at = now()');
    params.push(req.auth.tenantId);
    const tIdx = params.length;
    params.push(idP.data);
    const idIdx = params.length;
    const { rows } = await req.db.query(
      `UPDATE anvatrix.report_schedules SET ${sets.join(', ')} WHERE tenant_id = $${tIdx} AND id = $${idIdx} RETURNING *`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ schedule: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

router.delete('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rowCount } = await req.db.query(
      `DELETE FROM anvatrix.report_schedules WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, idP.data]
    );
    if (rowCount === 0) return res.status(404).json({ error: 'not_found' });
    return res.status(204).end();
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
