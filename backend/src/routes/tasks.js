// ============================================================================
// Anvatrix AI CRM — Task endpoints  (apptask Day 9 · §7.5)
// ============================================================================
//   GET   /v1/tasks       list: ?assigned_to=&status=&due=&q=&type=&due_from=&due_to=&customer_id=&page=&limit=
//   PATCH /v1/tasks/:id   update (status / due / title / assignee); completing stamps completed_at
//
// (Task CREATION lives on the customer it hangs off: POST /v1/customers/:id/tasks.)
//
// Every handler runs authRequired → tenantContext → applyScope, so results are
// tenant-scoped (RLS) AND role-scoped: an agent sees only their own tasks, a
// manager their branch's, an admin/super_admin all (§5.5/§6.3).

const express = require('express');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');
const eventBus = require('../services/eventBus');

const router = express.Router();

const TASK_TYPES = ['call', 'meeting', 'whatsapp', 'email', 'sms', 'site_visit', 'demo', 'other'];
const TASK_STATUS = ['pending', 'in_progress', 'completed', 'cancelled'];
const UUID_RE = /^[0-9a-f-]{36}$/i;
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

const listSchema = z.object({
  assigned_to: z.string().optional(), // uuid or the literal 'me'
  status: z.enum(TASK_STATUS).optional(),
  due: z.enum(['today', 'overdue', 'upcoming', 'week']).optional(),
  q: z.string().trim().max(120).optional(),
  type: z.enum(TASK_TYPES).optional(),
  due_from: z.string().regex(ISO_DATE).optional(),
  due_to: z.string().regex(ISO_DATE).optional(),
  customer_id: z.string().uuid().optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(100).default(25),
});

// ── GET /v1/tasks ─────────────────────────────────────────────────────────────
async function listTasks(req, res, next) {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  }
  const {
    assigned_to, status, due, q, type, due_from, due_to, customer_id, page, limit,
  } = parsed.data;
  const tenantId = req.auth.tenantId;

  const baseWhere = ['t.tenant_id = $1'];
  const baseParams = [tenantId];

  // Role visibility first (agent → own, manager → branch, admin → all).
  const scopeClause = req.scope.taskClause(baseParams, tenantId);
  if (scopeClause) baseWhere.push(scopeClause);

  if (assigned_to) {
    const agentId = assigned_to === 'me' ? req.auth.userId : assigned_to;
    if (!UUID_RE.test(agentId)) return res.status(400).json({ error: 'invalid_assigned_to' });
    baseParams.push(agentId);
    baseWhere.push(`t.assigned_to_user_id = $${baseParams.length}`);
  }

  // Due-date windows are computed in IST (Asia/Kolkata — the V1 market). These are
  // constant expressions (no binds). Per-branch timezone is a later refinement.
  if (due === 'today') {
    baseWhere.push(`t.due_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata')) AT TIME ZONE 'Asia/Kolkata'
      AND t.due_at < (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '1 day') AT TIME ZONE 'Asia/Kolkata'`);
  } else if (due === 'overdue') {
    baseWhere.push(`t.due_at < now() AND t.status NOT IN ('completed','cancelled')`);
  } else if (due === 'upcoming') {
    baseWhere.push(`t.due_at >= now()`);
  } else if (due === 'week') {
    baseWhere.push(`t.due_at >= now() AND t.due_at < now() + interval '7 days'`);
  }

  const where = [...baseWhere];
  const params = [...baseParams];
  if (status) { params.push(status); where.push(`t.status = $${params.length}`); }
  if (type) { params.push(type); where.push(`t.type = $${params.length}`); }
  if (customer_id) {
    params.push(customer_id);
    where.push(`t.customer_id = $${params.length}`);
  }
  if (q) {
    params.push(`%${q}%`);
    where.push(`(t.title ILIKE $${params.length}
      OR t.description ILIKE $${params.length}
      OR c.name ILIKE $${params.length}
      OR c.phone_e164 ILIKE $${params.length})`);
  }
  if (due_from) {
    params.push(due_from);
    where.push(`t.due_at >= ($${params.length}::date AT TIME ZONE 'Asia/Kolkata')`);
  }
  if (due_to) {
    params.push(due_to);
    where.push(`t.due_at < (($${params.length}::date + interval '1 day') AT TIME ZONE 'Asia/Kolkata')`);
  }

  const fromSql = `FROM anvatrix.tasks t
    LEFT JOIN anvatrix.customers c
      ON c.tenant_id = t.tenant_id AND c.id = t.customer_id AND c.deleted_at IS NULL`;
  const filteredWhereSql = where.join(' AND ');
  const baseWhereSql = baseWhere.join(' AND ');

  params.push(limit, (page - 1) * limit);

  try {
    const [pageResult, countResult, leadResult] = await Promise.all([
      req.db.query(
        `SELECT t.id, t.title, t.type, t.status, t.due_at, t.completed_at,
                t.customer_id, c.name AS customer_name,
                t.assigned_to_user_id, t.created_by, t.created_at
           ${fromSql}
          WHERE ${filteredWhereSql}
          ORDER BY (t.status IN ('completed','cancelled')) ASC,
                   t.due_at ASC NULLS LAST, t.created_at DESC, t.id DESC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      ),
      req.db.query(
        `SELECT count(*)::int AS total ${fromSql} WHERE ${filteredWhereSql}`,
        params.slice(0, -2)
      ),
      req.db.query(
        `SELECT DISTINCT c.id, c.name
           ${fromSql}
          WHERE ${baseWhereSql} AND c.id IS NOT NULL
          ORDER BY c.name ASC, c.id ASC`,
        baseParams
      ),
    ]);
    return res.json({
      data: pageResult.rows,
      page,
      limit,
      total: Number(countResult.rows[0]?.total || 0),
      filter_options: { leads: leadResult.rows },
    });
  } catch (e) {
    return next(e);
  }
}

router.get('/', authRequired, tenantContext, applyScope, listTasks);

// ── PATCH /v1/tasks/:id ───────────────────────────────────────────────────────
const patchSchema = z
  .object({
    title: z.string().trim().min(1).max(200),
    type: z.enum(TASK_TYPES).nullable(),
    description: z.string().max(5000).nullable(),
    due_at: z.coerce.date().nullable(),
    status: z.enum(TASK_STATUS),
    assigned_to_user_id: z.string().uuid().nullable(),
  })
  .partial()
  .strict();

router.patch('/:id', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });

  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const data = parsed.data;

  const sets = [];
  const params = [];
  const setP = (col, val) => { params.push(val); sets.push(`${col} = $${params.length}`); };
  for (const [col, val] of Object.entries(data)) setP(col, val);

  // completed_at tracks status: entering 'completed' stamps it (idempotently);
  // moving back to any other status clears it.
  if ('status' in data) {
    if (data.status === 'completed') sets.push('completed_at = COALESCE(completed_at, now())');
    else sets.push('completed_at = NULL');
  }
  if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });

  params.push(req.auth.tenantId, id);
  const tenantIdx = params.length - 1;
  const idIdx = params.length;
  const scopeClause = req.scope.taskClause(params, req.auth.tenantId);

  try {
    // Day 121 — task.completed must fire only on a REAL transition, not on re-PATCHing an
    // already-completed task. Capture the prior status under a row lock when completing;
    // FOR UPDATE serializes concurrent completes so only the first observes the transition.
    let completedTransition = false;
    if (data.status === 'completed') {
      const pcParams = [req.auth.tenantId, id];
      const pcScope = req.scope.taskClause(pcParams, req.auth.tenantId);
      const prev = await req.db.query(
        `SELECT status FROM anvatrix.tasks
          WHERE tenant_id = $1 AND id = $2${pcScope ? ` AND ${pcScope}` : ''}
          FOR UPDATE`,
        pcParams
      );
      if (prev.rows.length && prev.rows[0].status !== 'completed') completedTransition = true;
    }

    const { rows } = await req.db.query(
      `UPDATE anvatrix.tasks SET ${sets.join(', ')}
        WHERE tenant_id = $${tenantIdx} AND id = $${idIdx}${scopeClause ? ` AND ${scopeClause}` : ''}
        RETURNING *`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const task = rows[0];

    // Day 17 — keep reminders in sync, in the SAME txn. Terminal status → drop the
    // pending ones; a due_at / assignee / (re)open change → rebuild from the new
    // state. reschedule()/schedule() self-skip when due_at is null/past or the task
    // is unassigned, so a cleared due_at ends with just the cancel.
    const reminders = require('../services/reminders');
    if (task.status === 'completed' || task.status === 'cancelled') {
      await reminders.cancel(req.db, task.id);
    } else if ('due_at' in data || 'assigned_to_user_id' in data || 'status' in data) {
      await reminders.reschedule(req.db, task);
    }

    // The lead's "Next follow-up" follows its open tasks: a new due time, or the task being
    // finished / cancelled / reopened, can all change which follow-up is next. Same txn.
    if (task.customer_id && ('due_at' in data || 'status' in data)) {
      await require('../services/followUpSync').syncNextFollowUp(req.db, req.auth.tenantId, task.customer_id);
    }

    // Day 121 — task.completed trigger: only on a real (other → completed) transition.
    if (completedTransition && task.status === 'completed') {
      await eventBus.emit(req, {
        eventType: 'task.completed',
        entityType: 'task',
        entityId: task.id,
        payload: {
          customer_id: task.customer_id,
          assigned_to_user_id: task.assigned_to_user_id,
          type: task.type,
        },
      });
    }
    return res.json({ task });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
module.exports._test = { listSchema, listTasks };
