'use strict';
// ============================================================================
// Day 141 — DPDP Data Subject Request (DSR) portal (Sprint 29 · W29). Mounted at
// /v1/dpdp/dsr. The tenant-side intake/management register for the DPDP rights a
// data principal (a customer/lead) exercises against the tenant (Data Fiduciary):
// access / correction / erasure.
//
// This CRM has NO customer-facing login, so a DSR is RECORDED by the fiduciary's
// staff (admin-tier) — transcribing a request the principal sent by email/letter, or
// captured from a support channel. The register is the auditable record DPDP requires.
// An 'erasure' DSR moved to status='in_progress' is the work-list the Day-147 sweeper
// drains (hard-delete the linked customer + audit-log it, then flip to 'completed').
//
// RESPONSE WINDOW (D-339): each row carries a nullable due_at. It is populated from
// config.dpdp.responseDays, which ships UNSET — so by default a recorded request has NO
// deadline and this route promises none. The deadline is TRACKABLE without being ASSERTED;
// the number is a business decision, and once set it is stored PER ROW, so changing it
// later never rewrites a promise already made.
//
// RLS: authRequired + tenantContext + requireRole → req.db (tenant_iso_), so every row
// is auto-scoped to the caller's tenant; a missing tenant filter fails CLOSED. Mirrors
// routes/auditLog.js (admin-tier, keyset pagination) + routes/customers.js (Zod + idem).
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const REQUEST_TYPES = ['access', 'correction', 'erasure'];
const STATUSES = ['pending', 'in_progress', 'completed', 'rejected'];

const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
// Writes (create / patch) are admin actions; a tighter bucket than the list.
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const createSchema = z
  .object({
    request_type: z.enum(REQUEST_TYPES),
    customer_id: z.string().uuid().nullable().optional(),
    subject_name: z.string().trim().max(160).nullable().optional(),
    subject_email: z.string().trim().email().max(254).nullable().optional(),
    subject_phone: z.string().trim().max(40).nullable().optional(),
    details: z.string().trim().max(4000).nullable().optional(),
  })
  .strict()
  // A DSR must identify the principal SOMEHOW — a linked customer OR at least one contact
  // identifier. An anonymous, unidentifiable request is not actionable (and not a real DSR).
  .refine(
    (d) => !!d.customer_id || !!d.subject_email || !!d.subject_phone || !!d.subject_name,
    { message: 'subject_required', path: ['subject_name'] }
  );

const patchSchema = z
  .object({
    status: z.enum(STATUSES).optional(),
    resolution_note: z.string().trim().max(4000).nullable().optional(),
  })
  .strict()
  .refine((d) => d.status !== undefined || d.resolution_note !== undefined, {
    message: 'empty_update',
  });

function shape(row) {
  return {
    id: row.id,
    request_type: row.request_type,
    status: row.status,
    customer_id: row.customer_id,
    subject_name: row.subject_name,
    subject_email: row.subject_email,
    subject_phone: row.subject_phone,
    details: row.details,
    requested_by: row.requested_by,
    resolved_by: row.resolved_by,
    resolved_at: row.resolved_at,
    resolution_note: row.resolution_note,
    created_at: row.created_at,
    updated_at: row.updated_at,
    // NULL unless a response window was configured when the request was RECORDED (D-339).
    // Additive: every field above keeps its exact previous type and meaning.
    due_at: row.due_at,
  };
}

// Opaque keyset cursor over (created_at, id) — id is a UUID (non-monotonic), so the
// composite is the only stable ordering. base64url("<isoCreatedAt>|<uuid>"). Mirrors auditLog.js.
function encodeCursor(row) {
  return Buffer.from(`${new Date(row.created_at).toISOString()}|${row.id}`).toString('base64url');
}
function decodeCursor(s) {
  try {
    const [at, id] = Buffer.from(String(s), 'base64url').toString('utf8').split('|');
    if (at && id && UUID_RE.test(id) && !Number.isNaN(new Date(at).getTime())) return { at, id };
  } catch (_) { /* fallthrough */ }
  return null;
}

const COLS = `id, tenant_id, customer_id, request_type, subject_name, subject_email, subject_phone,
  details, status, requested_by, resolved_by, resolved_at, resolution_note, created_at, updated_at,
  due_at`;

// ── POST /v1/dpdp/dsr ── record a new data subject request ──
router.post('/', authRequired, writeLimiter, tenantContext, ADMIN, idempotency, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const d = parsed.data;
  try {
    // If a customer_id is supplied, it MUST belong to this tenant (RLS already scopes the
    // probe; the explicit check turns a cross-tenant / unknown id into a clean 400, not a
    // dangling reference). deleted_at IS NULL — you cannot file a fresh DSR against an
    // already-soft-deleted lead through this path.
    if (d.customer_id) {
      const { rows } = await req.db.query(
        `SELECT 1 FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
        [req.auth.tenantId, d.customer_id]
      );
      if (!rows.length) return res.status(400).json({ error: 'invalid_customer_id' });
    }
    // The response window (config.dpdp.responseDays) is UNSET by default and is read here,
    // per request, so flipping DPDP_RESPONSE_DAYS needs no code change (and so a test can
    // exercise both branches). null = the business has agreed no window (D-339) → due_at
    // stays NULL and this route asserts no deadline at all. The three earlier passes that
    // deleted an unfounded "within 30 days" claim (audit class 290, D-304, D-307) are the
    // reason there is no numeric fallback anywhere on this path.
    //
    // CLOCK: due_at is derived from the DATABASE clock — now(), i.e. transaction_timestamp(),
    // the SAME value this statement gives created_at via its column DEFAULT (see
    // db/migrate-dpdp-requests.sql:45). now() is constant for the whole statement, so
    // due_at = created_at + N days exactly and CHECK (due_at IS NULL OR due_at >= created_at)
    // holds by construction for every N >= 1. Computing it in Node from Date.now() instead
    // would be unsafe: an app clock even milliseconds behind the DB clock yields
    // due_at < created_at → Postgres 23514, which this handler would surface as a bare 500.
    //
    // make_interval(days => ...) is NULL-propagating, so the single expression covers BOTH
    // states: a null $9 yields a NULL interval and now() + NULL is NULL. Do not "fix" this
    // with a COALESCE default — the absence of a deadline is the intended outcome.
    const responseDays = config.dpdp.responseDays;
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.dpdp_requests
         (tenant_id, customer_id, request_type, subject_name, subject_email, subject_phone, details, requested_by, due_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, now() + make_interval(days => $9::int))
       RETURNING ${COLS}`,
      [
        req.auth.tenantId,
        d.customer_id || null,
        d.request_type,
        d.subject_name || null,
        d.subject_email || null,
        d.subject_phone || null,
        d.details || null,
        req.auth.userId,
        responseDays === null || responseDays === undefined ? null : responseDays,
      ]
    );
    return res.status(201).json({ request: shape(rows[0]) });
  } catch (e) { return next(e); }
});

// ── GET /v1/dpdp/dsr ── keyset-paginated list; filters status + request_type ──
router.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const where = ['tenant_id = $1'];
    const params = [req.auth.tenantId];
    if (req.query.status && STATUSES.includes(String(req.query.status))) {
      params.push(String(req.query.status));
      where.push(`status = $${params.length}`);
    }
    if (req.query.request_type && REQUEST_TYPES.includes(String(req.query.request_type))) {
      params.push(String(req.query.request_type));
      where.push(`request_type = $${params.length}`);
    }
    const search = String(req.query.q || '').trim();
    if (search) {
      if (search.length > 160) return res.status(400).json({ error: 'invalid_query' });
      params.push(`%${search}%`);
      const idx = params.length;
      where.push(`(
        COALESCE(subject_name, '') ILIKE $${idx} OR
        COALESCE(subject_email, '') ILIKE $${idx} OR
        COALESCE(subject_phone, '') ILIKE $${idx} OR
        requested_by::text ILIKE $${idx} OR id::text ILIKE $${idx}
      )`);
    }
    for (const [key, operator] of [['from', '>='], ['to', '<=']]) {
      if (!req.query[key]) continue;
      const date = new Date(String(req.query[key]));
      if (Number.isNaN(date.getTime())) return res.status(400).json({ error: 'invalid_query' });
      params.push(date.toISOString());
      where.push(`created_at ${operator} $${params.length}::timestamptz`);
    }
    const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 50, 1), 200);
    if (req.query.page !== undefined) {
      const pageNumber = Number(req.query.page);
      const offset = (pageNumber - 1) * limit;
      if (!Number.isSafeInteger(pageNumber) || pageNumber < 1 || !Number.isSafeInteger(offset)) {
        return res.status(400).json({ error: 'invalid_query' });
      }
      const fromWhere = `FROM anvatrix.dpdp_requests WHERE ${where.join(' AND ')}`;
      const listParams = [...params, limit, offset];
      const [countRes, listRes] = await Promise.all([
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
        req.db.query(
          `SELECT ${COLS} ${fromWhere}
            ORDER BY created_at DESC, id DESC
            LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
          listParams
        ),
      ]);
      return res.json({
        data: listRes.rows.map(shape),
        page: pageNumber,
        limit,
        total: countRes.rows[0].total,
      });
    }
    const cur = req.query.cursor ? decodeCursor(req.query.cursor) : null;
    if (cur) {
      params.push(cur.at);
      params.push(cur.id);
      where.push(`(created_at, id) < ($${params.length - 1}::timestamptz, $${params.length}::uuid)`);
    }
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.dpdp_requests
        WHERE ${where.join(' AND ')}
        ORDER BY created_at DESC, id DESC
        LIMIT ${limit + 1}`,
      params
    );
    const hasMore = rows.length > limit;
    const page = rows.slice(0, limit);
    return res.json({
      data: page.map(shape),
      next_cursor: hasMore ? encodeCursor(page[page.length - 1]) : null,
    });
  } catch (e) { return next(e); }
});

// ── GET /v1/dpdp/dsr/:id ── detail ──
router.get('/:id', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.dpdp_requests WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, req.params.id]
    );
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    return res.json({ request: shape(rows[0]) });
  } catch (e) { return next(e); }
});

// ── PATCH /v1/dpdp/dsr/:id ── advance status / record resolution ──
// Setting an 'erasure' request to 'in_progress' is the explicit APPROVAL the Day-147 sweeper
// acts on. Moving to 'completed'/'rejected' stamps resolved_by + resolved_at (the closure
// audit). 'resolution_note' is the human note (why rejected / what was done).
router.patch('/:id', authRequired, writeLimiter, tenantContext, ADMIN, idempotency, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const d = parsed.data;
  try {
    // Read the current state first. A CLOSED (completed/rejected) DSR is an accountability record —
    // its resolved_by/resolved_at are the legal proof of who closed it and when. Refuse to re-open
    // a terminal request (409) so that record can never be silently overwritten or erased.
    const cur = await req.db.query(
      `SELECT status FROM anvatrix.dpdp_requests WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, req.params.id]
    );
    if (!cur.rows.length) return res.status(404).json({ error: 'not_found' });
    const current = cur.rows[0].status;
    const isTerminal = current === 'completed' || current === 'rejected';
    if (isTerminal && d.status !== undefined && d.status !== current) {
      return res.status(409).json({ error: 'already_resolved' });
    }

    const sets = ['updated_at = now()'];
    const params = [req.auth.tenantId, req.params.id];
    // Stamp the closer ONLY on a genuine transition INTO a terminal state (so resolved_by/at record
    // the first close and are never re-stamped or cleared on a no-op / note-only patch).
    if (d.status !== undefined && d.status !== current) {
      params.push(d.status);
      sets.push(`status = $${params.length}`);
      if (d.status === 'completed' || d.status === 'rejected') {
        params.push(req.auth.userId);
        sets.push(`resolved_by = $${params.length}`);
        sets.push('resolved_at = now()');
      }
    }
    if (d.resolution_note !== undefined) {
      params.push(d.resolution_note || null);
      sets.push(`resolution_note = $${params.length}`);
    }
    const { rows } = await req.db.query(
      `UPDATE anvatrix.dpdp_requests SET ${sets.join(', ')}
        WHERE tenant_id = $1 AND id = $2
        RETURNING ${COLS}`,
      params
    );
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    return res.json({ request: shape(rows[0]) });
  } catch (e) { return next(e); }
});

module.exports = router;
