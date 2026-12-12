// ============================================================================
// Anvatrix AI CRM — In-app Notification Center endpoints (§7.8)
// ============================================================================
//   GET   /v1/notifications              list: ?unread=&page=&limit=  (paginated)
//   GET   /v1/notifications/unread-count -> { count }
//   PATCH /v1/notifications/:id/read     mark one read (idempotent)
//   POST  /v1/notifications/read-all     mark all unread read -> { updated }
//
// A notification is PER-USER: every handler filters `user_id = req.auth.userId`,
// regardless of role (an admin does NOT see other users' notifications). RLS
// (db/rls.sql) already pins rows to the tenant; we additionally gate on user_id
// and lead each query with `tenant_id = $1` so it uses ix_notif_user_unread.
// Chain = authRequired -> tenantContext (NO applyScope: scope.js has no per-user
// clause, and the user_id filter IS the visibility gate). id is BIGSERIAL (int).

const express = require('express');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

const ID_RE = /^[0-9]+$/; // notifications.id is BIGSERIAL (integer), not a uuid

// `unread` is a tri-state flag: absent = all; 'true' = unread only; 'false' =
// read only. z.coerce.boolean() is intentionally AVOIDED — it coerces ANY
// non-empty string (incl. 'false') to true.
const listSchema = z.object({
  unread: z.enum(['true', 'false']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(100).default(25),
});

// ── GET /v1/notifications ─────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  }
  const { unread, page, limit } = parsed.data;

  // Lead with tenant_id (ix_notif_user_unread) + the per-user gate; hide expired.
  const where = ['tenant_id = $1', 'user_id = $2', '(expires_at IS NULL OR expires_at > now())'];
  const params = [req.auth.tenantId, req.auth.userId];
  if (unread === 'true') where.push('read_at IS NULL');
  else if (unread === 'false') where.push('read_at IS NOT NULL');
  const filterParams = [...params]; // tenant/user/(unread) — before LIMIT/OFFSET
  params.push(limit, (page - 1) * limit);

  try {
    // Separate COUNT (same WHERE) so `total` is correct even on an out-of-range
    // page — a window COUNT(*) OVER() only materializes on RETURNED rows, so an
    // empty over-paginated result would otherwise report total:0.
    const countQ = req.db.query(
      `SELECT COUNT(*)::int AS total FROM anvatrix.notifications WHERE ${where.join(' AND ')}`,
      filterParams
    );
    const listQ = req.db.query(
      `SELECT id, event_type, title, body, deep_link, payload, priority,
              read_at, created_at
         FROM anvatrix.notifications
        WHERE ${where.join(' AND ')}
        ORDER BY created_at DESC, id DESC
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    const [countRes, listRes] = await Promise.all([countQ, listQ]);
    const total = countRes.rows[0].total;
    // id is bigint → node-pg returns it as a string; coerce to Number for JSON
    // (safe: V1 BIGSERIAL ids are far below 2^53).
    const data = listRes.rows.map(({ id, ...n }) => ({ id: Number(id), ...n }));
    return res.json({ data, page, limit, total });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/notifications/unread-count ────────────────────────────────────────
// Registered BEFORE any ':id'-style route; a static path can't be shadowed by the
// numeric-only :id (which is additionally guarded by ID_RE).
router.get('/unread-count', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT COUNT(*)::int AS count
         FROM anvatrix.notifications
        WHERE tenant_id = $1 AND user_id = $2 AND read_at IS NULL
          AND (expires_at IS NULL OR expires_at > now())`,
      [req.auth.tenantId, req.auth.userId]
    );
    return res.json({ count: rows[0].count });
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/notifications/:id/read ──────────────────────────────────────────
// Idempotent: COALESCE keeps the original read_at on a re-mark. 404 if the row
// isn't this user's (or doesn't exist). Expired-but-shown rows stay markable
// (no expires_at filter here on purpose).
router.patch('/:id/read', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.notifications
          SET read_at = COALESCE(read_at, now())
        WHERE tenant_id = $1 AND user_id = $2 AND id = $3
        RETURNING id, read_at`,
      [req.auth.tenantId, req.auth.userId, id]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ ok: true, id: Number(rows[0].id), read_at: rows[0].read_at });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/notifications/read-all ───────────────────────────────────────────
// Marks every unread notification for this user read. Idempotent ({updated:0}
// when none). Hits ix_notif_user_unread (tenant_id,user_id WHERE read_at IS NULL).
router.post('/read-all', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rowCount } = await req.db.query(
      `UPDATE anvatrix.notifications
          SET read_at = now()
        WHERE tenant_id = $1 AND user_id = $2 AND read_at IS NULL`,
      [req.auth.tenantId, req.auth.userId]
    );
    return res.json({ updated: rowCount });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
