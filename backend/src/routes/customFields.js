'use strict';
// ============================================================================
// Custom field DEFINITIONS — admin CRUD (§7.23 "Approach B"). Lets a tenant admin
// create / edit / delete the custom fields that appear on the lead form. Field
// VALUES live in customers.custom_fields (JSONB); these are the DEFINITIONS.
// Mounted at /v1/custom-fields. All actions are admin-only.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { seedFieldDefs, getFieldDefsForTenant } = require('../services/customFields');

const router = express.Router();

// OWN limiters (readLimiter/writeLimiter are module-local in attendance.js — not exported).
// `config.isTest ? 100000 : N` so the suite's burst of HTTP calls never trips them. (holidays.js shape.)
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Canonical RFC-4122 UUID — a non-UUID :id would hit a PG uuid cast (22P02 → noisy 500)
// instead of a clean 400 invalid_id. (Mirrors holidays.js / branches.js.)
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const TYPES = ['string', 'number', 'currency_inr', 'enum', 'multi_select', 'boolean', 'date'];
const ADMIN = requireRole('super_admin', 'admin');

const DEF_COLS =
  'id, key, label, type, options, required, sort_order, is_active, is_preset';

// Label → a stable snake_case key (the JSONB key in customers.custom_fields).
function slugifyKey(label) {
  return (
    String(label || '')
      .toLowerCase()
      .trim()
      .replace(/[^a-z0-9]+/g, '_')
      .replace(/^_+|_+$/g, '')
      .slice(0, 60) || 'field'
  );
}

const createSchema = z.object({
  label: z.string().min(1).max(60),
  type: z.enum(TYPES),
  options: z.array(z.string().min(1).max(60)).max(50).optional(),
  required: z.boolean().optional(),
  // Optional explicit key; otherwise derived from the label.
  key: z.string().regex(/^[a-z][a-z0-9_]{0,59}$/).optional(),
});

const updateSchema = z.object({
  label: z.string().min(1).max(60).optional(),
  options: z.array(z.string().min(1).max(60)).max(50).optional(),
  required: z.boolean().optional(),
  sort_order: z.number().int().min(0).max(9999).optional(),
  is_active: z.boolean().optional(),
});

// GET /v1/custom-fields — the tenant's definitions. Materialises the industry presets on
// first open (so an old tenant — before the backfill ran — still sees editable rows).
router.get('/', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const tenantId = req.auth.tenantId;
    const { rows: tind } = await req.db.query(
      'SELECT industry FROM anvatrix.tenants WHERE id = $1',
      [tenantId],
    );
    const industry = tind.length ? tind[0].industry : null;
    // Materialise the industry presets into editable rows ONCE (first open). Seed only
    // when the tenant has NO rows at all (so re-deleting fields never re-seeds them), and
    // never let a seed/probe hiccup break this read-only list (it falls back to presets).
    try {
      const reg = await req.db.query(
        "SELECT to_regclass('anvatrix.custom_field_definitions') AS t",
      );
      if (reg.rows[0].t) {
        const seen = await req.db.query(
          'SELECT 1 FROM anvatrix.custom_field_definitions WHERE tenant_id = $1 LIMIT 1',
          [tenantId],
        );
        if (!seen.rows.length) await seedFieldDefs(req.db, tenantId, industry);
      }
    } catch (_) {
      // a seed/probe hiccup must not break the list — getFieldDefsForTenant falls back.
    }
    const fields = await getFieldDefsForTenant(req.db, tenantId, industry);
    return res.json({ fields });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/custom-fields — create a definition.
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { label, type, required } = parsed.data;
  // options only matter for enum / multi_select — drop them otherwise.
  const options =
    type === 'enum' || type === 'multi_select' ? parsed.data.options || [] : [];
  const key = parsed.data.key || slugifyKey(label);
  try {
    const tenantId = req.auth.tenantId;
    const { rows: mx } = await req.db.query(
      'SELECT COALESCE(MAX(sort_order), -1) + 1 AS n FROM anvatrix.custom_field_definitions WHERE tenant_id = $1',
      [tenantId],
    );
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.custom_field_definitions
         (tenant_id, key, label, type, options, required, sort_order, is_preset)
       VALUES ($1, $2, $3, $4, $5, $6, $7, FALSE)
       RETURNING ${DEF_COLS}`,
      [tenantId, key, label, type, JSON.stringify(options), !!required, mx[0].n],
    );
    return res.status(201).json(rows[0]);
  } catch (e) {
    if (e && e.code === '23505') return res.status(409).json({ error: 'key_exists' });
    return next(e);
  }
});

// PATCH /v1/custom-fields/:id — edit label / options / required / order / active. The
// `type` is immutable (changing it would invalidate already-stored values).
router.patch('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = updateSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const sets = [];
  const vals = [];
  let i = 1;
  for (const col of ['label', 'required', 'sort_order', 'is_active']) {
    if (parsed.data[col] !== undefined) {
      sets.push(`${col} = $${i++}`);
      vals.push(parsed.data[col]);
    }
  }
  if (parsed.data.options !== undefined) {
    sets.push(`options = $${i++}`);
    vals.push(JSON.stringify(parsed.data.options));
  }
  if (!sets.length) return res.status(400).json({ error: 'no_fields' });
  sets.push('updated_at = now()');
  vals.push(req.auth.tenantId, req.params.id);
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.custom_field_definitions SET ${sets.join(', ')}
        WHERE tenant_id = $${i++} AND id = $${i}
        RETURNING ${DEF_COLS}`,
      vals,
    );
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    return res.json(rows[0]);
  } catch (e) {
    return next(e);
  }
});

// DELETE /v1/custom-fields/:id — soft delete (is_active=false; stored lead values are kept).
router.delete('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.custom_field_definitions SET is_active = FALSE, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 RETURNING id`,
      [req.auth.tenantId, req.params.id],
    );
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    return res.status(204).end();
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
