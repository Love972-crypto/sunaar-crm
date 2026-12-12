'use strict';
// ============================================================================
// Outbound tenant webhooks — admin API (Day 131/136 · Sprint 27/28). Exports TWO routers:
//   • subscriptionsRouter (/v1/webhook-subscriptions) — CRUD over tenant_webhooks: create/list/
//     patch/delete + secret rotation + a test ping. The signing secret is shown PLAINTEXT exactly
//     ONCE on create/rotate; the list returns only has_secret, never the secret.
//   • deliveriesRouter    (/v1/webhook-deliveries)    — read the delivery ledger (list + detail
//     with the reconstructed signed request body + response) and REPLAY a delivery.
//
// RLS: authRequired + tenantContext + requireRole, so handlers run on req.db (the RLS-scoped app
// role) — a forgotten tenant filter fails CLOSED via the tenant_iso_ policy (the automations.js
// pattern, NOT the adminPool USING(true) footgun). The dispatcher writes on adminPool; the two
// meet through the table's two RLS policies. event_types are gated to eventBus.DOMAIN_EVENT_TYPES
// at write time; webhook_url is https-only + SSRF-screened (the dispatcher re-screens at delivery).
const express = require('express');
const rateLimit = require('express-rate-limit');
const crypto = require('node:crypto');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const eventBus = require('../services/eventBus');
const { isConfigured, encrypt } = require('../services/encrypt');
const { webhookUrlError } = require('../services/actionExecutor');
const { buildBody } = require('../jobs/webhookDispatcher');
const { applyVersion } = require('../services/apiVersions');

const ADMIN = requireRole('super_admin', 'admin');
const WH = config.webhooks;
const EVENT_TYPES = [...eventBus.DOMAIN_EVENT_TYPES];
const DELIVERY_EVENT_TYPES = [...new Set([...EVENT_TYPES, 'webhook.test'])];
const UUID_RE = /^[0-9a-f-]{36}$/i;
const ID_RE = /^[0-9]{1,19}$/; // bigserial delivery id
const DELIVERY_STATUSES = ['pending', 'delivering', 'delivered', 'retry', 'dead'];
const DELIVERY_HTTP_STATUS_BANDS = ['2xx', '3xx', '4xx', '5xx', 'none'];
const DELIVERY_ERROR_STATES = ['has_error', 'no_error'];
// The refinement MUST be total. Zod runs a .refine() even when an earlier .regex() already failed
// (a failed check marks the result "dirty", not "aborted"), so `?before=cursor` reached BigInt('cursor')
// and threw a SyntaxError out of safeParse. safeParse sits outside the handler's try, so that escaped
// as an unhandled rejection from an async Express handler - and Express 4 never answers one. The
// request hung until the client's own timeout, holding a connection each time: an authenticated
// caller could exhaust the pool with a one-word query string. Re-testing the pattern inside the
// refinement keeps it from ever seeing a non-numeric string.
const deliveryId = z.string().regex(ID_RE).refine(
  (value) => ID_RE.test(value) && BigInt(value) <= 9223372036854775807n,
  'Delivery cursor exceeds bigint range'
);

const isoDate = z.string().regex(/^\d{4}-(0[1-9]|1[0-2])-([0-2]\d|3[01])$/).refine((value) => {
  const [year, month, day] = value.split('-').map(Number);
  const parsed = new Date(Date.UTC(year, month - 1, day));
  return parsed.getUTCFullYear() === year && parsed.getUTCMonth() === month - 1 && parsed.getUTCDate() === day;
}, 'Invalid calendar date');

const deliveryListQuerySchema = z.object({
  webhook_id: z.string().uuid().optional(),
  status: z.enum(DELIVERY_STATUSES).optional(),
  event_type: z.enum(DELIVERY_EVENT_TYPES).optional(),
  http_status: z.enum(DELIVERY_HTTP_STATUS_BANDS).optional(),
  created_from: isoDate.optional(),
  created_to: isoDate.optional(),
  error_state: z.enum(DELIVERY_ERROR_STATES).optional(),
  before: deliveryId.optional(),
  page: z.coerce.number().int().min(1).optional(),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict().superRefine((value, ctx) => {
  if (value.page !== undefined && value.before !== undefined) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['before'], message: 'before is cursor-mode only' });
  }
  if (value.created_from && value.created_to && value.created_from > value.created_to) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['created_to'], message: 'created_to must not precede created_from' });
  }
});

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Admin projection — NEVER selects secret_enc, only whether a secret is set.
const SUB_COLS = `id, name, webhook_url, event_types, is_active,
  (secret_enc IS NOT NULL) AS has_secret, last_delivery_at, created_at, updated_at`;
const DELIV_SUMMARY_COLS = `id, tenant_webhook_id, event_id, event_type, status, retry_count,
  response_status, last_error, next_attempt_at, last_attempt_at, delivered_at, created_at`;

const createSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  webhook_url: z.string().trim().url().max(2000),
  event_types: z.array(z.enum(EVENT_TYPES)).min(1).max(WH.maxEventTypesPerHook),
}).strict();

const patchSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  webhook_url: z.string().trim().url().max(2000).optional(),
  event_types: z.array(z.enum(EVENT_TYPES)).min(1).max(WH.maxEventTypesPerHook).optional(),
  is_active: z.boolean().optional(),
}).strict();

function shapeSubscription(row) {
  return {
    id: row.id,
    name: row.name,
    webhook_url: row.webhook_url,
    event_types: row.event_types || [],
    is_active: row.is_active === true,
    has_secret: row.has_secret === true,
    last_delivery_at: row.last_delivery_at,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

function shapeDeliverySummary(row) {
  return {
    id: String(row.id), // bigint → string (JS number can't hold all bigints; the UI treats it as opaque)
    tenant_webhook_id: row.tenant_webhook_id,
    event_id: row.event_id,
    event_type: row.event_type,
    status: row.status,
    retry_count: row.retry_count,
    response_status: row.response_status,
    last_error: row.last_error,
    next_attempt_at: row.next_attempt_at,
    last_attempt_at: row.last_attempt_at,
    delivered_at: row.delivered_at,
    created_at: row.created_at,
  };
}

function genSecret() {
  return `whsec_${crypto.randomBytes(24).toString('base64url')}`;
}

// ============================ SUBSCRIPTIONS ROUTER ============================
const subscriptionsRouter = express.Router();

subscriptionsRouter.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT ${SUB_COLS} FROM anvatrix.tenant_webhooks ORDER BY is_active DESC, created_at DESC`
    );
    return res.json({
      data: rows.map((r) => applyVersion(req, 'webhook_subscription', shapeSubscription(r))),
      event_types: EVENT_TYPES,
      encryption_configured: isConfigured(),
    });
  } catch (e) { return next(e); }
});

subscriptionsRouter.post('/', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const urlErr = webhookUrlError(d.webhook_url);
  if (urlErr) return res.status(422).json({ error: urlErr });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    const count = Number((await req.db.query(`SELECT count(*)::int n FROM anvatrix.tenant_webhooks`)).rows[0].n);
    if (count >= WH.maxPerTenant) return res.status(409).json({ error: 'webhook_limit_reached', limit: WH.maxPerTenant });
    const secret = genSecret();
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.tenant_webhooks (tenant_id, name, webhook_url, secret_enc, event_types, created_by)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING ${SUB_COLS}`,
      [req.auth.tenantId, d.name || 'Outbound webhook', d.webhook_url, encrypt(secret), d.event_types, req.auth.userId]
    );
    // The signing secret is returned in PLAINTEXT exactly ONCE — never again.
    return res.status(201).json({ subscription: applyVersion(req, 'webhook_subscription', shapeSubscription(rows[0])), signing_secret: secret });
  } catch (e) { return next(e); }
});

subscriptionsRouter.patch('/:id', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  if (d.webhook_url !== undefined) {
    const urlErr = webhookUrlError(d.webhook_url);
    if (urlErr) return res.status(422).json({ error: urlErr });
  }
  const sets = [];
  const params = [];
  const setP = (col, val) => { params.push(val); sets.push(`${col} = $${params.length}`); };
  if ('name' in d) setP('name', d.name);
  if ('webhook_url' in d) setP('webhook_url', d.webhook_url);
  if ('event_types' in d) setP('event_types', d.event_types);
  if ('is_active' in d) setP('is_active', d.is_active);
  if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });
  sets.push('updated_at = now()');
  try {
    params.push(id);
    const { rows } = await req.db.query(
      `UPDATE anvatrix.tenant_webhooks SET ${sets.join(', ')} WHERE id = $${params.length} RETURNING ${SUB_COLS}`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ subscription: applyVersion(req, 'webhook_subscription', shapeSubscription(rows[0])) });
  } catch (e) { return next(e); }
});

subscriptionsRouter.post('/:id/rotate', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    const secret = genSecret();
    const { rows } = await req.db.query(
      `UPDATE anvatrix.tenant_webhooks SET secret_enc = $2, updated_at = now() WHERE id = $1 RETURNING ${SUB_COLS}`,
      [id, encrypt(secret)]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ subscription: applyVersion(req, 'webhook_subscription', shapeSubscription(rows[0])), signing_secret: secret });
  } catch (e) { return next(e); }
});

subscriptionsRouter.delete('/:id', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rowCount } = await req.db.query(`DELETE FROM anvatrix.tenant_webhooks WHERE id = $1`, [id]);
    if (rowCount === 0) return res.status(404).json({ error: 'not_found' });
    return res.status(204).end(); // CASCADE removes this subscription's deliveries
  } catch (e) { return next(e); }
});

// Queue a test ping (event_id NULL → distinct, never deduped) so the admin can confirm reachability.
subscriptionsRouter.post('/:id/test', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const wh = (await req.db.query(`SELECT id FROM anvatrix.tenant_webhooks WHERE id = $1`, [id])).rows[0];
    if (!wh) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.webhook_deliveries
         (tenant_id, tenant_webhook_id, event_id, event_type, payload, next_attempt_at)
       VALUES ($1, $2, NULL, 'webhook.test', $3::jsonb, now()) RETURNING id`,
      [req.auth.tenantId, id, JSON.stringify({ message: 'Anvatrix webhook test ping', webhook_id: id })]
    );
    return res.status(202).json({ ok: true, delivery_id: String(rows[0].id) });
  } catch (e) { return next(e); }
});

// ============================ DELIVERIES ROUTER ============================
const deliveriesRouter = express.Router();

function buildDeliveryListWhere(query) {
  const where = [];
  const params = [];
  const add = (sql, value) => {
    params.push(value);
    where.push(sql.replace('?', `$${params.length}`));
  };

  if (query.webhook_id) add('tenant_webhook_id = ?', query.webhook_id);
  if (query.status) add('status = ?', query.status);
  if (query.event_type) add('event_type = ?', query.event_type);
  if (query.http_status === 'none') {
    where.push('response_status IS NULL');
  } else if (query.http_status) {
    const lower = Number(query.http_status[0]) * 100;
    params.push(lower, lower + 100);
    where.push(`response_status >= $${params.length - 1} AND response_status < $${params.length}`);
  }
  if (query.created_from) {
    add("created_at >= (?::date::timestamp AT TIME ZONE 'Asia/Kolkata')", query.created_from);
  }
  if (query.created_to) {
    add("created_at < ((?::date + 1)::timestamp AT TIME ZONE 'Asia/Kolkata')", query.created_to);
  }
  if (query.error_state === 'has_error') {
    where.push("NULLIF(btrim(last_error), '') IS NOT NULL");
  } else if (query.error_state === 'no_error') {
    where.push("NULLIF(btrim(last_error), '') IS NULL");
  }
  return { where, params };
}

deliveriesRouter.get('/filter-options', authRequired, readLimiter, tenantContext, ADMIN, (_req, res) => {
  return res.json({ event_types: DELIVERY_EVENT_TYPES });
});

deliveriesRouter.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const parsed = deliveryListQuerySchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const q = parsed.data;
    const { where, params } = buildDeliveryListWhere(q);
    const limit = q.limit;
    if (q.page !== undefined) {
      const pageNumber = q.page;
      const offset = (pageNumber - 1) * limit;
      if (!Number.isSafeInteger(offset)) {
        return res.status(400).json({ error: 'invalid_query' });
      }
      const fromWhere = `FROM anvatrix.webhook_deliveries
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}`;
      const listParams = [...params, limit, offset];
      const [countRes, listRes] = await Promise.all([
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
        req.db.query(
          `SELECT ${DELIV_SUMMARY_COLS} ${fromWhere}
            ORDER BY id DESC LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
          listParams
        ),
      ]);
      return res.json({
        data: listRes.rows.map(shapeDeliverySummary),
        page: pageNumber,
        limit,
        total: countRes.rows[0].total,
      });
    }
    if (q.before) { params.push(q.before); where.push(`id < $${params.length}`); }
    const { rows } = await req.db.query(
      `SELECT ${DELIV_SUMMARY_COLS} FROM anvatrix.webhook_deliveries
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}
        ORDER BY id DESC LIMIT ${limit + 1}`,
      params
    );
    const hasMore = rows.length > limit;
    const data = rows.slice(0, limit).map(shapeDeliverySummary);
    return res.json({ data, next_before: hasMore ? data[data.length - 1].id : null });
  } catch (e) { return next(e); }
});

deliveriesRouter.get('/:id', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `SELECT ${DELIV_SUMMARY_COLS}, payload, response_body FROM anvatrix.webhook_deliveries WHERE id = $1`,
      [id]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const row = rows[0];
    const summary = shapeDeliverySummary(row);
    // Reconstruct the EXACT signed request body (what was/will be POSTed) so the viewer is faithful.
    const requestBody = buildBody({ id: row.id, event_type: row.event_type, created_at: row.created_at, payload: row.payload });
    return res.json({ delivery: { ...summary, request_body: requestBody, response_body: row.response_body } });
  } catch (e) { return next(e); }
});

// Replay: reset to a fresh pending state so the dispatcher re-delivers (works on delivered/dead too).
deliveriesRouter.post('/:id/replay', authRequired, writeLimiter, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.webhook_deliveries
          SET status = 'pending', retry_count = 0, next_attempt_at = now(), last_error = NULL,
              response_status = NULL, response_body = NULL, delivered_at = NULL, updated_at = now()
        WHERE id = $1 RETURNING id, status`,
      [id]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ ok: true, id: String(rows[0].id), status: rows[0].status });
  } catch (e) { return next(e); }
});

module.exports = { subscriptionsRouter, deliveriesRouter };
