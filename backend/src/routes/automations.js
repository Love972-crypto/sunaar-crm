'use strict';
// ============================================================================
// Automation rule CRUD (Day 123 · §6.2/§7.11). Mounted at /v1/automations. Admin-only.
// Lets a tenant create/list/update/delete workflow rules (trigger + JSONLogic conditions +
// actions). This is the surface the Day-126 visual builder drives — and the end-to-end test
// harness for the engine (create a rule → an event fires → consume() matches it).
//
// RLS: authRequired + tenantContext + requireRole, so handlers run on req.db (the RLS-scoped
// app role). A forgotten tenant filter therefore fails CLOSED (the tenant_iso_ policy pins rows)
// — the OPPOSITE of an adminPool route's USING(true) footgun. NEVER use adminPool here.
//
// Write-time safety gates (the SHARED cross-tenant dispatcher evaluates these rules later):
//   • trigger.event_type MUST be a known bus trigger (eventBus.DOMAIN_EVENT_TYPES) — a rule for a
//     type nothing emits is dead.  • conditions pass the SAFE bounded jsonLogic.validate (422).
//   • actions array + bytes capped.  • a per-tenant enabled-rule ceiling (409) bounds the
//     dispatcher's per-event load.  Day 124 will validate action TYPES; today `actions` is inert.
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const eventBus = require('../services/eventBus');
const jsonLogic = require('../services/jsonLogic');
const { webhookUrlError } = require('../services/actionExecutor');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const RULES = config.automationRules;

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const COLS = 'id, name, enabled, trigger, actions, priority, dedupe_key, created_by, created_at, updated_at';
const EVENT_TYPES = [...eventBus.DOMAIN_EVENT_TYPES];
const UUID_RE = /^[0-9a-f-]{36}$/i;

const triggerSchema = z.object({
  event_type: z.enum(EVENT_TYPES),
  conditions: z.unknown().optional(), // JSONLogic subset — validated by jsonLogic.validate below
  idle_minutes: z.number().int().positive().max(525600).optional(), // required iff event_type=customer.idle
}).strict();

// Per-TYPE action validation (Day 124): a discriminated union so an unknown type or a stray/missing
// param fails LOUDLY at write time with the action's type in the error — never a silent no-op at 2am.
const LIFECYCLE = ['lead', 'opportunity', 'customer', 'won', 'lost'];
const actionSchema = z.discriminatedUnion('type', [
  z.object({ type: z.literal('assign_lead'), params: z.object({
    only_if_unassigned: z.boolean().optional(), city: z.string().trim().max(120).optional(),
  }).strict().default({}) }).strict(),
  z.object({ type: z.literal('create_task'), params: z.object({
    title: z.string().trim().min(1).max(200),
    type: z.enum(['call', 'meeting', 'whatsapp', 'email', 'sms', 'site_visit', 'demo', 'other']).optional(), // match anvatrix.task_type enum: reject at save, not on every fire

    due_in_minutes: z.number().int().positive().max(525600).optional(), assigned_to_user_id: z.string().uuid().optional(),
  }).strict() }).strict(),
  z.object({ type: z.literal('tag_add'), params: z.object({ tag: z.string().trim().min(1).max(50) }).strict() }).strict(),
  z.object({ type: z.literal('move_stage'), params: z.object({ lifecycle_stage: z.enum(LIFECYCLE) }).strict() }).strict(),
  z.object({ type: z.literal('escalate'), params: z.object({ note: z.string().trim().max(500).optional() }).strict().default({}) }).strict(),
  z.object({ type: z.literal('send_template'), params: z.object({
    template_name: z.string().trim().min(1).max(512), language: z.string().trim().min(2).max(10),
    message_type: z.enum(['promo', 'txn']).optional(), params: z.array(z.string().max(1000)).max(20).optional(),
  }).strict() }).strict(),
  z.object({ type: z.literal('webhook_call'), params: z.object({
    url: z.string().trim().url().max(2000), method: z.enum(['POST', 'GET']).optional(),
    headers: z.record(z.string()).optional(), body: z.record(z.unknown()).optional(),
  }).strict() }).strict(),
]);

const createSchema = z.object({
  name: z.string().trim().min(1).max(120),
  enabled: z.boolean().optional().default(true),
  trigger: triggerSchema,
  actions: z.array(actionSchema).max(RULES.maxActions).optional().default([]),
  priority: z.number().int().min(0).max(100000).optional().default(100),
  dedupe_key: z.string().trim().min(1).max(200).optional(),
}).strict();

const patchSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  enabled: z.boolean().optional(),
  trigger: triggerSchema.optional(),
  actions: z.array(actionSchema).max(RULES.maxActions).optional(),
  priority: z.number().int().min(0).max(100000).optional(),
  dedupe_key: z.string().trim().min(1).max(200).nullable().optional(),
}).strict();

// Shared write-time validation beyond zod's shape: idle needs a window; conditions must pass the
// bounded safe-op allowlist; actions must not exceed the byte cap. Returns an error string or null.
function deepValidate({ trigger, actions }) {
  if (trigger) {
    if (trigger.event_type === 'customer.idle' && !trigger.idle_minutes) {
      return 'idle_minutes_required_for_customer_idle';
    }
    if (trigger.conditions !== undefined && trigger.conditions !== null) {
      const v = jsonLogic.validate(trigger.conditions, {
        maxBytes: RULES.maxConditionBytes, maxDepth: RULES.maxConditionDepth, maxNodes: RULES.maxConditionNodes,
      });
      if (!v.ok) return v.error;
    }
  }
  if (actions !== undefined) {
    if (JSON.stringify(actions).length > RULES.maxActionsBytes) return `actions_too_large_max_${RULES.maxActionsBytes}b`;
    // attendance.* events have no customer → only webhook_call makes sense. (On PATCH without a
    // trigger we can't know the event_type, so this compat check only runs when trigger is present.)
    const isAttendance = trigger && String(trigger.event_type || '').startsWith('attendance.');
    for (let i = 0; i < actions.length; i += 1) {
      const a = actions[i];
      if (isAttendance && a.type !== 'webhook_call') return `action_${i}_incompatible_with_attendance_trigger`;
      if (a.type === 'webhook_call') {
        const e = webhookUrlError(a.params.url);
        if (e) return `action_${i}_${e}`;
      }
    }
  }
  return null;
}

// Count a tenant's currently-enabled rules (for the ceiling). On req.db (RLS-scoped).
async function enabledCount(db) {
  return Number((await db.query(`SELECT count(*)::int n FROM anvatrix.automations WHERE enabled = TRUE`)).rows[0].n);
}

// ── GET /v1/automations ─────────────────────────────────────────────────────
router.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.automations ORDER BY priority ASC, created_at ASC, id ASC`
    );
    return res.json({ data: rows });
  } catch (e) { return next(e); }
});

// ── Automation RUN history (Day 129 ops dashboard) ──────────────────────────
// Read-only views over automation_runs (the per-event execution rollup). DECLARED BEFORE the /:id write
// routes. This is where blocked/failed action outcomes — previously invisible in-app — finally surface.
const RUN_COLS = `id, event_id, event_type, outcome, matched_rule_count,
  actions_done, actions_failed, actions_blocked, actions_skipped, last_error,
  occurred_at, processed_at, latency_ms`;
const RUN_OUTCOMES = ['processed', 'generation_cap', 'error'];
const RUN_VISIBLE_OUTCOMES = ['processed', 'blocked', 'failed', 'guard_stopped'];

const runDateParam = z.string().trim().min(1).max(64).refine(
  (value) => !Number.isNaN(new Date(value).getTime()),
  { message: 'invalid_date' }
);
const runPositiveIntegerParam = z.string().regex(/^[1-9]\d*$/).refine(
  (value) => Number.isSafeInteger(Number(value)),
  { message: 'invalid_integer' }
);
const runListQuerySchema = z.object({
  event_type: z.enum(EVENT_TYPES).optional(),
  // Legacy clients may still request a raw rollup outcome. The page uses outcome_state,
  // whose values exactly match the visible chip precedence.
  outcome: z.enum(RUN_OUTCOMES).optional(),
  outcome_state: z.enum(RUN_VISIBLE_OUTCOMES).optional(),
  has_failures: z.enum(['true', 'false']).optional(),
  from: runDateParam.optional(),
  to: runDateParam.optional(),
  cursor: z.string().trim().min(1).max(512).optional(),
  page: runPositiveIntegerParam.optional(),
  limit: runPositiveIntegerParam.optional(),
}).strict().superRefine((query, ctx) => {
  if (query.limit && Number(query.limit) > 200) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['limit'], message: 'limit_too_large' });
  }
  if (query.page && query.cursor) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['cursor'], message: 'cursor_with_page' });
  }
  if (query.from && query.to && new Date(query.from).getTime() > new Date(query.to).getTime()) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['to'], message: 'invalid_date_range' });
  }
});

function buildRunFilters(q) {
  const where = [];
  const params = [];
  if (q.event_type) { params.push(q.event_type); where.push(`event_type = $${params.length}`); }
  if (q.outcome && RUN_OUTCOMES.includes(String(q.outcome))) { params.push(String(q.outcome)); where.push(`outcome = $${params.length}`); }
  if (q.outcome_state === 'failed') {
    where.push(`(outcome = 'error' OR actions_failed > 0)`);
  } else if (q.outcome_state === 'blocked') {
    where.push(`(outcome <> 'error' AND actions_failed = 0 AND actions_blocked > 0)`);
  } else if (q.outcome_state === 'guard_stopped') {
    where.push(`(outcome = 'generation_cap' AND actions_failed = 0 AND actions_blocked = 0)`);
  } else if (q.outcome_state === 'processed') {
    where.push(`(outcome NOT IN ('error', 'generation_cap') AND actions_failed = 0 AND actions_blocked = 0)`);
  }
  // "What went wrong" view: any run with a failed/blocked action OR a hard error outcome.
  if (String(q.has_failures) === 'true') where.push(`(actions_failed > 0 OR actions_blocked > 0 OR outcome = 'error')`);
  if (q.from) { params.push(new Date(q.from).toISOString()); where.push(`occurred_at >= $${params.length}`); }
  if (q.to) { params.push(new Date(q.to).toISOString()); where.push(`occurred_at <= $${params.length}`); }
  return { where, params };
}
// Opaque keyset cursor over (occurred_at, id) — id is a UUID (non-monotonic), so the composite is the
// only stable order. base64url("<isoOccurredAt>|<uuid>"). Mirrors routes/auditLog.js exactly.
function encodeRunCursor(r) { return Buffer.from(`${new Date(r.occurred_at).toISOString()}|${r.id}`).toString('base64url'); }
function decodeRunCursor(s) {
  try {
    const [at, id] = Buffer.from(String(s), 'base64url').toString('utf8').split('|');
    if (at && id && UUID_RE.test(id) && !Number.isNaN(new Date(at).getTime())) return { at, id };
  } catch (_) { /* fallthrough */ }
  return null;
}

// ── GET /v1/automations/runs/summary ── (KPI counts over a rolling window; literal path → before /runs) ──
router.get('/runs/summary', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const hours = Math.min(Math.max(parseInt(req.query.hours, 10) || 24, 1), 720);
    const { rows } = await req.db.query(
      `SELECT count(*)::int AS total,
              count(*) FILTER (WHERE outcome = 'processed')::int      AS processed,
              count(*) FILTER (WHERE outcome = 'generation_cap')::int AS generation_cap,
              count(*) FILTER (WHERE outcome = 'error')::int          AS error,
              COALESCE(sum(actions_done), 0)::int    AS actions_done,
              COALESCE(sum(actions_failed), 0)::int  AS actions_failed,
              COALESCE(sum(actions_blocked), 0)::int AS actions_blocked,
              COALESCE(sum(actions_skipped), 0)::int AS actions_skipped
         FROM anvatrix.automation_runs
        WHERE occurred_at >= now() - ($1 * interval '1 hour')`,
      [hours]
    );
    const s = rows[0];
    return res.json({
      window_hours: hours,
      total: s.total,
      by_outcome: { processed: s.processed, generation_cap: s.generation_cap, error: s.error },
      actions: { done: s.actions_done, failed: s.actions_failed, blocked: s.actions_blocked, skipped: s.actions_skipped },
    });
  } catch (e) { return next(e); }
});

// ── GET /v1/automations/runs ── (keyset-paginated; filters: outcome, has_failures, from/to) ──
// The Event filter must never be inferred from whichever 50 rows happen to be visible. This
// literal endpoint returns the same catalogue that validates automation triggers and list queries.
router.get('/runs/event-types', authRequired, readLimiter, tenantContext, ADMIN, (_req, res) =>
  res.json({ event_types: EVENT_TYPES })
);

router.get('/runs', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = runListQuerySchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const query = parsed.data;
  const cursor = query.cursor ? decodeRunCursor(query.cursor) : null;
  if (query.cursor && !cursor) return res.status(400).json({ error: 'invalid_query' });
  try {
    const { where, params } = buildRunFilters(query);
    const limit = query.limit ? Number(query.limit) : 50;
    if (query.page !== undefined) {
      const pageNumber = Number(query.page);
      const offset = (pageNumber - 1) * limit;
      if (!Number.isSafeInteger(offset)) {
        return res.status(400).json({ error: 'invalid_query' });
      }
      const fromWhere = `FROM anvatrix.automation_runs
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}`;
      const listParams = [...params, limit, offset];
      const [countRes, listRes] = await Promise.all([
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
        req.db.query(
          `SELECT ${RUN_COLS} ${fromWhere}
            ORDER BY occurred_at DESC, id DESC
            LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
          listParams
        ),
      ]);
      return res.json({
        data: listRes.rows,
        page: pageNumber,
        limit,
        total: countRes.rows[0].total,
      });
    }
    if (cursor) {
      params.push(cursor.at); params.push(cursor.id);
      where.push(`(occurred_at, id) < ($${params.length - 1}::timestamptz, $${params.length}::uuid)`);
    }
    const { rows } = await req.db.query(
      `SELECT ${RUN_COLS} FROM anvatrix.automation_runs
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}
        ORDER BY occurred_at DESC, id DESC
        LIMIT ${limit + 1}`,
      params
    );
    const hasMore = rows.length > limit;
    const page = rows.slice(0, limit);
    return res.json({ data: page, next_cursor: hasMore ? encodeRunCursor(page[page.length - 1]) : null });
  } catch (e) { return next(e); }
});

// ── GET /v1/automations/runs/:eventId/actions ── (drill: per-action outcomes incl. last_error) ──
router.get('/runs/:eventId/actions', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { eventId } = req.params;
  if (!UUID_RE.test(eventId)) return res.status(400).json({ error: 'invalid_id' });
  try {
    // RLS (req.db, tenant_iso_) auto-scopes to the caller's tenant — a cross-tenant event_id returns [].
    // One event can match up to maxEnabledPerTenant rules × maxActions each — cap the drill so a
    // pathological fan-out can't return thousands of rows in one response (the UI shows per-action detail).
    const { rows } = await req.db.query(
      `SELECT automation_id, action_index, action_type, status, attempts, last_error, created_at
         FROM anvatrix.automation_action_log
        WHERE event_id = $1
        ORDER BY automation_id, action_index
        LIMIT 500`,
      [eventId]
    );
    return res.json({ event_id: eventId, actions: rows });
  } catch (e) { return next(e); }
});

// ── POST /v1/automations ────────────────────────────────────────────────────
router.post('/', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const data = parsed.data;

  const vErr = deepValidate(data);
  if (vErr) return res.status(422).json({ error: vErr });

  try {
    // Serialize concurrent enables per tenant so the count+insert can't race past the ceiling (TOCTOU):
    // two simultaneous creates both reading count=199 would otherwise both land. The xact lock is held
    // until tenantContext's per-request txn commits. Same key as the PATCH enable-flip below.
    if (data.enabled) await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`automations:enable:${req.auth.tenantId}`]);
    if (data.enabled && (await enabledCount(req.db)) >= RULES.maxEnabledPerTenant) {
      return res.status(409).json({ error: 'enabled_rule_limit_reached', limit: RULES.maxEnabledPerTenant });
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.automations (tenant_id, name, enabled, trigger, actions, priority, dedupe_key, created_by)
       VALUES ($1, $2, $3, $4::jsonb, $5::jsonb, $6, $7, $8)
       RETURNING ${COLS}`,
      [req.auth.tenantId, data.name, data.enabled, JSON.stringify(data.trigger),
       JSON.stringify(data.actions), data.priority, data.dedupe_key || null, req.auth.userId]
    );
    return res.status(201).json({ automation: rows[0] });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'duplicate_dedupe_key' });
    return next(e);
  }
});

// ── PATCH /v1/automations/:id ───────────────────────────────────────────────
router.patch('/:id', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const data = parsed.data;

  const vErr = deepValidate(data);
  if (vErr) return res.status(422).json({ error: vErr });

  const sets = [];
  const params = [];
  const setP = (col, val) => { params.push(val); sets.push(`${col} = $${params.length}`); };
  if ('name' in data) setP('name', data.name);
  if ('enabled' in data) setP('enabled', data.enabled);
  if ('trigger' in data) { params.push(JSON.stringify(data.trigger)); sets.push(`trigger = $${params.length}::jsonb`); }
  if ('actions' in data) { params.push(JSON.stringify(data.actions)); sets.push(`actions = $${params.length}::jsonb`); }
  if ('priority' in data) setP('priority', data.priority);
  if ('dedupe_key' in data) setP('dedupe_key', data.dedupe_key); // null clears it
  if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });
  sets.push('updated_at = now()');

  try {
    // Re-enabling counts against the ceiling (don't let a disabled→enabled flip blow past it). The
    // per-tenant xact lock (same key as POST) serializes concurrent enable-flips so the count can't race.
    if (data.enabled === true) {
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`automations:enable:${req.auth.tenantId}`]);
      if ((await enabledCount(req.db)) >= RULES.maxEnabledPerTenant) {
        const already = await req.db.query(`SELECT enabled FROM anvatrix.automations WHERE id = $1`, [id]);
        if (already.rows[0] && already.rows[0].enabled === false) {
          return res.status(409).json({ error: 'enabled_rule_limit_reached', limit: RULES.maxEnabledPerTenant });
        }
      }
    }
    params.push(id);
    const { rows } = await req.db.query(
      `UPDATE anvatrix.automations SET ${sets.join(', ')} WHERE id = $${params.length} RETURNING ${COLS}`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ automation: rows[0] });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'duplicate_dedupe_key' });
    return next(e);
  }
});

// ── DELETE /v1/automations/:id ──────────────────────────────────────────────
router.delete('/:id', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rowCount } = await req.db.query(`DELETE FROM anvatrix.automations WHERE id = $1`, [id]);
    if (rowCount === 0) return res.status(404).json({ error: 'not_found' });
    return res.status(204).end();
  } catch (e) { return next(e); }
});

module.exports = router;
