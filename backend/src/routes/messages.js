'use strict';
// ============================================================================
// §7.6 WhatsApp messaging — send + conversation thread, behind the pre-send compliance gate.
//   POST /v1/customers/:id/messages  — free-form text OR an approved-template send (Day 74 + Day 76).
//   GET  /v1/customers/:id/messages  — the conversation thread (newest first), keyset-paginated (Day 76).
// Mounted at /v1/customers. On send the gate (services/whatsappPolicy) runs FIRST: blocked → 422 + an
// auditable 'blocked' row; allowed → bspClient.send → a 'sent' row (or 'failed' + 502). A template send
// (templateName) bypasses the 24h service window in the gate and MUST reference an APPROVED template.
// Both routes are within-tenant scope-gated (applyScope) — RLS only pins rows to the tenant, not to a
// user's visibility; the GET mirrors customers.js GET /:id, and the POST adds the same gate (closes a
// pre-existing IDOR) + idempotency so a retried / double-tapped send REPLAYS instead of re-sending.
// ⚠️ KNOWN LIMITATION (tracked, DAY76-PLAN §9): idempotency does NOT cover a client abort that lands
// AFTER bsp.send dispatched but BEFORE COMMIT — tenantContext rolls back the request txn on a dropped
// socket, freeing the pending key, so a retry can re-send. A full fix (persist the key/row outside the
// request txn before the BSP call) touches shared idempotency/tenantContext infra → a separate hardening.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const { applyScope } = require('../middleware/scope');
const { canSendWhatsApp } = require('../services/whatsappPolicy');
const { consentGate: parentalConsentGate } = require('../services/parentalConsent');
const { getTenantCommsConfig } = require('../services/whatsapp');
const bsp = require('../services/bspClient');
const { recordCost } = require('../services/messagingCosts');
const {
  templateVariables, buildSendComponents, templateValueMap, renderTemplateText, isPositionalKey,
} = require('../services/whatsappTemplates');
const r2 = require('../services/r2');
const { redactSecrets } = require('../services/redactSecrets');
const { markLeadWorked } = require('../services/leadWorkState');

const router = express.Router();
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Day 79 (launch-blocker fix): align to the real anvatrix.user_role enum (schema.sql) — every
// assignable role can SEND. Previously this excluded 'user' (the default salesperson role, the
// ONLY assignable front-line role) AND listed a phantom 'agent' that is not in the enum, so every
// salesperson 403'd on the headline feature. The per-customer authorization is enforced by
// applyScope (own/branch/all) below, NOT by this role gate — so widening it is safe.
const SENDER_ROLES = ['super_admin', 'admin', 'manager', 'user'];
const THREAD_PAGE = config.isTest ? 5 : 50; // small under the test suite so pagination is cheap to exercise

const sendLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  // Per-USER key (not IP) so a shared-office NAT doesn't drain one bucket for all agents.
  // authRequired runs BEFORE this limiter so req.auth is populated.
  keyGenerator: (req) => req.auth?.userId || req.ip,
  message: { error: 'too_many_requests' },
});

// Reads are cheaper than sends — a roomier per-user bucket so an open ConversationPage + paging
// doesn't trip the limiter. (Disabled under the test suite via config.isTest, like sendLimiter.)
const threadLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId || req.ip,
  message: { error: 'too_many_requests' },
});

// A send is EITHER free-form text (only inside the 24h window) OR an approved-template send
// (templateName + language [+ ordered params]). messageType stays promo|transactional — it drives
// the consent category the gate checks (isPromo) — so it is NOT folded into a discriminated union.
const sendSchema = z
  .object({
    messageType: z.enum(['promo', 'transactional']),
    text: z.string().trim().min(1).max(1024).optional(),
    templateName: z.string().trim().min(1).max(512).optional(),
    language: z.string().trim().min(2).max(15).optional(),
    // Body values: positional (ordered `params`) or named (`namedParams` keyed by {{name}}).
    params: z.array(z.string().max(1024)).max(20).optional(),
    namedParams: z.record(z.string().regex(/^[a-z][a-z0-9_]*$/).max(64), z.string().max(1024)).optional(),
    // Header inputs (22-Aug-2026): a text-header variable, a per-send media override (own R2 URL),
    // or the pin for a LOCATION header. Button inputs: dynamic URL suffix / OTP copy code, by index.
    headerParam: z.string().max(60).optional(),
    headerMediaUrl: z.string().trim().url().max(2000).optional(),
    headerLocation: z.object({
      latitude: z.coerce.number().min(-90).max(90),
      longitude: z.coerce.number().min(-180).max(180),
      name: z.string().trim().max(200).optional(),
      address: z.string().trim().max(300).optional(),
    }).optional(),
    buttonParams: z.array(z.string().max(512).nullable()).max(3).optional(),
  })
  .refine((d) => !!d.text || !!d.templateName, { message: 'text_or_template_required' })
  .refine((d) => !d.templateName || !!d.language, { message: 'language_required_for_template' });

// Best-effort comms-log write. The audit row is a side-effect — a log failure (e.g. the 'blocked'
// enum value before its migration runs) must never change the send decision / HTTP response.
async function logComm(db, { tenantId, customerId, status, content, reason, messageId, by, extraMeta }) {
  // SAVEPOINT-isolated: a log-write failure (e.g. the 'blocked' enum value before its migration
  // runs, or any transient error) ROLLs back to here and never aborts the request transaction.
  try {
    await db.query('SAVEPOINT wa_log');
    const { rows } = await db.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', $3, $4, $5, $6::jsonb)
       RETURNING id, created_at`,
      // MERGE extraMeta (e.g. template_name) — never drop the base reason/sent_by audit fields.
      [tenantId, customerId, status, content, messageId || null,
        JSON.stringify({ reason: reason || null, sent_by: by || null, ...(extraMeta || {}) })],
    );
    await db.query('RELEASE SAVEPOINT wa_log');
    return rows[0] || null; // { id, created_at } — lets the caller attach a Day-77 cost row
  } catch (e) {
    try { await db.query('ROLLBACK TO SAVEPOINT wa_log'); } catch (_) { /* txn already gone */ }
    logger.error({ err: e.message, tenantId, customerId, status }, '[wa-send] comms-log write failed');
    return null;
  }
}

// header_media_url is an additive column (Slice B). Cache whether it exists so a media-header send
// works post-migration, and a plain (non-media) send NEVER 500s if that migration hasn't run yet.
// One probe covers every optional template column the send path can use (cached per process).
const OPTIONAL_TEMPLATE_COLUMNS = ['header_type', 'header_text', 'buttons', 'header_media_url', 'parameter_format'];
let _templateColumns;
async function templateSendColumns(db) {
  if (_templateColumns === undefined) {
    const { rows } = await db.query(
      "SELECT column_name FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='whatsapp_templates' AND column_name = ANY($1::text[])",
      [OPTIONAL_TEMPLATE_COLUMNS],
    );
    _templateColumns = rows.map((r) => r.column_name);
  }
  return _templateColumns;
}

// GET /v1/customers/:id/messages — the WhatsApp conversation thread (newest first), keyset-paginated.
// Read access is gated EXACTLY like customers.js GET /:id: applyScope + req.scope.customerClause on the
// PARENT customer row (customer_communications has no assigned_agent_id/branch_id, so the clause cannot
// go on the thread query). Returns NAMED fields only — never the raw metadata JSONB (metadata.from holds
// the sender's phone). Also returns the live 24h service window so the page refreshes both in one call.
router.get('/:id/messages', authRequired, threadLimiter, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_customer_id' });
  const tenantId = req.auth.tenantId;
  const before = typeof req.query.before === 'string' && req.query.before ? req.query.before : null;
  const beforeId = typeof req.query.before_id === 'string' && UUID_RE.test(req.query.before_id) ? req.query.before_id : null;
  try {
    // Scope-gate the PARENT customer (mirror customers.js GET /:id) and derive the 24h window in one query.
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const { rows: crow } = await req.db.query(
      `SELECT w.last_inbound, w.expires_at, w.minutes_remaining
         FROM anvatrix.customers c
         LEFT JOIN LATERAL (
           SELECT MAX(created_at) AS last_inbound,
                  MAX(created_at) + INTERVAL '24 hours' AS expires_at,
                  GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (MAX(created_at) + INTERVAL '24 hours' - now())) / 60))::int AS minutes_remaining
             FROM anvatrix.customer_communications
            WHERE tenant_id = c.tenant_id AND customer_id = c.id AND channel = 'whatsapp'
              AND direction = 'inbound' AND created_at >= now() - INTERVAL '24 hours'
         ) w ON true
        WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}`,
      cparams,
    );
    if (!crow.length) return res.status(404).json({ error: 'not_found' });
    const w = crow[0];
    const whatsappWindow = w.last_inbound
      ? { open: true, last_inbound_at: w.last_inbound, expires_at: w.expires_at, minutes_remaining: w.minutes_remaining }
      : { open: false, last_inbound_at: null, expires_at: null, minutes_remaining: 0 };

    // Keyset pagination on (created_at, id) DESC — NOT OFFSET (degrades + can gap/dupe on a partitioned
    // table when a new row arrives between pages). before + before_id are required as a PAIR (the server
    // only ever issues them together in next_cursor); a lone `before` is ignored (→ first page) rather
    // than degrading to a timestamp-only `<` that would skip rows sharing the cursor's created_at.
    // Fetch one extra row to compute has_more.
    const tparams = [tenantId, id];
    let cursor = '';
    if (before && beforeId) {
      tparams.push(before);
      const tsIdx = tparams.length;
      tparams.push(beforeId);
      cursor = ` AND (created_at, id) < ($${tsIdx}::timestamptz, $${tparams.length}::uuid)`;
    }
    tparams.push(THREAD_PAGE + 1);
    const { rows } = await req.db.query(
      `SELECT id, direction, status, content, external_id, created_at,
              metadata->>'timestamp' AS provider_ts, metadata->>'type' AS msg_type,
              metadata->>'reason' AS block_reason,
              metadata->>'sent_by' AS sent_by, (metadata->'ai'->>'handoff')::boolean AS ai_handoff,
              metadata->'ai'->>'source' AS ai_source
         FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp'${cursor}
        ORDER BY created_at DESC, id DESC
        LIMIT $${tparams.length}`,
      tparams,
    );
    const hasMore = rows.length > THREAD_PAGE;
    const messages = hasMore ? rows.slice(0, THREAD_PAGE) : rows;
    const last = messages.length ? messages[messages.length - 1] : null;
    return res.json({
      messages,
      has_more: hasMore,
      next_cursor: hasMore && last ? { before: last.created_at, before_id: last.id } : null,
      whatsapp_window: whatsappWindow,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/customers/:id/messages — run the compliance gate, then send (free-form text OR template).
// idempotency (after tenantContext) honours an Idempotency-Key so a retry replays instead of re-sending.
router.post('/:id/messages', authRequired, sendLimiter, tenantContext, idempotency, requireRole(...SENDER_ROLES), applyScope,
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_customer_id' });
    const parsed = sendSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const {
    messageType, text, templateName, language, params, namedParams, headerParam, headerMediaUrl, headerLocation, buttonParams,
  } = parsed.data;
    const tenantId = req.auth.tenantId;
    try {
      // Within-tenant visibility gate (RLS scopes by tenant only). Mirror customers.js GET /:id: a
      // scope-gated existence probe FIRST so an agent can't message a customer outside their scope.
      const sparams = [tenantId, id];
      const sscope = req.scope.customerClause(sparams);
      const vis = await req.db.query(
        `SELECT 1 FROM anvatrix.customers
          WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${sscope ? ` AND ${sscope}` : ''}`,
        sparams,
      );
      if (!vis.rows.length) return res.status(404).json({ error: 'customer_not_found' });

      // Day 143 (DPDP §9) — an edu-tech lead may be a minor: block ALL outbound messaging until a
      // parent/guardian has verified consent (parentalConsent service; fails OPEN before the migration
      // / for non-edu-tech tenants). Log an auditable 'blocked' row, mirroring the compliance gate below.
      const parentalBlock = await parentalConsentGate(req.db, tenantId, id);
      if (parentalBlock) {
        await logComm(req.db, {
          tenantId, customerId: id, status: 'blocked',
          content: text || (templateName ? `[template] ${templateName}` : null),
          reason: parentalBlock.reason, by: req.auth.userId,
          extraMeta: templateName ? { template_name: templateName } : undefined,
        });
        logger.info({ tenantId, customerId: id, reason: parentalBlock.reason }, '[wa-send] blocked: parental consent unverified');
        return res.status(422).json({ error: 'send_blocked', reason: parentalBlock.reason });
      }

      // templateName (truthy) makes the gate bypass the 24h window (whatsappPolicy); approval is checked below.
      const gate = await canSendWhatsApp(req.db, { tenantId, customerId: id, messageType, templateName });
      if (!gate.allowed) {
        if (gate.customer) {
          await logComm(req.db, {
            tenantId, customerId: id, status: 'blocked',
            content: text || (templateName ? `[template] ${templateName}` : null),
            reason: gate.reason, by: req.auth.userId,
            extraMeta: templateName ? { template_name: templateName } : undefined,
          });
        }
        logger.info({ tenantId, customerId: id, reason: gate.reason, messageType }, '[wa-send] blocked by compliance gate');
        return res
          .status(gate.reason === 'customer_not_found' ? 404 : 422)
          .json({ error: 'send_blocked', reason: gate.reason, detail: gate.detail });
      }

      // "Not set up at all" (409) vs "the BSP rejected this send" (502): bspClient.send fails over
      // to AiSensy, so a 360Dialog rejection on a tenant without an AiSensy key surfaces as an
      // 'unconfigured' BspError — checking config UP FRONT keeps that from being mislabelled 409.
      // Provider-aware so it mirrors bspClient.send's routing: a Cloud API tenant needs the cloud
      // token + phone-number-id; a BSP tenant needs the 360Dialog key.
      const cfg = await getTenantCommsConfig(tenantId);
      const configured = cfg && (cfg.activeBsp === 'cloud_api'
        ? !!(cfg.cloudAccessToken && cfg.cloudPhoneNumberId)
        : !!cfg.apiKey);
      if (!configured) {
        return res.status(409).json({ error: 'whatsapp_not_configured' });
      }

      const to = gate.customer.phone_e164.replace(/^\+/, '');
      let payload;
      let content = text || null;
      let extraMeta;
      let category = 'service'; // Day 77 WhatsApp billing category — template→its category, free-form→service
      if (templateName) {
        // Look up the template on req.db (RLS). HARD-block unless status='approved' — the gate's window
        // bypass is NOT an authorization to send an unapproved template.
        const optionalCols = await templateSendColumns(req.db);
        const extraCols = optionalCols.length ? `, ${optionalCols.join(', ')}` : '';
        const { rows: tpl } = await req.db.query(
          `SELECT body, status, category${extraCols} FROM anvatrix.whatsapp_templates
            WHERE tenant_id = $1 AND name = $2 AND LOWER(language) = LOWER($3)`,
          [tenantId, templateName, language],
        );
        if (!tpl.length) return res.status(404).json({ error: 'template_not_found' });
        if (tpl[0].status !== 'approved') {
          return res.status(422).json({ error: 'template_not_approved', detail: tpl[0].status });
        }
        // Defence-in-depth: never send a template with an unfilled variable. Positional sends must
        // supply EXACTLY one value per unique {{n}}; named sends are keyed by {{name}}.
        const keys = templateVariables(tpl[0].body);
        const positional = keys.every(isPositionalKey);
        const vars = Array.isArray(params) ? params : [];
        if (positional && !namedParams && vars.length !== keys.length) {
          return res.status(422).json({ error: 'template_params_mismatch', detail: `expected ${keys.length}, got ${vars.length}` });
        }
        // A per-send media override must be a file WE presigned for this tenant — never an
        // arbitrary / cross-tenant URL handed to Meta under our name.
        const ownMedia = (url) => r2.isOwnTenantPublicUrl(url, { tenantId, purpose: 'template_media', scope: 'workspace' })
          || r2.isOwnTenantPublicUrl(url, { tenantId, purpose: 'template_send_media', scope: 'workspace' });
        if (headerMediaUrl && !ownMedia(headerMediaUrl)) {
          return res.status(400).json({ error: 'invalid_media_url' });
        }
        const bodyParams = namedParams && !positional ? namedParams : vars;
        let components;
        try {
          components = buildSendComponents(tpl[0], { bodyParams, headerParam, headerMediaUrl, headerLocation, buttonParams });
        } catch (e) {
          if (e && e.code === 'missing_template_value') {
            return res.status(422).json({ error: 'template_params_mismatch', detail: `missing ${e.detail}` });
          }
          if (e && e.code === 'header_location_required') {
            return res.status(422).json({ error: 'header_location_required' });
          }
          if (e && e.code === 'template_value_invalid') {
            return res.status(422).json({ error: 'template_value_invalid', detail: e.detail });
          }
          throw e;
        }
        payload = {
          messaging_product: 'whatsapp',
          to,
          type: 'template',
          template: { name: templateName, language: { code: language }, components },
        };
        // Log the FILLED message so the thread reads naturally on reload, not the raw {{…}} body.
        const valueMap = templateValueMap(keys, bodyParams);
        content = renderTemplateText(tpl[0].body, valueMap);
        extraMeta = {
          template_name: templateName,
          template_language: language,
          ...(keys.length ? { template_params: positional ? vars : valueMap } : {}),
          ...(headerParam ? { template_header_param: headerParam } : {}),
          ...(headerMediaUrl ? { template_header_media_url: headerMediaUrl } : {}),
          ...(headerLocation ? { template_header_location: headerLocation } : {}),
          ...(buttonParams && buttonParams.length ? { template_button_params: buttonParams } : {}),
        };
        // Day 77: whatsapp_templates.category is UPPERCASE (MARKETING/UTILITY/AUTHENTICATION) → lowercase
        // for the cost ledger; an unexpected/empty value falls back to 'service' (free) to avoid over-billing.
        category = String(tpl[0].category || '').toLowerCase() || 'service';
      } else {
        payload = { messaging_product: 'whatsapp', to, type: 'text', text: { body: text } };
      }

      let result;
      try {
        result = await bsp.send(tenantId, payload);
      } catch (e) {
        if (e instanceof bsp.BspError) {
          await logComm(req.db, { tenantId, customerId: id, status: 'failed', content, reason: e.code || 'bsp_error', by: req.auth.userId, extraMeta });
          logger.warn({ tenantId, customerId: id, err: e.message, code: e.code }, '[wa-send] BSP send failed');
          return res.status(502).json({ error: 'send_failed', detail: redactSecrets(e.message, [cfg.cloudAccessToken]) });
        }
        throw e;
      }

      const logged = await logComm(req.db, { tenantId, customerId: id, status: 'sent', content, messageId: result.messageId, by: req.auth.userId, extraMeta });
      if (logged) {
        // Attach a per-message cost estimate row (best-effort; SAVEPOINT-isolated in recordCost).
        await recordCost(req.db, {
          tenantId, customerId: id, commId: logged.id, commCreatedAt: logged.created_at,
          category, provider: result.provider,
        });
      }
      // A human just messaged this lead - that is work, so it leaves the New bucket. Placed AFTER
      // the send actually succeeded (never on a 4xx/5xx path), inside the same tenant txn as the
      // comm log, and a no-op unless the lead is still at 'lead'. This route is the 1:1 human
      // composer only; AI auto-replies and broadcasts run elsewhere and deliberately do NOT promote.
      await markLeadWorked(req.db, {
        tenantId, customerId: id, trigger: 'whatsapp', actorId: req.auth.userId,
      });
      return res.status(201).json({ message: { status: 'sent', external_id: result.messageId, provider: result.provider, template_name: templateName || null } });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
