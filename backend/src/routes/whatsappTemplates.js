'use strict';
// ============================================================================
// WhatsApp template management — admin API (§7.6, Day 73). Mounted at /v1/whatsapp/templates.
// GET: the tenant's templates + status. POST: submit a new template through the tenant's
// active provider (Cloud API direct for V1, 360Dialog only for legacy/fallback tenants), stored
// status='pending'; Meta's approve/reject arrives later on the inbound webhook. Admin-only.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { getTenantCommsConfig } = require('../services/whatsapp');
const {
  submitToBsp,
  templateTableReady,
  templateComponentsReady,
  templateVariableMapReady,
  templateHeaderMediaReady,
  templateParameterFormatReady,
  syncTemplatesFromBsp,
  detectParameterFormat,
  templateVariables,
  urlButtonHasVariable,
  HEADER_FORMATS_MEDIA,
} = require('../services/whatsappTemplates');
const { BspError } = require('../services/bspClient');
const r2 = require('../services/r2');
const { redactSecrets } = require('../services/redactSecrets');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const SENDERS = requireRole('super_admin', 'admin', 'manager', 'user');

// OWN limiters (config.isTest bypass) — mirrors holidays.js / customFields.js.
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 20, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Day-73 columns (always present). The Day-74 component columns are returned only once their
// additive migration has run (templateComponentsReady) — keeps GET/POST working pre-migration.
const BASE_COLS =
  'id, name, language, category, body, status, quality_rating, rejection_reason, meta_template_id, submitted_via, created_at, updated_at';
const COMP_COLS =
  'id, name, language, category, body, header_type, header_text, footer_text, buttons, status, quality_rating, rejection_reason, meta_template_id, submitted_via, created_at, updated_at';

// A template button — quick-reply, a URL/phone call-to-action, or the AUTHENTICATION copy-code.
const buttonSchema = z.discriminatedUnion('type', [
  z.object({ type: z.literal('QUICK_REPLY'), text: z.string().trim().min(1).max(25) }),
  z.object({
    type: z.literal('URL'),
    text: z.string().trim().min(1).max(25),
    // A dynamic link ends in {{1}} (Meta: the variable must be the URL's last segment); the
    // optional url_example is the full sample URL Meta reviews (auto-derived when absent).
    url: z.string().trim().max(2000).refine((u) => /^https:\/\/\S+$/i.test(u), { message: 'invalid_url' }),
    url_example: z.string().trim().url().max(2000).optional(),
  }),
  z.object({
    type: z.literal('PHONE_NUMBER'),
    text: z.string().trim().min(1).max(25),
    phone_number: z.string().trim().regex(/^\+?[0-9][0-9\s-]{4,19}$/), // must start with a digit
  }),
  z.object({ type: z.literal('COPY_CODE') }),
  // CATALOG: a "View catalog" CTA that opens the business's WABA-connected catalog (Slice D).
  z.object({ type: z.literal('CATALOG'), text: z.string().trim().min(1).max(25) }),
]);

const submitSchema = z
  .object({
    name: z.string().regex(/^[a-z0-9_]{1,512}$/), // Meta requires lowercase snake_case
    language: z.string().min(2).max(10),
    category: z.enum(['MARKETING', 'UTILITY', 'AUTHENTICATION']),
    headerText: z.string().trim().min(1).max(60).optional(), // TEXT header
    // Media header (Slice B): IMAGE/VIDEO/DOCUMENT with a public R2 media URL. 'TEXT'/absent → headerText.
    // LOCATION (22-Aug-2026): a map-pin header whose coordinates are supplied at send time.
    headerType: z.enum(['TEXT', 'IMAGE', 'VIDEO', 'DOCUMENT', 'LOCATION']).optional(),
    headerMediaUrl: z.string().trim().url().max(2000).optional(),
    body: z.string().min(1).max(1024),
    footerText: z.string().trim().min(1).max(60).optional(),
    buttons: z.array(buttonSchema).max(3).optional(),
    // Per-variable binding: variable key ("1","2",… or "first_name",…) → a CRM field
    // ('name','city',…), a custom field ('cf:<key>'), or '__manual__'. Drives the Meta `example`
    // + (Slice A2) send auto-fill. Header-text variables bind under their own key too.
    variableMap: z.record(z.string().max(64), z.string().max(200)).optional(),
  })
  .refine((d) => !['IMAGE', 'VIDEO', 'DOCUMENT'].includes(d.headerType) || !!d.headerMediaUrl, {
    message: 'header_media_required',
  });

// GET /v1/whatsapp/templates — the tenant's templates, newest first.
function metaSubmitErrorCode(message) {
  const lower = String(message || '').toLowerCase();
  if (lower.includes('language is being deleted') || lower.includes('content is being deleted')) {
    return {
      status: 409,
      error: 'template_language_deleting',
      detail: 'Meta is still deleting this template language. Use a new template name, or wait up to 4 weeks before reusing it.',
    };
  }
  if (lower.includes('message template category is invalid') || lower.includes('use marketing as the category')) {
    return {
      status: 422,
      error: 'template_category_invalid',
      detail: 'Meta rejected this category. Select MARKETING and submit again.',
    };
  }
  return null;
}

// GET /v1/whatsapp/templates/approved — sender-safe catalogue for the closed-window
// conversation composer. Template management remains admin-only: this endpoint cannot
// sync, submit, or expose Meta ids, rejection/quality data, or other management metadata.
// It DOES return the message shape a sender must fill (header kind/text, buttons, footer,
// parameter format, media URL for the preview) — that is the customer-visible content, not
// management data. req.db + tenant_id keep the result tenant-scoped.
router.get('/approved', readLimiter, authRequired, tenantContext, SENDERS, async (req, res, next) => {
  try {
    if (!(await templateTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const hasVariableMap = await templateVariableMapReady(req.db);
    let cols = `id, name, language, category, body, status${hasVariableMap ? ', variable_map' : ''}`;
    if (await templateComponentsReady(req.db)) cols += ', header_type, header_text, footer_text, buttons';
    if (await templateHeaderMediaReady(req.db)) cols += ', header_media_url';
    if (await templateParameterFormatReady(req.db)) cols += ', parameter_format';
    const { rows } = await req.db.query(
      `SELECT ${cols}
         FROM anvatrix.whatsapp_templates
        WHERE tenant_id = $1 AND status = 'approved'
        ORDER BY name ASC, language ASC`,
      [req.auth.tenantId],
    );
    return res.json({ templates: rows });
  } catch (e) {
    return next(e);
  }
});

router.get('/', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await templateTableReady(req.db))) return res.json({ templates: [] });
    let sync = null;
    const shouldSync = req.query.sync === '1' || req.query.sync === 'true';
    if (shouldSync) {
      const cfg = await getTenantCommsConfig(req.auth.tenantId);
      if (cfg && cfg.activeBsp === 'cloud_api' && cfg.cloudAccessToken && cfg.cloudWabaId) {
        try {
          const result = await syncTemplatesFromBsp(req.db, req.auth.tenantId, cfg);
          sync = { ok: true, ...result };
        } catch (e) {
          if (e instanceof BspError) {
            logger.warn({ err: e.message, tenantId: req.auth.tenantId, code: e.code }, '[wa-templates] sync failed');
            sync = { ok: false, reason: e.code || 'meta_sync_failed' };
          } else {
            throw e;
          }
        }
      } else {
        sync = { ok: false, reason: 'whatsapp_not_connected' };
      }
    }
    let cols = (await templateComponentsReady(req.db)) ? COMP_COLS : BASE_COLS;
    if (await templateVariableMapReady(req.db)) cols += ', variable_map';
    if (await templateHeaderMediaReady(req.db)) cols += ', header_media_url';
    if (await templateParameterFormatReady(req.db)) cols += ', parameter_format';
    const { rows } = await req.db.query(
      `SELECT ${cols} FROM anvatrix.whatsapp_templates WHERE tenant_id = $1 ORDER BY created_at DESC`,
      [req.auth.tenantId],
    );
    return res.json({ templates: rows, sync });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/whatsapp/templates — submit a new template to the active provider, then store it.
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = submitSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { name, language, category, body, headerText, headerType, headerMediaUrl, footerText, buttons, variableMap } = parsed.data;
  // Header is EITHER TEXT (headerText) OR media (IMAGE/VIDEO/DOCUMENT + headerMediaUrl) OR LOCATION.
  const ht = headerType || (headerText ? 'TEXT' : null);
  const tenantId = req.auth.tenantId;
  // Variable format: {{1}} positional or {{name}} named — never mixed; a text header carries at
  // most one variable; a dynamic URL button must end in {{1}}.
  let parameterFormat;
  try {
    parameterFormat = detectParameterFormat([body, ht === 'TEXT' ? headerText : null]) || 'POSITIONAL';
  } catch (e) {
    if (e && (e.code === 'template_variable_format_mixed' || e.code === 'template_variable_name_invalid')) {
      return res.status(400).json({ error: e.code, detail: e.detail || e.message });
    }
    return next(e);
  }
  if (ht === 'TEXT' && templateVariables(headerText).length > 1) {
    return res.status(400).json({ error: 'header_variable_limit', detail: 'A header can hold one variable.' });
  }
  for (const b of buttons || []) {
    if (b.type !== 'URL') continue;
    const hasVar = /\{\{/.test(b.url);
    if (hasVar && !(urlButtonHasVariable(b.url) && /\{\{\s*1\s*\}\}$/.test(b.url))) {
      return res.status(400).json({ error: 'url_button_variable_position', detail: 'A dynamic link must end with {{1}}.' });
    }
  }
  try {
    if (!(await templateTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    // header/footer/buttons need the additive Day-74 migration; until it runs, accept body-only.
    const componentsReady = await templateComponentsReady(req.db);
    // variable_map is a separate additive migration; if absent we still submit (the Meta `example`
    // is built in-memory from variableMap) but skip persisting the binding map (graceful degrade).
    const varMapReady = await templateVariableMapReady(req.db);
    const headerMediaReady = await templateHeaderMediaReady(req.db);
    const paramFormatReady = await templateParameterFormatReady(req.db);
    const hasComponents = !!(ht || footerText || (buttons && buttons.length));
    if (hasComponents && !componentsReady) {
      return res.status(503).json({ error: 'components_not_migrated' });
    }
    // NAMED variables / LOCATION headers must be persisted faithfully (the send path reads them
    // back) — refuse rather than silently store a template we could not send correctly.
    if ((parameterFormat === 'NAMED' || ht === 'LOCATION') && !paramFormatReady) {
      return res.status(503).json({ error: 'parameter_format_not_migrated' });
    }
    // A media header needs the Slice-B column to persist its URL, and that URL MUST be one we
    // presigned for THIS tenant's template media — never an arbitrary / cross-tenant / js: URL.
    if (HEADER_FORMATS_MEDIA.includes(ht)) {
      if (!headerMediaReady) return res.status(503).json({ error: 'header_media_not_migrated' });
      if (!r2.isOwnTenantPublicUrl(headerMediaUrl, { tenantId, purpose: 'template_media', scope: 'workspace' })) {
        return res.status(400).json({ error: 'invalid_media_url' });
      }
    }

    const cfg = await getTenantCommsConfig(tenantId);
    const configured = cfg && (cfg.activeBsp === 'cloud_api'
      ? (cfg.cloudAccessToken && cfg.cloudWabaId)
      : cfg.apiKey);
    if (!configured) return res.status(409).json({ error: 'whatsapp_not_configured' });

    // Serialize concurrent submits of the SAME (name, language) — the advisory lock (held to the
    // request-txn commit) stops two parallel POSTs both passing the dup-check + double-submitting
    // to Meta. Mirrors the holidays.js pre-insert advisory-lock pattern.
    await req.db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [
      `wa_tpl:${tenantId}:${name}:${language}`,
    ]);

    // (name, language) is Meta's template identity — don't double-submit one we already hold.
    const dup = await req.db.query(
      'SELECT 1 FROM anvatrix.whatsapp_templates WHERE tenant_id = $1 AND name = $2 AND language = $3 LIMIT 1',
      [tenantId, name, language],
    );
    if (dup.rows.length) return res.status(409).json({ error: 'template_exists' });

    // Submit to the BSP FIRST — only persist a template we actually sent to Meta.
    let submission;
    try {
      submission = await submitToBsp(cfg, {
        name, language, category, body, headerText, headerType: ht, headerMediaUrl, footerText, buttons, variableMap, parameterFormat,
      });
    } catch (e) {
      if (e instanceof BspError) {
        logger.warn({ err: e.message, tenantId, code: e.code }, '[wa-templates] BSP submit rejected');
        // The media-sample upload (Resumable Upload API) failed before Meta saw the template.
        if (['media_fetch_failed', 'media_too_large', 'media_type_unsupported', 'media_handle_upload_failed', 'header_media_required'].includes(e.code)) {
          return res.status(422).json({ error: 'template_media_upload_failed', code: e.code, detail: redactSecrets(e.detail || e.message, [cfg.cloudAccessToken]) });
        }
        const friendly = metaSubmitErrorCode(e.message);
        if (friendly) {
          return res.status(friendly.status).json({ error: friendly.error, detail: friendly.detail });
        }
        return res.status(502).json({ error: 'bsp_submit_failed', detail: redactSecrets(e.message, [cfg.cloudAccessToken]) });
      }
      throw e;
    }

    let rows;
    if (componentsReady) {
      // Build the column list dynamically so the optional additive columns are included only when
      // their migrations have run: variable_map (Slice A) and header_media_url (Slice B).
      const cols = ['tenant_id', 'name', 'language', 'category', 'body', 'header_type', 'header_text', 'footer_text', 'buttons', 'meta_template_id'];
      const vals = ['$1', '$2', '$3', '$4', '$5', '$6', '$7', '$8', '$9::jsonb', '$10'];
      const params = [
        tenantId, name, language, category, body,
        ht, ht === 'TEXT' ? (headerText || null) : null, footerText || null,
        JSON.stringify(buttons || []), submission.metaTemplateId,
      ];
      let ret = COMP_COLS;
      if (varMapReady) {
        params.push(JSON.stringify(variableMap || null));
        cols.push('variable_map'); vals.push(`$${params.length}::jsonb`); ret += ', variable_map';
      }
      if (headerMediaReady) {
        params.push(HEADER_FORMATS_MEDIA.includes(ht) ? (headerMediaUrl || null) : null);
        cols.push('header_media_url'); vals.push(`$${params.length}`); ret += ', header_media_url';
      }
      if (paramFormatReady) {
        params.push(parameterFormat);
        cols.push('parameter_format'); vals.push(`$${params.length}`); ret += ', parameter_format';
      }
      cols.push('status', 'submitted_via');
      params.push(submission.provider || 'cloud_api');
      vals.push("'pending'", `$${params.length}`);
      ({ rows } = await req.db.query(
        `INSERT INTO anvatrix.whatsapp_templates (${cols.join(', ')})
         VALUES (${vals.join(', ')})
         RETURNING ${ret}`,
        params,
      ));
    } else {
      ({ rows } = await req.db.query(
        `INSERT INTO anvatrix.whatsapp_templates
           (tenant_id, name, language, category, body, status, meta_template_id, submitted_via)
         VALUES ($1, $2, $3, $4, $5, 'pending', $6, $7)
         RETURNING ${BASE_COLS}`,
        [tenantId, name, language, category, body, submission.metaTemplateId, submission.provider || 'cloud_api'],
      ));
    }
    return res.status(201).json({ template: rows[0] });
  } catch (e) {
    if (e && e.code === '23505') return res.status(409).json({ error: 'template_exists' });
    return next(e);
  }
});

module.exports = router;
