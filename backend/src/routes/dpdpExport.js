'use strict';
// ============================================================================
// Day 146 — Tenant data export portal (DPDP §11). Mounted at /v1/dpdp/export. An admin
// requests a full export of the workspace's data; the Day-146 sweeper builds an encrypted
// ZIP → R2 → a 7-day presigned download link emailed to the requester. This route is the
// admin-tier intake + status view over anvatrix.tenant_data_exports.
//
//   POST /v1/dpdp/export      → queue an export (one in-flight per tenant; returns the existing
//                               pending/processing job instead of stacking duplicates)
//   GET  /v1/dpdp/export      → list this tenant's exports (newest first)
//   GET  /v1/dpdp/export/:id   → one export's status + download link
//
// RLS: authRequired + tenantContext + requireRole → req.db (tenant_iso_).
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
// An export is an expensive job — keep the create bucket tight.
const createLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 10, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const COLS = `id, status, storage_key, download_url, url_expires_at, size_bytes, table_count,
  row_count, delivered_to, error, requested_by, created_at, updated_at, completed_at`;

function shape(row) {
  // Only surface the link while it is still valid; an expired link is dead (the bytes may be
  // lifecycle-reaped from R2 and the signature has expired), so present it as such.
  const expired = row.url_expires_at && new Date(row.url_expires_at).getTime() < Date.now();
  return {
    id: row.id,
    status: row.status,
    download_url: row.status === 'completed' && !expired ? row.download_url : null,
    url_expires_at: row.url_expires_at,
    expired: !!expired,
    size_bytes: row.size_bytes,
    table_count: row.table_count,
    row_count: row.row_count,
    delivered_to: row.delivered_to,
    error: row.error,
    requested_by: row.requested_by,
    created_at: row.created_at,
    completed_at: row.completed_at,
  };
}

// ── POST /v1/dpdp/export ── queue an export (deduped against an in-flight one) ──
router.post('/', authRequired, createLimiter, tenantContext, ADMIN, idempotency, async (req, res, next) => {
  try {
    // Don't stack duplicates: if an export is already pending/processing, return it (202-style 200).
    const existing = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.tenant_data_exports
        WHERE tenant_id = $1 AND status IN ('pending','processing')
        ORDER BY created_at DESC LIMIT 1`,
      [req.auth.tenantId]
    );
    if (existing.rows.length) {
      return res.status(200).json({ export: shape(existing.rows[0]), already_queued: true });
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.tenant_data_exports (tenant_id, requested_by)
       VALUES ($1, $2) RETURNING ${COLS}`,
      [req.auth.tenantId, req.auth.userId]
    );
    return res.status(201).json({ export: shape(rows[0]) });
  } catch (e) { return next(e); }
});

// ── GET /v1/dpdp/export ── list (newest first) ──
router.get('/', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 20, 1), 100);
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.tenant_data_exports
        WHERE tenant_id = $1 ORDER BY created_at DESC LIMIT ${limit}`,
      [req.auth.tenantId]
    );
    return res.json({ data: rows.map(shape) });
  } catch (e) { return next(e); }
});

// ── GET /v1/dpdp/export/:id ── one export's status ──
router.get('/:id', authRequired, readLimiter, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `SELECT ${COLS} FROM anvatrix.tenant_data_exports WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, req.params.id]
    );
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    return res.json({ export: shape(rows[0]) });
  } catch (e) { return next(e); }
});

module.exports = router;
