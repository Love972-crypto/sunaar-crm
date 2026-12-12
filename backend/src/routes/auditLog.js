'use strict';
// ============================================================================
// Tenant audit log (Day 139 · Sprint 28). A read-only, admin-only view over the DURABLE audit
// trail (anvatrix.tenant_audit_log) — the record of who did what, when, to which entity.
// Mounted at /v1/audit-log. Filterable by user (actor_user_id), date range (occurred_at),
// action (event_type), and entity (entity_type / entity_id), with keyset pagination and a CSV
// export (BOM + §7.10 formula-injection guard, mirroring routes/imports.js).
//
// Source of truth: tenant_audit_log, NOT domain_events (D-344 — see the note above COLS below).
//
// RLS: authRequired + tenantContext + requireRole → req.db (tenant_iso_), so tenant_audit_log AND
// the users join are auto-scoped to the caller's tenant (db/rls.sql:162); a missing tenant filter
// fails CLOSED.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const UUID_RE = /^[0-9a-f-]{36}$/i;
const CSV_MAX_ROWS = 10000;

const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
// The CSV export is the heaviest endpoint (up to CSV_MAX_ROWS rows + per-row JSON.stringify), so it
// gets a much tighter limit than the lightweight list (mirrors the heavy-export pattern in imports.js).
const exportLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 10, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// ── WHY THESE QUERIES READ anvatrix.tenant_audit_log AND NOT anvatrix.domain_events (D-344) ──
// domain_events is a WORK QUEUE, not an archive: it carries status/attempts/last_attempt_at/
// last_error, and is claimed with FOR UPDATE SKIP LOCKED by automationDispatcher (on status) and
// webhookDispatcher (on webhook_fanned_at). timeTriggerSweeper is NOT a claimant — it only INSERTs
// (jobs/timeTriggerSweeper.js:104, :151) and says so itself: "It EMITS anvatrix.domain_events rows".
// The schema calls the table disposable out loud — "domain_events are
// drained/PURGED over time" (db/migrate-automation-runs.sql:21, :62; migrate-webhook-deliveries.sql:86).
// It still holds full history only because nobody has implemented that purge yet; whoever does
// would silently delete the tenant audit trail. anvatrix.tenant_audit_log is the durable projection
// (db/migrate-tenant-audit-log.sql), filled by the AFTER INSERT trigger trg_domain_events_audit_capture
// so no producer can bypass it, and it is a strict superset of the columns below. Do not point these
// three queries back at the queue.
//
// The users join must stay a LEFT JOIN: tenant_audit_log.actor_user_id is a bare UUID with NO FK by
// design (migrate-tenant-audit-log.sql:54 — "a deleted user must not erase the trail") and is NULL
// for system/cron rows. An INNER JOIN would drop both classes off the screen, i.e. erase history.
const COLS = `e.id, e.event_type, e.entity_type, e.entity_id, e.actor_user_id, e.source,
  e.occurred_at, e.payload, u.name AS actor_name, u.email AS actor_email`;

// Build the shared WHERE clause from the query filters. Returns { where: [], params: [] }.
function buildFilters(q) {
  const where = [];
  const params = [];
  if (q.user && UUID_RE.test(String(q.user))) { params.push(q.user); where.push(`e.actor_user_id = $${params.length}`); }
  // event_type / entity_type are free-text in the ledger; cap length (defense-in-depth — no giant binds).
  if (q.action) { params.push(String(q.action).slice(0, 80)); where.push(`e.event_type = $${params.length}`); }
  if (q.entity_type) { params.push(String(q.entity_type).slice(0, 40)); where.push(`e.entity_type = $${params.length}`); }
  if (q.entity_id && UUID_RE.test(String(q.entity_id))) { params.push(q.entity_id); where.push(`e.entity_id = $${params.length}`); }
  if (q.from) { const d = new Date(String(q.from)); if (!Number.isNaN(d.getTime())) { params.push(d.toISOString()); where.push(`e.occurred_at >= $${params.length}`); } }
  if (q.to) { const d = new Date(String(q.to)); if (!Number.isNaN(d.getTime())) { params.push(d.toISOString()); where.push(`e.occurred_at <= $${params.length}`); } }
  return { where, params };
}

// Opaque keyset cursor over (occurred_at, id) — tenant_audit_log.id is a UUID (non-monotonic)
// carried 1:1 from the source event, so the composite is the only stable ordering. The projection's
// PK is (id, occurred_at) because a partitioned table must include the partition key, but one event
// still yields exactly one row, so (occurred_at, id) remains a strict total order.
// base64url("<isoOccurredAt>|<uuid>").
function encodeCursor(row) {
  return Buffer.from(`${new Date(row.occurred_at).toISOString()}|${row.id}`).toString('base64url');
}
function decodeCursor(s) {
  try {
    const [at, id] = Buffer.from(String(s), 'base64url').toString('utf8').split('|');
    if (at && id && UUID_RE.test(id) && !Number.isNaN(new Date(at).getTime())) return { at, id };
  } catch (_) { /* fallthrough */ }
  return null;
}

function shape(row) {
  return {
    id: row.id,
    occurred_at: row.occurred_at,
    event_type: row.event_type,
    entity_type: row.entity_type,
    entity_id: row.entity_id,
    actor_user_id: row.actor_user_id,
    actor_name: row.actor_name,
    actor_email: row.actor_email,
    source: row.source,
    payload: row.payload,
  };
}

// ── CSV cell escaping + §7.10 formula-injection guard (mirror of routes/imports.js) ──
function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  if (/[",\r\n]/.test(s)) s = `"${s.replace(/"/g, '""')}"`;
  return s;
}
const csvLine = (arr) => arr.map(csvCell).join(',');

// ── GET /v1/audit-log/export.csv ── (declared before '/' so the literal path wins) ──
router.get('/export.csv', authRequired, exportLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const { where, params } = buildFilters(req.query);
    // Durable trail, not the purgeable queue (D-344) — see the note above COLS.
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.tenant_audit_log e
         LEFT JOIN anvatrix.users u ON u.id = e.actor_user_id
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}
        ORDER BY e.occurred_at DESC, e.id DESC
        LIMIT ${CSV_MAX_ROWS}`,
      params
    );
    const lines = [csvLine(['When (UTC)', 'Action', 'Entity Type', 'Entity ID', 'User', 'Email', 'Source', 'Details'])];
    for (const r of rows) {
      lines.push(csvLine([
        new Date(r.occurred_at).toISOString(),
        r.event_type, r.entity_type, r.entity_id || '',
        r.actor_name || '', r.actor_email || '', r.source,
        r.payload ? JSON.stringify(r.payload) : '',
      ]));
    }
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', 'attachment; filename="audit-log.csv"');
    // The export is capped at CSV_MAX_ROWS (newest first). Hitting the cap means older matching rows
    // were omitted — signal it (header, not a body row, so the CSV stays clean) so the client can
    // tell the user to narrow the filters. Expose the header so a browser (web client) can read it.
    if (rows.length >= CSV_MAX_ROWS) {
      res.setHeader('X-Audit-Truncated', 'true');
      res.setHeader('Access-Control-Expose-Headers', 'X-Audit-Truncated');
    }
    return res.send(`﻿${lines.join('\r\n')}`); // BOM → Excel reads UTF-8
  } catch (e) { return next(e); }
});

// ── GET /v1/audit-log ── (keyset-paginated; filters as query params) ──
router.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const { where, params } = buildFilters(req.query);
    const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 50, 1), 200);
    if (req.query.page !== undefined) {
      const pageNumber = Number(req.query.page);
      const offset = (pageNumber - 1) * limit;
      if (!Number.isSafeInteger(pageNumber) || pageNumber < 1 || !Number.isSafeInteger(offset)) {
        return res.status(400).json({ error: 'invalid_query' });
      }
      // Durable trail, not the purgeable queue (D-344) — see the note above COLS. One fragment
      // shared by the count and the page, so the two can never diverge.
      const fromWhere = `FROM anvatrix.tenant_audit_log e
         LEFT JOIN anvatrix.users u ON u.id = e.actor_user_id
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}`;
      const listParams = [...params, limit, offset];
      const [countRes, listRes] = await Promise.all([
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
        req.db.query(
          `SELECT ${COLS} ${fromWhere}
            ORDER BY e.occurred_at DESC, e.id DESC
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
      where.push(`(e.occurred_at, e.id) < ($${params.length - 1}::timestamptz, $${params.length}::uuid)`);
    }
    // Durable trail, not the purgeable queue (D-344) — see the note above COLS.
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.tenant_audit_log e
         LEFT JOIN anvatrix.users u ON u.id = e.actor_user_id
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''}
        ORDER BY e.occurred_at DESC, e.id DESC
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

module.exports = router;
