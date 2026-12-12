'use strict';
// ============================================================================
// Generic inbound lead webhook — external lead source #5 (Day 118). Exports TWO routers:
//   • adminRouter  (/v1/lead-webhooks)        — authenticated admin CRUD: create/list/rotate/patch/
//     delete + a test-fire. The signing secret is shown PLAINTEXT exactly ONCE on create/rotate;
//     the list never returns it (only has_secret). Admin-tier only.
//   • publicRouter (/v1/public/lead-webhooks) — PUBLIC, unauthenticated submit. Mounted in server.js
//     BEFORE the fail-closed global cors() with its own origin:'*' CORS, its OWN json body parser WITH
//     a rawBody capture (required for HMAC), a small size cap, and per-IP + per-KEY rate limits.
//
// Routed by an OPAQUE immutable public_key (NOT the mutable/enumerable tenant slug — Day 113 lesson).
// Auth = the URL key (no-code Zapier) + OPTIONAL HMAC over the raw body (require_signature, default
// FALSE). Ingest reuses services/leadIngest (source='webhook', consent FORCED false) so consent/dedup/
// source invariants never drift. UTM/campaign captured from the payload into customer_sources (Day 118).
// ============================================================================
const express = require('express');
const cors = require('cors');
const crypto = require('node:crypto');
const { z } = require('zod');
const rateLimitLib = require('express-rate-limit');
const rateLimit = rateLimitLib.rateLimit || rateLimitLib;

const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const realtime = require('../services/realtime');
const { sendToTokens } = require('../firebase');
const { authRequired, requireRole } = require('../middleware/auth');
const { isConfigured, encrypt, decrypt } = require('../services/encrypt');
const { normalizePhone, normalizeEmail } = require('../services/normalize');
const { ingestLead } = require('../services/leadIngest');
const { mapPayload, computeSubmissionId, verifyHmacSignature, genWebhookKey } = require('../services/leadWebhook');

const ADMIN = [authRequired, requireRole('super_admin', 'admin')];
const UUID_RE = /^[0-9a-f-]{36}$/i;
// Admin SELECT projection — NEVER selects the signing secret value, only whether one is set.
const ADMIN_COLS =
  `id, public_key, name, (signing_secret_enc IS NOT NULL) AS has_secret, require_signature, field_map,
   is_active, delivery_count, last_received_at, lawful_basis_ack_at, created_at, updated_at`;

let _tableReadyMemo = false;
async function tableReady() {
  if (_tableReadyMemo) return true; // the table is permanent once created — don't probe on every delivery
  const { rows } = await adminPool.query("SELECT to_regclass('anvatrix.lead_webhooks') AS t");
  if (rows[0].t) _tableReadyMemo = true;
  return !!rows[0].t;
}

// Public-key resolve cache (mirrors channelConnections): a guessed-key flood must not drive one
// adminPool query per request. Caches the NULL ('no such key') result too. Invalidated on admin mutate.
const CACHE_TTL_MS = 60 * 1000;
const CACHE_MAX = 10000;
const _cache = new Map(); // publicKey -> { row|null, exp }
function _invalidate(publicKey) { _cache.delete(publicKey); }
async function resolveWebhook(publicKey) {
  const hit = _cache.get(publicKey);
  if (hit && hit.exp > Date.now()) return hit.row;
  const { rows } = await adminPool.query(
    `SELECT id, tenant_id, public_key, signing_secret_enc, require_signature, field_map, is_active
       FROM anvatrix.lead_webhooks WHERE public_key = $1`,
    [publicKey],
  );
  const row = rows[0] || null;
  if (_cache.size >= CACHE_MAX) _cache.clear();
  _cache.set(publicKey, { row, exp: Date.now() + CACHE_TTL_MS });
  return row;
}

function shapeWebhook(row) {
  return {
    id: row.id,
    public_key: row.public_key,
    url: `${config.apiBaseUrl}/v1/public/lead-webhooks/${row.public_key}`,
    name: row.name,
    has_secret: row.has_secret === true,
    require_signature: row.require_signature === true,
    field_map: row.field_map || {},
    is_active: row.is_active,
    delivery_count: row.delivery_count,
    last_received_at: row.last_received_at,
    lawful_basis_ack_at: row.lawful_basis_ack_at,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

// Map an ingestLead result → a stable status string the sender can read.
function ingestStatus(result) {
  if (result.atCap) return 'at_cap'; // never mislabel a plan-cap skip as 'deduped'
  if (result.suppressed) return 'suppressed';
  if (result.skipped) return 'deduped';
  return result.inserted ? 'created' : 'merged';
}

// Req-less agent notification (post-commit, isolated — mirrors leadForms.notifyAgentBg, webhook copy).
async function notifyAgentBg(tenantId, agentId, customerId, leadName) {
  const title = 'New webhook lead';
  const body = `${leadName || 'A lead'} arrived via an incoming webhook`;
  const deepLink = `anvatrix://customers/${customerId}`;
  await adminPool.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     VALUES ($1, $2, 'lead.assigned', $3, $4, $5, $6, 'HIGH')`,
    [tenantId, agentId, title, body, deepLink, JSON.stringify({ customer_id: customerId, source: 'webhook' })],
  );
  const tk = await adminPool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
    [tenantId, agentId],
  );
  const tokens = tk.rows.map((x) => x.fcm_token);
  if (tokens.length) {
    const r = await sendToTokens({ tokens, title, body, data: { type: 'lead.assigned', customer_id: customerId, deep_link: deepLink } });
    if (r && r.dead && r.dead.length) {
      await adminPool.query(`UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`, [r.dead]);
    }
  }
}

// Ingest one mapped lead in a caller-managed txn. Returns the ingestLead result (or {noContact:true}).
async function ingestOne(tenantId, webhookId, publicKey, mapped) {
  const phone = mapped.phoneRaw ? normalizePhone(mapped.phoneRaw) : null;
  const emailNormalized = mapped.emailRaw ? normalizeEmail(mapped.emailRaw) : null;
  const phoneE164 = phone ? phone.e164 : null;
  if (!phoneE164 && !emailNormalized) return { noContact: true };
  const sid = computeSubmissionId({ webhookKey: publicKey, explicitId: mapped.explicitId, phoneE164, emailNormalized });
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const result = await ingestLead(client, {
      tenantId,
      submissionId: sid,
      formId: webhookId,
      formKey: publicKey,
      source: 'webhook',
      consentSource: 'webhook',
      consentGranted: false, // HARD-CODED: a webhook carries no verifiable consent (DPDP)
      name: mapped.name || mapped.emailRaw || phoneE164 || 'Webhook lead',
      phoneE164,
      phoneType: phone ? phone.type : null,
      email: mapped.emailRaw || null,
      emailNormalized,
      city: mapped.city || null,
      customFields: mapped.customFields,
      eventNote: mapped.eventNote,
      metadata: { webhook_id: webhookId, event_note: mapped.eventNote || undefined },
      utmSource: mapped.utm.utmSource,
      utmMedium: mapped.utm.utmMedium,
      utmCampaign: mapped.utm.utmCampaign,
      campaignId: mapped.utm.campaignId,
      referrerUrl: mapped.utm.referrerUrl,
    });
    await client.query('COMMIT');
    return result;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

// ============================ PUBLIC SUBMIT ROUTER ============================
const publicRouter = express.Router();
publicRouter.use(cors({
  origin: '*', methods: ['POST', 'OPTIONS'], credentials: false,
  allowedHeaders: ['Content-Type', 'X-Anvatrix-Signature'],
}));
// OWN parser WITH rawBody capture (required for HMAC over the exact bytes) + a small size cap.
publicRouter.use(express.json({ limit: '32kb', verify: (req, _res, buf) => { req.rawBody = buf; } }));
// Per-IP floor (cheap DoS catch) — the global IP limiter does NOT skip this path (it's /v1/public/, not /v1/webhooks/).
publicRouter.use(rateLimit({ windowMs: 60 * 1000, max: 120, standardHeaders: true, legacyHeaders: false, skip: () => process.env.LOAD_TEST === '1' }));
// Per-KEY limiter (the right dimension: a Zapier egress IP is shared, the key is the tenant's endpoint).
const perKeyLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 60,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => `wh:${req.params.publicKey || req.ip}`,
  validate: false,
  skip: () => process.env.LOAD_TEST === '1',
});

publicRouter.post('/:publicKey', perKeyLimiter, async (req, res) => {
  const publicKey = String(req.params.publicKey || '');
  const keyId = `${publicKey.slice(0, 10)}…`; // redacted — never log the full key (it authenticates in no-secret mode)
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const wh = await resolveWebhook(publicKey);
    // 404 for BOTH unknown AND inactive — no signal that a key exists (enumeration-safe, matches leadForms).
    if (!wh || !wh.is_active) return res.status(404).json({ error: 'webhook_not_found' });

    // Optional HMAC — enforced only when the tenant opted in (require_signature) and a secret is set.
    if (wh.require_signature) {
      if (!wh.signing_secret_enc) return res.status(404).json({ error: 'webhook_not_found' });
      let secret;
      try { secret = decrypt(wh.signing_secret_enc); } catch (_) { return res.status(500).json({ error: 'verify_failed' }); }
      if (!verifyHmacSignature(req.rawBody, req.get('x-anvatrix-signature'), secret)) {
        logger.warn({ keyId }, '[lead-webhook] invalid signature');
        return res.status(401).json({ error: 'invalid_signature' });
      }
    }

    const mapped = mapPayload(req.body && typeof req.body === 'object' ? req.body : {}, wh.field_map);
    if (wh.field_map && wh.field_map.event_note) {
      if (!mapped.explicitId) return res.status(400).json({ error: 'event_id_required' });
      if (!mapped.eventNote) return res.status(400).json({ error: 'event_note_required' });
    }
    let result;
    try {
      result = await ingestOne(wh.tenant_id, wh.id, publicKey, mapped);
    } catch (e) {
      logger.error({ err: e.message, keyId }, '[lead-webhook] ingest failed');
      return res.status(500).json({ error: 'ingest_failed' }); // 5xx → Zapier retries (transient)
    }
    if (result.noContact) return res.status(400).json({ error: 'phone_or_email_required' });

    // at_cap → 503 + Retry-After so Zapier RETRIES later (200 would silently DROP the lead forever).
    if (result.atCap) { res.set('Retry-After', '3600'); return res.status(503).json({ error: 'lead_cap_reached' }); }

    // Post-commit side effects — isolated (a failure here must NEVER fail the sender's 200).
    try {
      await adminPool.query(
        `UPDATE anvatrix.lead_webhooks SET delivery_count = delivery_count + 1, last_received_at = now(), updated_at = now() WHERE id = $1`,
        [wh.id],
      );
      if (result.inserted && result.agentId) await notifyAgentBg(wh.tenant_id, result.agentId, result.customerId, result.leadName);
      if (result.inserted || (mapped.eventNote && !result.skipped)) realtime.emit(wh.tenant_id, 'customers');
    } catch (e) {
      logger.warn({ err: e.message, keyId }, '[lead-webhook] post-commit side-effect failed');
    }

    const status = ingestStatus(result);
    logger.info({ keyId, status }, '[lead-webhook] delivery handled');
    return res.json({ ok: true, status });
  } catch (e) {
    logger.error({ err: e.message, keyId }, '[lead-webhook] delivery failed');
    return res.status(500).json({ error: 'delivery_failed' });
  }
});

// ============================ ADMIN ROUTER ============================
const KNOWN_FIELDS = new Set(['name', 'phone', 'email', 'city', 'message', 'id', 'event_note']);
const createSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  lawful_basis_ack: z.literal(true), // bulk-import posture (mirrors Google Sheets): explicit acknowledgment
}).strict();
const patchSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  require_signature: z.boolean().optional(),
  is_active: z.boolean().optional(),
  field_map: z.record(z.string().trim().min(1).max(80))
    .refine((m) => Object.keys(m).length <= 20 && Object.keys(m).every((k) => KNOWN_FIELDS.has(k)), 'invalid_field_map')
    .optional(),
}).strict();

const adminRouter = express.Router();

adminRouter.get('/', ...ADMIN, async (req, res, next) => {
  try {
    if (!(await tableReady())) return res.json({ webhooks: [], not_migrated: true });
    const { rows } = await adminPool.query(
      `SELECT ${ADMIN_COLS} FROM anvatrix.lead_webhooks WHERE tenant_id = $1 ORDER BY created_at DESC`,
      [req.auth.tenantId],
    );
    return res.json({ webhooks: rows.map(shapeWebhook), encryption_configured: isConfigured() });
  } catch (e) { return next(e); }
});

adminRouter.post('/', ...ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const secret = crypto.randomBytes(32).toString('hex'); // generate + encrypt BEFORE insert (no half-state)
    let rows;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      try {
        ({ rows } = await adminPool.query(
          `INSERT INTO anvatrix.lead_webhooks
             (tenant_id, public_key, name, signing_secret_enc, lawful_basis_ack_by, lawful_basis_ack_at, created_by)
           VALUES ($1, $2, $3, $4, $5, now(), $5) RETURNING ${ADMIN_COLS}`,
          [req.auth.tenantId, genWebhookKey(), parsed.data.name || 'Incoming webhook', encrypt(secret), req.auth.userId],
        ));
        break;
      } catch (e) {
        if (e.code === '23505' && attempt < 2) continue; // astronomically unlikely public_key collision → retry
        throw e;
      }
    }
    // The signing secret is returned in PLAINTEXT exactly ONCE — never again.
    return res.status(201).json({ webhook: shapeWebhook(rows[0]), signing_secret: secret });
  } catch (e) { return next(e); }
});

adminRouter.post('/:id/rotate', ...ADMIN, async (req, res, next) => {
  const id = String(req.params.id || '');
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const secret = crypto.randomBytes(32).toString('hex');
    const { rows } = await adminPool.query(
      `UPDATE anvatrix.lead_webhooks SET signing_secret_enc = $3, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 RETURNING ${ADMIN_COLS}`,
      [req.auth.tenantId, id, encrypt(secret)],
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    _invalidate(rows[0].public_key);
    return res.json({ webhook: shapeWebhook(rows[0]), signing_secret: secret });
  } catch (e) { return next(e); }
});

adminRouter.patch('/:id', ...ADMIN, async (req, res, next) => {
  const id = String(req.params.id || '');
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const b = parsed.data;
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    // Enabling required-signature needs a secret to verify against.
    if (b.require_signature === true) {
      const cur = await adminPool.query(
        `SELECT (signing_secret_enc IS NOT NULL) AS has_secret FROM anvatrix.lead_webhooks WHERE tenant_id = $1 AND id = $2`,
        [req.auth.tenantId, id],
      );
      if (!cur.rows[0]) return res.status(404).json({ error: 'not_found' });
      if (!cur.rows[0].has_secret) return res.status(409).json({ error: 'no_secret' });
    }
    const params = [req.auth.tenantId, id];
    const sets = [];
    if (b.name !== undefined) { params.push(b.name); sets.push(`name = $${params.length}`); }
    if (typeof b.require_signature === 'boolean') { params.push(b.require_signature); sets.push(`require_signature = $${params.length}`); }
    if (typeof b.is_active === 'boolean') { params.push(b.is_active); sets.push(`is_active = $${params.length}`); }
    if (b.field_map !== undefined) { params.push(JSON.stringify(b.field_map)); sets.push(`field_map = $${params.length}::jsonb`); }
    if (!sets.length) return res.status(400).json({ error: 'nothing_to_update' });
    const { rows } = await adminPool.query(
      `UPDATE anvatrix.lead_webhooks SET ${sets.join(', ')}, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 RETURNING ${ADMIN_COLS}`,
      params,
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    _invalidate(rows[0].public_key);
    return res.json({ webhook: shapeWebhook(rows[0]) });
  } catch (e) { return next(e); }
});

adminRouter.delete('/:id', ...ADMIN, async (req, res, next) => {
  const id = String(req.params.id || '');
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await adminPool.query(
      `DELETE FROM anvatrix.lead_webhooks WHERE tenant_id = $1 AND id = $2 RETURNING public_key`,
      [req.auth.tenantId, id],
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    _invalidate(rows[0].public_key);
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

// Send a real "Test Lead" through the SAME ingest path so the admin can SEE it land in the inbox.
// Deterministic test identity → a re-test dedups (no pile-up).
adminRouter.post('/:id/test', ...ADMIN, async (req, res, next) => {
  const id = String(req.params.id || '');
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const wh = (await adminPool.query(
      `SELECT id, tenant_id, public_key FROM anvatrix.lead_webhooks WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, id],
    )).rows[0];
    if (!wh) return res.status(404).json({ error: 'not_found' });
    const testEmail = `webhook-test+${wh.public_key.slice(3, 11)}@example.com`;
    const mapped = mapPayload({ name: 'Test Lead (webhook)', email: testEmail, message: 'A test lead from the Anvatrix webhook tester.' });
    let result;
    try {
      result = await ingestOne(wh.tenant_id, wh.id, wh.public_key, mapped);
    } catch (e) { return next(e); }
    if (result.inserted) { try { realtime.emit(wh.tenant_id, 'customers'); } catch (_) { /* soft */ } }
    return res.json({ ok: true, status: ingestStatus(result), customer_id: result.customerId || null });
  } catch (e) { return next(e); }
});

module.exports = { adminRouter, publicRouter };
