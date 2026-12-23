// ============================================================================
// CRM-Lite calling — 23-Dec-2026, owner request.
// ============================================================================
//   GET   /v1/calling/summary            my calls today per duty (admin: the whole company)
//   GET   /v1/calling/tasks              the calling list (?duty=&date=&status=&user_id=&page=)
//   PATCH /v1/calling/tasks/:id          what happened on the call { outcome, note }
//   POST  /v1/calling/tasks/assign       admin: give calls to somebody else { task_ids, user_id }
//   GET   /v1/calling/duties             admin: who does which calling
//   PUT   /v1/calling/duties/:userId     admin: set one person's duties { duties: [...] }
//   GET   /v1/calling/report             admin: per day / per person — listed, called, spoke
//   GET   /v1/calling/report.csv         admin: the same period, one line per call
//
// A person sees and updates only the calls given to them; owner/admin see everybody's. Whether a
// call was actually MADE is read from the phone's own call log (call_logs, by number and person),
// so "called" does not depend on anybody ticking a box.
// The list is built by services/callingTasks.js from the ERP mirror.
// ============================================================================

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { KINDS, DUTIES, OUTCOMES, assignUnassigned } = require('../services/callingTasks');

const router = express.Router();

const ADMIN = requireRole('super_admin', 'admin');
const isAdmin = (req) => req.auth.role === 'super_admin' || req.auth.role === 'admin';
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const DUTY_NAMES = Object.keys(DUTIES);
const PAGE_SIZE = 100;
const TZ_SQL = `COALESCE(NULLIF(tn.settings->>'timezone', ''), 'Asia/Kolkata')`;
// Outcomes that mean the customer was actually spoken to.
const SPOKE = ['spoke', 'wished', 'will_pay', 'paid', 'call_back', 'not_interested'];

// The phone's own record of calls from the person the call is given to, to that number, from the
// day the call was listed (a month for kitty, a week for the rest).
const CALLS_SQL = `
  LEFT JOIN LATERAL (
    SELECT count(*)::int AS calls,
           count(*) FILTER (WHERE cl.duration_seconds > 0)::int AS connected,
           COALESCE(sum(cl.duration_seconds), 0)::int AS talk_seconds,
           max(cl.occurred_at) AS last_call_at
      FROM anvatrix.call_logs cl
     WHERE cl.tenant_id = t.tenant_id
       AND cl.agent_user_id = t.assigned_to_user_id
       AND cl.phone_e164 = '+91' || t.mobile10
       AND cl.occurred_at >= (t.due_date::timestamp AT TIME ZONE ${TZ_SQL})
       AND cl.occurred_at < ((t.due_date + CASE WHEN t.kind = 'kitty' THEN 32 ELSE 8 END)::timestamp AT TIME ZONE ${TZ_SQL})
  ) cl ON TRUE`;

const FROM_SQL = `
    FROM anvatrix.calling_tasks t
    JOIN anvatrix.tenants tn ON tn.id = t.tenant_id
    LEFT JOIN anvatrix.users u ON u.id = t.assigned_to_user_id AND u.tenant_id = t.tenant_id
    ${CALLS_SQL}`;

const CALLED_SQL = `(COALESCE(cl.calls, 0) > 0 OR t.outcome IS NOT NULL)`;
const SPOKE_SQL = `(COALESCE(cl.connected, 0) > 0 OR t.outcome = ANY('{${SPOKE.join(',')}}'::text[]))`;

function shape(r) {
  return {
    id: r.id,
    kind: r.kind,
    due_date: r.due_date,
    customer_name: r.customer_name,
    mobile: r.mobile10,
    showroom_code: r.branch_code,
    detail: r.detail || {},
    assigned_to_user_id: r.assigned_to_user_id,
    assigned_to_name: r.assigned_to_name || null,
    status: r.status,
    outcome: r.outcome,
    note: r.note,
    completed_at: r.completed_at,
    calls: r.calls || 0,
    connected_calls: r.connected || 0,
    talk_seconds: r.talk_seconds || 0,
    last_call_at: r.last_call_at || null,
  };
}

async function today(req) {
  const { rows } = await req.db.query(
    `SELECT to_char(now() AT TIME ZONE ${TZ_SQL}, 'YYYY-MM-DD') AS today FROM anvatrix.tenants tn WHERE tn.id = $1`,
    [req.auth.tenantId]
  );
  return rows[0] ? rows[0].today : null;
}

// Which calls belong on the list for `date`: today's, plus the ones still not made from the last
// six days. Kitty runs by month — every call of that month.
function windowClause(duty, dateParam) {
  if (duty === 'kitty') return `t.dedupe_key LIKE 'kt:' || left(${dateParam}::text, 7) || ':%'`;
  return `(t.due_date = ${dateParam}::date
           OR (t.status = 'pending' AND t.due_date < ${dateParam}::date AND t.due_date >= ${dateParam}::date - 6))`;
}

// ── GET /v1/calling/summary ───────────────────────────────────────────────────
router.get('/summary', authRequired, tenantContext, async (req, res, next) => {
  const tenantId = req.auth.tenantId;
  try {
    const day = await today(req);
    if (!day) return res.status(404).json({ error: 'not_found' });
    const mine = !isAdmin(req);
    const { rows: dutyRows } = await req.db.query(
      `SELECT kind FROM anvatrix.calling_duties WHERE tenant_id = $1 AND user_id = $2`,
      [tenantId, req.auth.userId]
    );
    const duties = [];
    for (const duty of DUTY_NAMES) {
      const params = [tenantId, DUTIES[duty], day];
      let who = '';
      if (mine) {
        params.push(req.auth.userId);
        who = ` AND t.assigned_to_user_id = $${params.length}`;
      }
      // eslint-disable-next-line no-await-in-loop
      const { rows } = await req.db.query(
        `SELECT count(*)::int AS total,
                count(*) FILTER (WHERE t.status = 'pending' AND NOT ${CALLED_SQL})::int AS pending,
                count(*) FILTER (WHERE ${CALLED_SQL})::int AS called,
                count(*) FILTER (WHERE t.assigned_to_user_id IS NULL AND t.status = 'pending')::int AS unassigned
           ${FROM_SQL}
          WHERE t.tenant_id = $1 AND t.kind = ANY($2::text[]) AND t.status <> 'closed'
            AND ${windowClause(duty, '$3')}${who}`,
        params
      );
      duties.push({ duty, ...rows[0] });
    }
    return res.json({
      today: day,
      scope: mine ? 'mine' : 'all',
      my_duties: dutyRows.map((r) => r.kind),
      duties,
    });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/calling/tasks ─────────────────────────────────────────────────────
router.get('/tasks', authRequired, tenantContext, async (req, res, next) => {
  const duty = String(req.query.duty || 'thank_you');
  if (!DUTY_NAMES.includes(duty)) return res.status(400).json({ error: 'invalid_duty' });
  const { date, status } = req.query;
  if (date !== undefined && !DATE_RE.test(String(date))) return res.status(400).json({ error: 'invalid_date' });
  if (status !== undefined && !['pending', 'done', 'all'].includes(String(status))) {
    return res.status(400).json({ error: 'invalid_status' });
  }
  const userId = req.query.user_id;
  if (userId !== undefined && userId !== 'unassigned' && !UUID_RE.test(String(userId))) {
    return res.status(400).json({ error: 'invalid_user' });
  }
  const q = String(req.query.q || '').trim().slice(0, 60);
  const page = Math.max(1, Math.min(10000, parseInt(req.query.page, 10) || 1));
  const tenantId = req.auth.tenantId;
  try {
    const day = date || (await today(req));
    if (!day) return res.status(404).json({ error: 'not_found' });
    const params = [tenantId, DUTIES[duty], day];
    let where = `t.tenant_id = $1 AND t.kind = ANY($2::text[]) AND t.status <> 'closed' AND ${windowClause(duty, '$3')}`;
    if (!isAdmin(req)) {
      params.push(req.auth.userId);
      where += ` AND t.assigned_to_user_id = $${params.length}`;
    } else if (userId === 'unassigned') {
      where += ' AND t.assigned_to_user_id IS NULL';
    } else if (userId) {
      params.push(userId);
      where += ` AND t.assigned_to_user_id = $${params.length}`;
    }
    if (q) {
      params.push(`%${q.replace(/[\\%_]/g, '\\$&')}%`);
      where += ` AND (t.customer_name ILIKE $${params.length} OR t.mobile10 LIKE $${params.length})`;
    }
    const counts = (await req.db.query(
      `SELECT count(*)::int AS total,
              count(*) FILTER (WHERE t.status = 'pending' AND NOT ${CALLED_SQL})::int AS pending,
              count(*) FILTER (WHERE ${CALLED_SQL})::int AS called,
              count(*) FILTER (WHERE ${SPOKE_SQL})::int AS spoke
         ${FROM_SQL} WHERE ${where}`,
      params
    )).rows[0];

    let listWhere = where;
    if (status === 'pending') listWhere += ` AND t.status = 'pending' AND NOT ${CALLED_SQL}`;
    if (status === 'done') listWhere += ` AND ${CALLED_SQL}`;
    params.push(PAGE_SIZE + 1, (page - 1) * PAGE_SIZE);
    const { rows } = await req.db.query(
      `SELECT t.id, t.kind, to_char(t.due_date, 'YYYY-MM-DD') AS due_date, t.customer_name, t.mobile10,
              t.branch_code, t.detail, t.assigned_to_user_id, u.name AS assigned_to_name, t.status,
              t.outcome, t.note, t.completed_at, cl.calls, cl.connected, cl.talk_seconds, cl.last_call_at
         ${FROM_SQL}
        WHERE ${listWhere}
        ORDER BY (t.status = 'pending' AND NOT ${CALLED_SQL}) DESC,
                 COALESCE((t.detail->>'pending')::int, 0) DESC, t.due_date DESC, t.customer_name, t.id
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    return res.json({
      duty,
      date: day,
      scope: isAdmin(req) ? 'all' : 'mine',
      counts,
      page,
      has_more: rows.length > PAGE_SIZE,
      data: rows.slice(0, PAGE_SIZE).map(shape),
    });
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/calling/tasks/:id ───────────────────────────────────────────────
const outcomeSchema = z.object({
  outcome: z.enum(OUTCOMES).nullable(),
  note: z.string().trim().max(500).nullable().optional(),
}).strict();

router.patch('/tasks/:id', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = outcomeSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    const { rows: cur } = await req.db.query(
      `SELECT id, assigned_to_user_id, status FROM anvatrix.calling_tasks
        WHERE tenant_id = $1 AND id = $2 FOR UPDATE`,
      [tenantId, id]
    );
    // Somebody else's call does not exist as far as this person is concerned.
    if (!cur[0] || (!isAdmin(req) && cur[0].assigned_to_user_id !== req.auth.userId)) {
      return res.status(404).json({ error: 'not_found' });
    }
    if (cur[0].status === 'closed') return res.status(409).json({ error: 'task_closed' });
    await req.db.query(
      `UPDATE anvatrix.calling_tasks
          SET outcome = $3,
              note = CASE WHEN $4::boolean THEN $5 ELSE note END,
              status = CASE WHEN $3::text IS NULL THEN 'pending' ELSE 'done' END,
              completed_at = CASE WHEN $3::text IS NULL THEN NULL ELSE now() END,
              completed_by = CASE WHEN $3::text IS NULL THEN NULL ELSE $6::uuid END
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, id, d.outcome, d.note !== undefined, d.note || null, req.auth.userId]
    );
    const { rows } = await req.db.query(
      `SELECT t.id, t.kind, to_char(t.due_date, 'YYYY-MM-DD') AS due_date, t.customer_name, t.mobile10,
              t.branch_code, t.detail, t.assigned_to_user_id, u.name AS assigned_to_name, t.status,
              t.outcome, t.note, t.completed_at, cl.calls, cl.connected, cl.talk_seconds, cl.last_call_at
         ${FROM_SQL} WHERE t.tenant_id = $1 AND t.id = $2`,
      [tenantId, id]
    );
    return res.json({ task: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/calling/tasks/assign ─────────────────────────────────────────────
const assignSchema = z.object({
  task_ids: z.array(z.string().uuid()).min(1).max(500),
  user_id: z.string().uuid().nullable(),
}).strict();

router.post('/tasks/assign', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = assignSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (d.user_id) {
      const { rows } = await req.db.query(
        `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND is_active`,
        [tenantId, d.user_id]
      );
      if (rows.length === 0) return res.status(400).json({ error: 'invalid_user' });
    }
    const { rowCount } = await req.db.query(
      `UPDATE anvatrix.calling_tasks
          SET assigned_to_user_id = $3
        WHERE tenant_id = $1 AND id = ANY($2::uuid[]) AND status = 'pending'`,
      [tenantId, d.task_ids, d.user_id]
    );
    return res.json({ moved: rowCount });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/calling/duties ────────────────────────────────────────────────────
router.get('/duties', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT u.id, u.name, u.emp_code, u.role::text AS role, dg.name AS designation,
              COALESCE((SELECT array_agg(d.kind ORDER BY d.kind) FROM anvatrix.calling_duties d
                         WHERE d.tenant_id = u.tenant_id AND d.user_id = u.id), '{}') AS duties,
              (SELECT count(*)::int FROM anvatrix.calling_tasks t
                WHERE t.tenant_id = u.tenant_id AND t.assigned_to_user_id = u.id AND t.status = 'pending') AS pending
         FROM anvatrix.users u
         LEFT JOIN anvatrix.designations dg ON dg.id = u.designation_id AND dg.tenant_id = u.tenant_id
        WHERE u.tenant_id = $1 AND u.is_active AND u.role::text <> 'super_admin'
        ORDER BY (SELECT count(*) FROM anvatrix.calling_duties d WHERE d.tenant_id = u.tenant_id AND d.user_id = u.id) DESC,
                 u.name, u.id`,
      [req.auth.tenantId]
    );
    return res.json({ duties: DUTY_NAMES, data: rows });
  } catch (e) {
    return next(e);
  }
});

// ── PUT /v1/calling/duties/:userId ────────────────────────────────────────────
const dutiesSchema = z.object({ duties: z.array(z.enum(DUTY_NAMES)).max(DUTY_NAMES.length) }).strict();

router.put('/duties/:userId', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { userId } = req.params;
  if (!UUID_RE.test(userId)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = dutiesSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const wanted = [...new Set(parsed.data.duties)];
  const tenantId = req.auth.tenantId;
  try {
    const { rows } = await req.db.query(
      `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND is_active`,
      [tenantId, userId]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    await req.db.query(
      `DELETE FROM anvatrix.calling_duties WHERE tenant_id = $1 AND user_id = $2 AND NOT (kind = ANY($3::text[]))`,
      [tenantId, userId, wanted]
    );
    await req.db.query(
      `INSERT INTO anvatrix.calling_duties (tenant_id, user_id, kind)
       SELECT $1, $2, k FROM unnest($3::text[]) AS k
       ON CONFLICT (tenant_id, user_id, kind) DO NOTHING`,
      [tenantId, userId, wanted]
    );
    // Calls of a duty this person no longer has go back into the pool, and the pool (with
    // anything that was waiting for a holder) is shared out again.
    const kept = wanted.flatMap((w) => DUTIES[w]);
    await req.db.query(
      `UPDATE anvatrix.calling_tasks SET assigned_to_user_id = NULL
        WHERE tenant_id = $1 AND assigned_to_user_id = $2 AND status = 'pending' AND NOT (kind = ANY($3::text[]))`,
      [tenantId, userId, kept]
    );
    const assigned = await assignUnassigned(req.db, tenantId);
    return res.json({ user_id: userId, duties: wanted.sort(), assigned });
  } catch (e) {
    return next(e);
  }
});

// ── report ────────────────────────────────────────────────────────────────────
function reportRange(req, res, day) {
  const { from, to } = req.query;
  for (const d of [from, to]) {
    if (d !== undefined && !DATE_RE.test(String(d))) {
      res.status(400).json({ error: 'invalid_date' });
      return null;
    }
  }
  const range = { from: from || day, to: to || day };
  if (range.from > range.to) {
    res.status(400).json({ error: 'invalid_date_range' });
    return null;
  }
  return range;
}

// Thank-you / birthday / anniversary by the day they were due; kitty by the month of `to`.
const REPORT_WHERE = `t.tenant_id = $1 AND t.status <> 'closed'
  AND ((t.kind <> 'kitty' AND t.due_date BETWEEN $2::date AND $3::date)
       OR (t.kind = 'kitty' AND t.dedupe_key LIKE 'kt:' || left($3::text, 7) || ':%'))`;

router.get('/report', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const tenantId = req.auth.tenantId;
  try {
    const day = await today(req);
    if (!day) return res.status(404).json({ error: 'not_found' });
    const range = reportRange(req, res, day);
    if (!range) return undefined;
    const params = [tenantId, range.from, range.to];
    const { rows } = await req.db.query(
      `SELECT t.kind, t.assigned_to_user_id AS user_id, u.name AS user_name,
              count(*)::int AS listed,
              count(*) FILTER (WHERE ${CALLED_SQL})::int AS called,
              count(*) FILTER (WHERE ${SPOKE_SQL})::int AS spoke,
              count(*) FILTER (WHERE t.status = 'pending' AND NOT ${CALLED_SQL})::int AS pending,
              COALESCE(sum(cl.talk_seconds), 0)::int AS talk_seconds,
              COALESCE(sum((t.detail->>'amount')::numeric) FILTER (WHERE t.kind IN ('thank_you', 'kitty')), 0) AS amount
         ${FROM_SQL}
        WHERE ${REPORT_WHERE}
        GROUP BY t.kind, t.assigned_to_user_id, u.name
        ORDER BY t.kind, u.name NULLS LAST`,
      params
    );
    const kinds = KINDS.map((kind) => {
      const mine = rows.filter((r) => r.kind === kind);
      const sum = (k) => mine.reduce((n, r) => n + Number(r[k]), 0);
      return {
        kind,
        listed: sum('listed'),
        called: sum('called'),
        spoke: sum('spoke'),
        pending: sum('pending'),
        unassigned: mine.filter((r) => r.user_id == null).reduce((n, r) => n + r.listed, 0),
        talk_seconds: sum('talk_seconds'),
        amount: sum('amount'),
        people: mine.filter((r) => r.user_id != null).map((r) => ({
          user_id: r.user_id,
          name: r.user_name,
          listed: r.listed,
          called: r.called,
          spoke: r.spoke,
          pending: r.pending,
          talk_seconds: r.talk_seconds,
        })),
      };
    });
    return res.json({ from: range.from, to: range.to, kitty_month: range.to.slice(0, 7), kinds });
  } catch (e) {
    return next(e);
  }
});

// Formula-injection-safe, always-quoted cell (the house csvCell).
function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

const KIND_LABEL = { thank_you: 'Thank you', birthday: 'Birthday', anniversary: 'Anniversary', kitty: 'Kitty instalment' };
const OUTCOME_LABEL = {
  spoke: 'Spoke', wished: 'Wished', will_pay: 'Will pay', paid: 'Already paid', no_answer: 'No answer',
  call_back: 'Call back', wrong_number: 'Wrong number', not_interested: 'Not interested',
};

function detailText(kind, detail) {
  const d = detail || {};
  if (kind === 'thank_you') {
    const bills = (d.bills || []).map((b) => b.number).join(' + ');
    return `Bought for ${Math.round(Number(d.amount) || 0)} on ${d.bill_date || ''}${bills ? ` (bill ${bills})` : ''}`;
  }
  if (kind === 'kitty') {
    return (d.accounts || []).map((a) => `${a.scheme || ''} ${a.account || ''}: ${a.pending} pending`).join('; ');
  }
  return (d.names || []).join(', ');
}

router.get('/report.csv', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const tenantId = req.auth.tenantId;
  try {
    const day = await today(req);
    if (!day) return res.status(404).json({ error: 'not_found' });
    const range = reportRange(req, res, day);
    if (!range) return undefined;
    const { rows } = await req.db.query(
      `SELECT t.kind, to_char(t.due_date, 'DD-Mon-YYYY') AS due, t.customer_name, t.mobile10, t.branch_code,
              t.detail, u.name AS user_name, t.outcome, t.note, cl.calls, cl.connected, cl.talk_seconds
         ${FROM_SQL}
        WHERE ${REPORT_WHERE}
        ORDER BY t.kind, t.due_date, u.name NULLS LAST, t.customer_name
        LIMIT 50000`,
      [tenantId, range.from, range.to]
    );
    const lines = [['Date', 'Calling type', 'Customer', 'Mobile', 'Showroom', 'Reason', 'Given to',
      'Calls made', 'Calls connected', 'Talk time (seconds)', 'Result', 'Note'].map(csvCell).join(',')];
    for (const r of rows) {
      lines.push([r.due, KIND_LABEL[r.kind] || r.kind, r.customer_name, r.mobile10, r.branch_code,
        detailText(r.kind, r.detail), r.user_name || 'Not given to anyone', r.calls || 0, r.connected || 0,
        r.talk_seconds || 0, OUTCOME_LABEL[r.outcome] || '', r.note || ''].map(csvCell).join(','));
    }
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', `attachment; filename="calling-report-${range.from}-to-${range.to}.csv"`);
    return res.send(`\uFEFF${lines.join('\n')}\n`);
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
module.exports._test = { detailText, windowClause };
