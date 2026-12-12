'use strict';
// Day 179 — Embed dashboards. An admin mints OPAQUE, revocable tokens for ONE (tenant, aggregate report);
// the public GET /v1/embed/:token returns just that aggregate — NO auth, NO PII.
//
// V1 embeds FUNNEL ONLY. Funnel is PII-free by construction (hardcoded stage labels). source_performance
// was dropped from the allow-list because its row labels are the operator-typed, free-text `source` value,
// which can hold personal data on a forever-public URL — it returns only once `source` is enum-constrained.
const crypto = require('crypto');
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { adminPool } = require('../db');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { BUILDERS } = require('../services/reportData');

// The ONLY embeddable reports — zero personal data even if the URL is fully public.
const ALLOWED = ['funnel'];
const MAX_ACTIVE_TOKENS = 50; // per-tenant ceiling (mint DoS + cache-seat guard)

// In-process per-token cache (5 min) so a viral/abused public URL can't hammer Neon. A revoke/delete
// clears the entry so it takes effect immediately; a stale entry is lazily evicted on the next read.
const CACHE_TTL_MS = 5 * 60 * 1000;
const embedCache = new Map(); // token → { at, payload }
const inflight = new Map(); // token → Promise<payload> — single-flight so a burst at a cold/expired window
// collapses to ONE aggregate query instead of a thundering herd that starves the shared adminPool.

const adminRouter = express.Router();
const publicRouter = express.Router();
const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

function shape(r) {
  return {
    id: r.id,
    report_key: r.report_key,
    token: r.token,
    label: r.label,
    is_active: r.is_active,
    expires_at: r.expires_at,
    last_viewed_at: r.last_viewed_at,
    view_count: Number(r.view_count) || 0,
    created_at: r.created_at,
  };
}

adminRouter.get('/', ...adminOnly, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT * FROM anvatrix.embed_tokens WHERE tenant_id = $1 ORDER BY created_at DESC LIMIT 200`,
      [req.auth.tenantId]
    );
    return res.json({ tokens: rows.map(shape), allowed_reports: ALLOWED });
  } catch (e) {
    return next(e);
  }
});

const createSchema = z
  .object({
    report_key: z.enum(['funnel']),
    label: z.string().trim().max(120).optional(),
    // Reject a born-dead token: an expiry, if given, must be in the FUTURE.
    expires_at: z
      .string()
      .datetime()
      .nullish()
      .refine((v) => v == null || new Date(v) > new Date(), { message: 'expires_at must be in the future' }),
  })
  .strict();

adminRouter.post('/', ...adminOnly, async (req, res, next) => {
  const p = createSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  const token = crypto.randomBytes(24).toString('base64url'); // 192-bit opaque id
  try {
    const cap = await req.db.query(
      `SELECT count(*)::int AS n FROM anvatrix.embed_tokens WHERE tenant_id = $1 AND is_active = TRUE`,
      [req.auth.tenantId]
    );
    if (cap.rows[0].n >= MAX_ACTIVE_TOKENS) return res.status(400).json({ error: 'token_limit' });
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.embed_tokens (tenant_id, report_key, token, label, expires_at, created_by)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING *`,
      [req.auth.tenantId, p.data.report_key, token, p.data.label || null, p.data.expires_at || null, req.auth.userId]
    );
    return res.status(201).json({ token: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

adminRouter.patch('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  const p = z.object({ is_active: z.boolean() }).strict().safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.embed_tokens SET is_active = $3 WHERE tenant_id = $1 AND id = $2 RETURNING *`,
      [req.auth.tenantId, idP.data, p.data.is_active]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    embedCache.delete(rows[0].token); // revoke/reactivate takes effect immediately
    return res.json({ token: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

adminRouter.delete('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `DELETE FROM anvatrix.embed_tokens WHERE tenant_id = $1 AND id = $2 RETURNING token`,
      [req.auth.tenantId, idP.data]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    embedCache.delete(rows[0].token);
    return res.status(204).end();
  } catch (e) {
    return next(e);
  }
});

// ── Public, un-authed endpoint ───────────────────────────────────────────────
const publicLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 60, // per token + IP — it's public, so assume scraping/DoS attempts
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => `${req.params.token || ''}:${req.ip}`,
  message: { error: 'too_many_requests' },
});

// Compute (or reuse an in-flight computation of) one embed payload. Single-flight keyed by token so
// concurrent cold-cache misses share ONE query; the view_count bump fires once per real computation.
function computePayload(token, row) {
  let p = inflight.get(token);
  if (p) return p;
  p = (async () => {
    const table = await BUILDERS[row.report_key](adminPool, row.tenant_id);
    const payload = {
      report_key: row.report_key,
      title: table.title,
      subtitle: table.subtitle,
      headers: table.headers,
      rows: table.rows,
      footer: table.footer || null,
      powered_by: 'Anvatrix',
    };
    embedCache.set(token, { at: Date.now(), payload });
    adminPool
      .query(`UPDATE anvatrix.embed_tokens SET last_viewed_at = now(), view_count = view_count + 1 WHERE id = $1`, [
        row.id,
      ])
      .catch(() => {});
    return payload;
  })();
  inflight.set(token, p);
  p.finally(() => {
    if (inflight.get(token) === p) inflight.delete(token);
  }).catch(() => {});
  return p;
}

publicRouter.get('/:token', publicLimiter, async (req, res, next) => {
  const token = String(req.params.token || '');
  if (token.length < 16 || token.length > 64) return res.status(404).json({ error: 'not_found' });
  try {
    const { rows } = await adminPool.query(
      `SELECT id, tenant_id, report_key, is_active, expires_at FROM anvatrix.embed_tokens WHERE token = $1`,
      [token]
    );
    const row = rows[0];
    if (!row || !row.is_active || (row.expires_at && new Date(row.expires_at) <= new Date())) {
      return res.status(404).json({ error: 'not_found' });
    }
    // Defense-in-depth: NEVER serve a non-allow-listed report through an embed, even if a row drifted.
    if (!ALLOWED.includes(row.report_key)) return res.status(404).json({ error: 'not_found' });

    const cached = embedCache.get(token);
    if (cached) {
      if (Date.now() - cached.at < CACHE_TTL_MS) return res.json(cached.payload);
      embedCache.delete(token); // lazy-evict a stale entry so the Map can't grow unbounded
    }
    const payload = await computePayload(token, row);
    return res.json(payload);
  } catch (e) {
    return next(e);
  }
});

module.exports = { adminRouter, publicRouter, ALLOWED };
