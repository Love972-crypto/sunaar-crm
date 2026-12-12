'use strict';
// ============================================================================
// Day 149 — Data Processing Agreement (DPA) acceptance (Sprint 30). Mounted at /v1/dpdp/dpa.
// When the DPA text changes (v2.0 publishes the full sub-processor list), every existing tenant
// is asked to re-sign. This route exposes the tenant's signing status and records acceptance into
// tenants.settings (dpa_signed_version / dpa_signed_at / dpa_signed_by).
//
//   GET  /v1/dpdp/dpa          → { current_version, signed_version, signed_at, needs_resign } (any member)
//   POST /v1/dpdp/dpa/accept    → admin accepts the CURRENT version (rejects a stale/mismatched version)
//
// `tenants` is platform-level (not RLS-scoped); every query is explicitly bound to the caller's own
// tenant via WHERE id = req.auth.tenantId — exactly like routes/settings.js.
// ============================================================================
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { DPA_VERSION, dpaSignedVersion, dpaNeedsResign } = require('../services/compliance');

const router = express.Router();

function shape(row) {
  return {
    current_version: DPA_VERSION,
    signed_version: dpaSignedVersion(row),
    signed_at: (row.settings && row.settings.dpa_signed_at) || null,
    needs_resign: dpaNeedsResign(row),
  };
}

async function fetchTenant(db, tenantId) {
  const { rows } = await db.query(`SELECT settings FROM anvatrix.tenants WHERE id = $1`, [tenantId]);
  return rows[0] || null;
}

// ── GET /v1/dpdp/dpa ── signing status (any signed-in member can read) ──
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  try {
    const row = await fetchTenant(req.db, req.auth.tenantId);
    if (!row) return res.status(404).json({ error: 'not_found' });
    return res.json({ dpa: shape(row) });
  } catch (e) { return next(e); }
});

const acceptSchema = z.object({ version: z.string().trim().min(1).max(20) }).strict();

// ── POST /v1/dpdp/dpa/accept ── admin records acceptance of the CURRENT version ──
router.post('/accept', authRequired, tenantContext, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = acceptSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  // Only the CURRENT version can be accepted — a client echoing a stale version must not mark the
  // tenant as up to date (it would suppress the re-sign prompt for an un-agreed DPA).
  if (parsed.data.version !== DPA_VERSION) {
    return res.status(409).json({ error: 'version_mismatch', current_version: DPA_VERSION });
  }
  try {
    const patch = {
      dpa_signed_version: DPA_VERSION,
      dpa_signed_at: new Date().toISOString(),
      dpa_signed_by: req.auth.userId,
    };
    await req.db.query(
      `UPDATE anvatrix.tenants SET settings = settings || $2::jsonb WHERE id = $1`,
      [req.auth.tenantId, JSON.stringify(patch)]
    );
    const row = await fetchTenant(req.db, req.auth.tenantId);
    if (!row) return res.status(404).json({ error: 'not_found' });
    return res.json({ dpa: shape(row) });
  } catch (e) { return next(e); }
});

module.exports = router;
