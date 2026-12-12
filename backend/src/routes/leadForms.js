'use strict';
// ============================================================================
// Website form embed — external lead source #3 (Day 113). Exports TWO routers:
//   • adminRouter  (/v1/lead-forms)        — authenticated admin CRUD: create / list / toggle forms,
//     returns the copy-paste embed snippet. Admin-tier only.
//   • publicRouter (/v1/public/lead-forms) — PUBLIC, unauthenticated submit from the tenant's OWN
//     website (arbitrary origin). Mounted in server.js BEFORE the fail-closed global cors() with its
//     own permissive CORS (origin:'*', no credentials — it never reads cookies/JWT, so it is safe),
//     its own body parser, and a strict per-IP rate limit. Spam controls: Cloudflare Turnstile +
//     honeypot + rate limit + optional Origin allowlist. The create reuses services/leadIngest (the
//     FB pipeline's twin) so consent/dedup/source invariants never drift.
// ============================================================================
const express = require('express');
const cors = require('cors');
const crypto = require('node:crypto');
const { z } = require('zod');
const rateLimitLib = require('express-rate-limit');
const rateLimit = rateLimitLib.rateLimit || rateLimitLib; // v7 named / v6 default

const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const realtime = require('../services/realtime');
const { sendToTokens } = require('../firebase');
const { authRequired, requireRole } = require('../middleware/auth');
const { normalizePhone, normalizeEmail } = require('../services/normalize');
const { verifyTurnstile } = require('../services/turnstile');
const { ingestWebFormLead } = require('../services/leadIngest');

async function tableReady() {
  const { rows } = await adminPool.query("SELECT to_regclass('anvatrix.lead_forms') AS t");
  return !!rows[0].t;
}

function genPublicKey() {
  return `lf_${crypto.randomBytes(18).toString('base64url')}`;
}

// ── Settings schema + sanitizers (Day 114 customization) ────────────────────────────────────────
// The customizable fields. `consent` is FIXED (DPDP lawful-basis capture) — never disableable; only
// its label is editable. phone + email are the reachable identities — at least ONE must stay enabled
// (leadIngest requires phone OR email), enforced in normalizeSettings.
const CUSTOM_FIELD_KEYS = ['name', 'email', 'phone', 'city', 'message'];
const DEFAULT_FIELDS = [
  { key: 'name', label: 'Name', enabled: true, required: true },
  { key: 'email', label: 'Email', enabled: true, required: false },
  { key: 'phone', label: 'Phone', enabled: true, required: false },
  { key: 'city', label: 'City', enabled: true, required: false },
  { key: 'message', label: 'Message', enabled: true, required: false },
];
const DEFAULT_COLORS = { primary: '#4f46e5', text: '#111827', bg: '#ffffff', buttonText: '#ffffff' };
const DEFAULT_CONSENT_LABEL = 'I agree to be contacted.';
const DEFAULT_SUCCESS = 'Thank you! We will contact you shortly.';
const HEX_RE = /^#[0-9a-fA-F]{6}$/;

// Escape a tenant-supplied string for safe interpolation into the generated HTML (labels, consent).
function htmlEscape(s) {
  return String(s == null ? '' : s).replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}
// A color is ONLY trusted if it's a #rrggbb hex (so it can't break out of the inline style attribute).
function safeColor(v, fallback) {
  return typeof v === 'string' && HEX_RE.test(v.trim()) ? v.trim() : fallback;
}
// http(s)-only absolute URL (blocks javascript:/data: — the snippet sets window.location from this AND
// the submit response echoes it). Returns the normalized URL or null.
function safeRedirect(v) {
  if (typeof v !== 'string' || !v.trim()) return null;
  try {
    const u = new URL(v.trim());
    return u.protocol === 'https:' || u.protocol === 'http:' ? u.toString() : null;
  } catch {
    return null;
  }
}

// Normalize a stored-or-incoming settings object → a clean, fully-defaulted shape. Used both when
// WRITING (PATCH) and when rendering the snippet. Backward-compatible: a D113 row with settings={} or
// {redirect_url} resolves to sane defaults.
function normalizeSettings(raw) {
  const s = raw && typeof raw === 'object' ? raw : {};
  const byKey = {};
  if (Array.isArray(s.fields)) {
    for (const f of s.fields) {
      if (f && CUSTOM_FIELD_KEYS.includes(f.key)) {
        byKey[f.key] = {
          enabled: f.enabled !== false,
          required: f.required === true,
          label: typeof f.label === 'string' && f.label.trim() ? f.label.trim().slice(0, 60) : null,
        };
      }
    }
  }
  const fields = DEFAULT_FIELDS.map((d) => ({
    key: d.key,
    label: (byKey[d.key] && byKey[d.key].label) || d.label,
    enabled: byKey[d.key] ? byKey[d.key].enabled : d.enabled,
    required: byKey[d.key] ? byKey[d.key].required : d.required,
  }));
  // Invariant: at least one reachable identity (phone OR email) must stay enabled, else every
  // submission hard-fails leadIngest's phone_or_email_required.
  const email = fields.find((f) => f.key === 'email');
  const phone = fields.find((f) => f.key === 'phone');
  if (email && phone && !email.enabled && !phone.enabled) email.enabled = true;

  const c = s.colors && typeof s.colors === 'object' ? s.colors : {};
  const colors = {
    primary: safeColor(c.primary, DEFAULT_COLORS.primary),
    text: safeColor(c.text, DEFAULT_COLORS.text),
    bg: safeColor(c.bg, DEFAULT_COLORS.bg),
    buttonText: safeColor(c.buttonText, DEFAULT_COLORS.buttonText),
  };
  const consentLabel = typeof s.consent_label === 'string' && s.consent_label.trim()
    ? s.consent_label.trim().slice(0, 120)
    : DEFAULT_CONSENT_LABEL;
  const successMessage = typeof s.success_message === 'string' && s.success_message.trim()
    ? s.success_message.trim().slice(0, 300)
    : DEFAULT_SUCCESS;

  return {
    fields,
    colors,
    consent_label: consentLabel,
    success_message: successMessage,
    redirect_url: safeRedirect(s.redirect_url),
  };
}

// A self-contained HTML+JS form the tenant pastes into their site, RENDERED FROM the form's settings
// (Day 114): only enabled fields appear (with configured labels/required), colors are injected as
// inline CSS, the consent checkbox is always present (DPDP). All tenant strings are HTML-escaped;
// colors are hex-validated; success message is JSON+<-escaped (no </script> breakout); the runtime
// redirect is http(s)-only (server-sanitized). POSTs urlencoded (CORS simple request — no preflight).
function embedSnippet(publicKey, rawSettings) {
  const action = `${config.apiBaseUrl}/v1/public/lead-forms/${publicKey}`;
  const s = normalizeSettings(rawSettings);
  const siteKey = (config.turnstile && config.turnstile.siteKey) || '';
  const tsWidget = siteKey ? `\n  <div class="cf-turnstile" data-sitekey="${siteKey}"></div>` : '';
  const tsScript = siteKey
    ? '\n<script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>'
    : '';
  const inputCss = 'width:100%;margin:6px 0;padding:8px;box-sizing:border-box';
  const fieldHtml = s.fields
    .filter((f) => f.enabled)
    .map((f) => {
      const label = htmlEscape(f.label);
      const req = f.required ? ' required' : '';
      if (f.key === 'message') {
        return `  <textarea name="message" placeholder="${label}"${req} style="${inputCss}"></textarea>`;
      }
      const type = f.key === 'email' ? 'email' : 'text';
      return `  <input name="${f.key}" type="${type}" placeholder="${label}"${req} style="${inputCss}" />`;
    })
    .join('\n');
  // JSON-encode the success message AND escape '<' so it can never terminate the <script> element.
  const successJs = JSON.stringify(s.success_message).replace(/</g, '\\u003c');
  return `<!-- Anvatrix lead form -->
<form id="anvatrix-lead-form" style="max-width:420px;font-family:sans-serif;color:${s.colors.text};background:${s.colors.bg};padding:16px;border-radius:8px">
${fieldHtml}
  <input type="text" name="company_website" tabindex="-1" autocomplete="off" style="position:absolute;left:-9999px" aria-hidden="true" />${tsWidget}
  <label style="display:block;margin:8px 0;font-size:13px"><input type="checkbox" name="consent" /> ${htmlEscape(s.consent_label)}</label>
  <button type="submit" style="background:${s.colors.primary};color:${s.colors.buttonText};border:0;border-radius:6px;padding:10px 16px;cursor:pointer;width:100%">Submit</button>
</form>${tsScript}
<script>
(function () {
  var f = document.getElementById('anvatrix-lead-form');
  var sid = (window.crypto && crypto.randomUUID) ? crypto.randomUUID() : (Date.now() + '-' + Math.random().toString(16).slice(2));
  f.addEventListener('submit', function (e) {
    e.preventDefault();
    var p = new URLSearchParams();
    new FormData(f).forEach(function (v, k) { if (k !== 'consent') p.set(k, v); });
    p.set('consent', f.querySelector('[name=consent]').checked ? 'true' : 'false');
    p.set('submission_id', sid);
    fetch('${action}', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: p.toString() })
      .then(function (r) { return r.json(); })
      .then(function (d) {
        if (d && d.ok) {
          if (d.redirect_url) { window.location.href = d.redirect_url; return; }
          f.innerHTML = '<p>' + ${successJs} + '</p>';
        } else { alert('Could not submit. Please try again.'); }
      })
      .catch(function () { alert('Could not submit. Please try again.'); });
  });
})();
</script>`;
}

function shapeForm(row, { withSnippet = false } = {}) {
  const out = {
    id: row.id,
    public_key: row.public_key,
    name: row.name,
    is_active: row.is_active,
    submission_count: row.submission_count,
    allowed_origins: row.allowed_origins || [],
    // Return NORMALIZED settings (full shape with defaults) so the customization UI always sees the
    // complete fields/colors/labels — even for a D113 row whose stored settings is {} or {redirect_url}.
    settings: normalizeSettings(row.settings),
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
  if (withSnippet) out.embed_snippet = embedSnippet(row.public_key, row.settings);
  return out;
}

function truthyConsent(v) {
  return v === true || v === 'on' || v === 'true' || v === '1';
}

// ============================ PUBLIC SUBMIT ROUTER ============================
const submitSchema = z
  .object({
    submission_id: z.string().trim().min(8).max(80).optional(),
    name: z.string().trim().max(200).optional(),
    email: z.string().trim().max(320).optional(),
    phone: z.string().trim().max(40).optional(),
    city: z.string().trim().max(120).optional(),
    message: z.string().trim().max(4000).optional(),
    consent: z.union([z.boolean(), z.string()]).optional(),
    company_website: z.string().max(200).optional(), // honeypot
    'cf-turnstile-response': z.string().max(4000).optional(),
  })
  .passthrough();

const publicRouter = express.Router();
publicRouter.use(
  cors({ origin: '*', methods: ['POST', 'OPTIONS'], allowedHeaders: ['Content-Type'], credentials: false }),
);
publicRouter.use(express.json({ limit: '64kb' }));
publicRouter.use(express.urlencoded({ extended: false, limit: '64kb' }));
publicRouter.use(
  rateLimit({
    windowMs: 10 * 60 * 1000,
    max: 30, // per IP — far stricter than the global 3000/min floor; a real form never bursts this
    standardHeaders: true,
    legacyHeaders: false,
    skip: () => process.env.LOAD_TEST === '1',
  }),
);

publicRouter.post('/:publicKey', async (req, res) => {
  const publicKey = String(req.params.publicKey || '');
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await adminPool.query(
      `SELECT id, tenant_id, public_key, settings, allowed_origins, is_active
         FROM anvatrix.lead_forms WHERE public_key = $1`,
      [publicKey],
    );
    const form = rows[0];
    if (!form || !form.is_active) return res.status(404).json({ error: 'form_not_found' });

    const parsed = submitSchema.safeParse(req.body || {});
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
    const d = parsed.data;

    // Honeypot: a bot that fills the hidden field → ACK 200 (never reveal the trap) and drop.
    if (d.company_website && String(d.company_website).trim() !== '') {
      logger.info({ publicKey }, '[lead-form] honeypot tripped — dropped');
      return res.json({ ok: true });
    }

    // Optional per-form Origin allowlist (D114 manages it; empty = any).
    const origin = req.get('origin');
    if (Array.isArray(form.allowed_origins) && form.allowed_origins.length && origin && !form.allowed_origins.includes(origin)) {
      logger.warn({ publicKey, origin }, '[lead-form] origin not allowed');
      return res.status(403).json({ error: 'origin_not_allowed' });
    }

    // Cloudflare Turnstile (skipped if TURNSTILE_SECRET unset — dev/internal).
    const ts = await verifyTurnstile(d['cf-turnstile-response'], req.ip);
    if (!ts.ok) return res.status(400).json({ error: 'captcha_failed' });

    const phone = d.phone ? normalizePhone(d.phone) : null;
    const emailNormalized = d.email ? normalizeEmail(d.email) : null;
    // Need at least one reachable identity to dedup + contact meaningfully.
    if (!phone && !emailNormalized) return res.status(400).json({ error: 'phone_or_email_required' });

    const submissionId = d.submission_id || crypto.randomUUID();
    const name = (d.name && d.name.trim()) || (d.email && d.email.trim()) || (phone && phone.e164) || 'Website lead';
    const customFields = {};
    if (d.message && d.message.trim()) customFields.message = d.message.trim();

    const client = await adminPool.connect();
    let result;
    try {
      await client.query('BEGIN');
      result = await ingestWebFormLead(client, {
        tenantId: form.tenant_id,
        submissionId,
        formId: form.id,
        formKey: publicKey,
        name,
        phoneE164: phone ? phone.e164 : null,
        phoneType: phone ? phone.type : null,
        email: d.email ? d.email.trim() : null,
        emailNormalized,
        city: d.city ? d.city.trim() : null,
        customFields,
        consentGranted: truthyConsent(d.consent),
        metadata: { origin: origin || null },
      });
      await client.query('COMMIT');
    } catch (e) {
      await client.query('ROLLBACK').catch(() => {});
      throw e;
    } finally {
      client.release();
    }

    // Post-commit side effects — fully isolated (a failure here must NEVER fail the visitor's 200).
    try {
      await adminPool.query(
        `UPDATE anvatrix.lead_forms SET submission_count = submission_count + 1, updated_at = now() WHERE id = $1`,
        [form.id],
      );
      if (result && result.inserted && result.agentId) {
        await notifyAgentBg(form.tenant_id, result.agentId, result.customerId, result.leadName);
      }
      if (result && result.inserted) realtime.emit(form.tenant_id, 'customers');
    } catch (e) {
      logger.warn({ err: e.message, publicKey }, '[lead-form] post-commit side-effect failed');
    }

    // Re-sanitize at read time too (a legacy D113 row could hold an unguarded redirect_url).
    const redirectUrl = safeRedirect(form.settings && form.settings.redirect_url);
    logger.info({ publicKey, inserted: !!(result && result.inserted) }, '[lead-form] submission handled');
    return res.json({ ok: true, redirect_url: redirectUrl || null });
  } catch (e) {
    logger.error({ err: e.message, publicKey }, '[lead-form] submit failed');
    return res.status(500).json({ error: 'submit_failed' });
  }
});

// Req-less agent notification (mirrors leadgenSweeper.notifyAgentBg; web-form copy). Post-commit, isolated.
async function notifyAgentBg(tenantId, agentId, customerId, leadName) {
  const title = 'New website lead';
  const body = `${leadName || 'A lead'} just submitted your website form`;
  const deepLink = `anvatrix://customers/${customerId}`;
  await adminPool.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     VALUES ($1, $2, 'lead.assigned', $3, $4, $5, $6, 'HIGH')`,
    [tenantId, agentId, title, body, deepLink, JSON.stringify({ customer_id: customerId, source: 'web_form' })],
  );
  const tk = await adminPool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
    [tenantId, agentId],
  );
  const tokens = tk.rows.map((x) => x.fcm_token);
  if (tokens.length) {
    const r = await sendToTokens({
      tokens,
      title,
      body,
      data: { type: 'lead.assigned', customer_id: customerId, deep_link: deepLink },
    });
    if (r && r.dead && r.dead.length) {
      await adminPool.query(`UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`, [r.dead]);
    }
  }
}

// ============================ ADMIN ROUTER ============================
const createSchema = z
  .object({
    name: z.string().trim().min(1).max(120).optional(),
    redirect_url: z.string().trim().url().max(500).optional(),
    allowed_origins: z.array(z.string().trim().max(200)).max(20).optional(),
  })
  .strict();

const adminRouter = express.Router();

adminRouter.get('/', authRequired, requireRole('super_admin', 'admin'), async (req, res, next) => {
  try {
    if (!(await tableReady())) return res.json({ forms: [], not_migrated: true });
    const { rows } = await adminPool.query(
      `SELECT id, public_key, name, settings, allowed_origins, is_active, submission_count, created_at, updated_at
         FROM anvatrix.lead_forms WHERE tenant_id = $1 ORDER BY created_at DESC`,
      [req.auth.tenantId],
    );
    return res.json({ forms: rows.map((r) => shapeForm(r, { withSnippet: true })) });
  } catch (e) {
    return next(e);
  }
});

adminRouter.post('/', authRequired, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    const settings = {};
    if (parsed.data.redirect_url) {
      const safe = safeRedirect(parsed.data.redirect_url);
      if (safe) settings.redirect_url = safe;
    }
    const { rows } = await adminPool.query(
      `INSERT INTO anvatrix.lead_forms (tenant_id, public_key, name, settings, allowed_origins, created_by)
       VALUES ($1, $2, $3, $4::jsonb, $5, $6)
       RETURNING id, public_key, name, settings, allowed_origins, is_active, submission_count, created_at, updated_at`,
      [
        req.auth.tenantId,
        genPublicKey(),
        parsed.data.name || 'Website form',
        JSON.stringify(settings),
        parsed.data.allowed_origins || [],
        req.auth.userId,
      ],
    );
    return res.status(201).json({ form: shapeForm(rows[0], { withSnippet: true }) });
  } catch (e) {
    return next(e);
  }
});

// PATCH accepts scalar columns (is_active/name/allowed_origins) AND the settings customization
// (redirect_url/success_message/consent_label/colors/fields). Settings are MERGED onto the stored
// row then normalized (sanitizes colors/redirect/labels + enforces phone-or-email + consent invariants).
const fieldPatchSchema = z.object({
  key: z.enum(['name', 'email', 'phone', 'city', 'message']),
  enabled: z.boolean().optional(),
  required: z.boolean().optional(),
  label: z.string().trim().max(60).optional(),
});
const patchSchema = z
  .object({
    is_active: z.boolean().optional(),
    name: z.string().trim().min(1).max(120).optional(),
    allowed_origins: z.array(z.string().trim().max(200)).max(20).optional(),
    redirect_url: z.string().trim().max(500).optional(),
    success_message: z.string().trim().max(300).optional(),
    consent_label: z.string().trim().max(120).optional(),
    colors: z
      .object({
        primary: z.string().trim().max(9).optional(),
        text: z.string().trim().max(9).optional(),
        bg: z.string().trim().max(9).optional(),
        buttonText: z.string().trim().max(9).optional(),
      })
      .optional(),
    fields: z.array(fieldPatchSchema).max(10).optional(),
  })
  .strict();

adminRouter.patch('/:id', authRequired, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const id = String(req.params.id || '');
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const b = parsed.data;
  try {
    if (!(await tableReady())) return res.status(503).json({ error: 'not_migrated' });
    // Load current settings (tenant-scoped) so a settings PATCH MERGES rather than clobbers + 404s clean.
    const cur = await adminPool.query(
      `SELECT settings FROM anvatrix.lead_forms WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, id],
    );
    if (!cur.rows[0]) return res.status(404).json({ error: 'not_found' });

    const params = [req.auth.tenantId, id];
    const sets = [];
    if (typeof b.is_active === 'boolean') { params.push(b.is_active); sets.push(`is_active = $${params.length}`); }
    if (b.name) { params.push(b.name); sets.push(`name = $${params.length}`); }
    if (b.allowed_origins) { params.push(b.allowed_origins); sets.push(`allowed_origins = $${params.length}`); }

    const touchesSettings =
      b.redirect_url !== undefined || b.success_message !== undefined ||
      b.consent_label !== undefined || b.colors !== undefined || b.fields !== undefined;
    if (touchesSettings) {
      const merged = { ...(cur.rows[0].settings || {}) };
      if (b.redirect_url !== undefined) merged.redirect_url = b.redirect_url;
      if (b.success_message !== undefined) merged.success_message = b.success_message;
      if (b.consent_label !== undefined) merged.consent_label = b.consent_label;
      if (b.colors !== undefined) merged.colors = { ...(merged.colors || {}), ...b.colors };
      if (b.fields !== undefined) merged.fields = b.fields;
      params.push(JSON.stringify(normalizeSettings(merged)));
      sets.push(`settings = $${params.length}::jsonb`);
    }

    if (!sets.length) return res.status(400).json({ error: 'nothing_to_update' });
    const { rows } = await adminPool.query(
      `UPDATE anvatrix.lead_forms SET ${sets.join(', ')}, updated_at = now()
        WHERE tenant_id = $1 AND id = $2
        RETURNING id, public_key, name, settings, allowed_origins, is_active, submission_count, created_at, updated_at`,
      params,
    );
    return res.json({ form: shapeForm(rows[0], { withSnippet: true }) });
  } catch (e) {
    return next(e);
  }
});

module.exports = { adminRouter, publicRouter };
module.exports.embedSnippet = embedSnippet; // exported for unit tests
module.exports.normalizeSettings = normalizeSettings; // exported for unit tests
