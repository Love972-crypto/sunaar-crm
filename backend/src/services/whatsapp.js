'use strict';
// ============================================================================
// WhatsApp webhook helpers — §7.6, Phase 2 Day 71/80. Shared inbound webhook foundation.
//
// 360Dialog forwards, and Meta Cloud API emits, the WhatsApp Cloud API webhook shape:
//   { object, entry: [ { changes: [ { value: { messages:[...], statuses:[...], contacts:[...] } } ] } ] }
// We verify the provider signature over the RAW body, then log inbound messages to
// customer_communications.
// ============================================================================
const crypto = require('crypto');
const { adminPool } = require('../db');
const { config } = require('../config');
const { decrypt } = require('./encrypt');

const REG = "SELECT to_regclass('anvatrix.tenant_comms_config') AS t";

// Once the table exists it never un-exists, so memoize the `true` result process-wide — this
// removes one adminPool round-trip per getTenantCommsConfig in steady state. (Pre-migration the
// memo stays false and we re-probe each call; that's the rare dev/owner state.)
let _tableReadyMemo = false;
const _pendingEmbeddedSignupVerifiers = new Map();
// to_regclass guard so callers are a clean no-op before migrate-comms-tables.sql has run.
async function tableReady(queryable) {
  if (_tableReadyMemo) return true;
  const { rows } = await queryable.query(REG);
  if (rows[0].t) _tableReadyMemo = true;
  return !!rows[0].t;
}

// Day 79 (DoS hardening): the PUBLIC inbound webhook calls getTenantCommsConfig BEFORE it can
// verify the HMAC, so an attacker who guesses a tenant UUID could drive an adminPool query
// (PG_ADMIN_POOL_MAX=5) + AES decryptions per request. Cache the RAW (still-encrypted) config row
// briefly, keyed by tenantId, so a flood against one tenant costs one query per TTL window instead
// of one per request. Secrets are decrypted per-call from the cached row, and the webhook path
// (getTenantWebhookSecret) decrypts ONLY the webhook secret — never the 360Dialog/AiSensy API keys
// on the unauthenticated path. Disabled under the test suite so a test that mutates config still
// reads through immediately (the DoS is a production-load concern; the T1 load test drives a real
// server process where the cache is live). Invalidate on every config write.
const CONFIG_TTL_MS = 60 * 1000;
const CONFIG_CACHE_MAX = 10000; // bound memory so a random-UUID flood can't grow the map unboundedly
const _cfgCache = new Map(); // tenantId -> { row, exp } ; row may be null ("no config / pre-migration")

function invalidateTenantCommsConfig(tenantId) {
  _cfgCache.delete(tenantId);
}

// Fetch the RAW config row for a tenant via the short TTL cache (adminPool). Returns the row or
// null. Internal — callers decrypt only the fields they need.
async function _getConfigRow(tenantId) {
  if (!config.isTest) {
    const hit = _cfgCache.get(tenantId);
    if (hit && hit.exp > Date.now()) return hit.row;
  }
  let row = null;
  if (await tableReady(adminPool)) {
    // SELECT * (not an explicit column list) so this stays resilient if wa_aisensy_api_key_enc
    // (added by migrate-bsp-failover.sql, Day 72) isn't on the DB yet — an absent column reads as
    // undefined rather than erroring the whole query (which would break the inbound webhook).
    const { rows } = await adminPool.query(
      'SELECT * FROM anvatrix.tenant_comms_config WHERE tenant_id = $1',
      [tenantId],
    );
    row = rows.length ? rows[0] : null;
  }
  if (!config.isTest) {
    if (_cfgCache.size >= CONFIG_CACHE_MAX) _cfgCache.clear(); // simple bound: dump on overflow
    _cfgCache.set(tenantId, { row, exp: Date.now() + CONFIG_TTL_MS });
  }
  return row;
}

// Verify the D360-Signature header: HMAC-SHA256(rawBody, tenant webhook secret), hex.
// Timing-safe; tolerates an optional "sha256=" prefix. False on any missing/mismatched input.
function verifyD360Signature(rawBody, signature, secret) {
  if (!rawBody || !signature || !secret) return false;
  const sig = String(signature).trim().replace(/^sha256=/i, '');
  const expected = crypto.createHmac('sha256', secret).update(rawBody).digest('hex');
  const a = Buffer.from(sig);
  const b = Buffer.from(expected);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

// Meta Cloud API webhooks use X-Hub-Signature-256: sha256=<hex hmac> over the raw body.
// The secret is the Meta App Secret, not the webhook verify token.
function verifyMetaSignature(rawBody, signature, appSecret) {
  if (!rawBody || !signature || !appSecret) return false;
  const sig = String(signature).trim().replace(/^sha256=/i, '');
  const expected = crypto.createHmac('sha256', appSecret).update(rawBody).digest('hex');
  const a = Buffer.from(sig);
  const b = Buffer.from(expected);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

// Meta challenges an override callback before the final credential row can be committed.
// Keep only the short-lived verifier in memory during that one Graph request so GET webhook
// verification succeeds without exposing a false "ready" row to the CRM. Production is a
// single PM2 fork by contract (ecosystem.config.js); multiple concurrent attempts are kept as
// independent tokens so one admin cannot invalidate another admin's in-flight challenge.
function registerPendingEmbeddedSignupVerifier(tenantId, token, ttlMs = 30000) {
  if (!tenantId || !token) return;
  const tokens = _pendingEmbeddedSignupVerifiers.get(tenantId) || new Map();
  tokens.set(token, Date.now() + ttlMs);
  _pendingEmbeddedSignupVerifiers.set(tenantId, tokens);
}

function pendingEmbeddedSignupVerifierMatches(tenantId, candidate) {
  if (!tenantId || !candidate) return false;
  const tokens = _pendingEmbeddedSignupVerifiers.get(tenantId);
  if (!tokens) return false;
  const now = Date.now();
  for (const [token, expiresAt] of tokens) {
    if (expiresAt <= now) tokens.delete(token);
  }
  if (tokens.size === 0) _pendingEmbeddedSignupVerifiers.delete(tenantId);
  return (tokens.get(candidate) || 0) > now;
}

function clearPendingEmbeddedSignupVerifier(tenantId, token) {
  const tokens = _pendingEmbeddedSignupVerifiers.get(tenantId);
  if (!tokens) return;
  tokens.delete(token);
  if (tokens.size === 0) _pendingEmbeddedSignupVerifiers.delete(tenantId);
}

// Fetch + DECRYPT a tenant's comms config via adminPool (the public webhook has no RLS context
// yet). Returns { apiKey, webhookSecret, aisensyApiKey, activeBsp } with secrets decrypted, or
// null when the table is absent (pre-migration) or the tenant has no config row. Used by the
// AUTHENTICATED send path — decrypts every secret.
async function getTenantCommsConfig(tenantId) {
  const r = await _getConfigRow(tenantId);
  if (!r) return null;
  return {
    apiKey: r.wa_360dialog_api_key_enc ? decrypt(r.wa_360dialog_api_key_enc) : null,
    webhookSecret: r.wa_360dialog_webhook_secret_enc ? decrypt(r.wa_360dialog_webhook_secret_enc) : null,
    aisensyApiKey: r.wa_aisensy_api_key_enc ? decrypt(r.wa_aisensy_api_key_enc) : null,
    // Meta Cloud API (direct) creds — added by migrate-wa-cloud-api-creds.sql. The IDs are not
    // secret (stored in clear); only the access token is encrypted. Columns read as undefined
    // pre-migration (SELECT *), so the `? :` guards keep this null-safe before the migration runs.
    cloudAccessToken: r.wa_cloud_access_token_enc ? decrypt(r.wa_cloud_access_token_enc) : null,
    cloudPhoneNumberId: r.wa_cloud_phone_number_id || null,
    cloudWabaId: r.wa_cloud_waba_id || null,
    cloudWebhookVerifyToken: r.wa_cloud_webhook_verify_token_enc ? decrypt(r.wa_cloud_webhook_verify_token_enc) : null,
    cloudAppSecret: r.wa_cloud_app_secret_enc ? decrypt(r.wa_cloud_app_secret_enc) : null,
    activeBsp: r.wa_active_bsp,
  };
}

// Day 79: the inbound webhook needs ONLY the webhook secret to verify the HMAC, so decrypting the
// 360Dialog/AiSensy API keys on that UNAUTHENTICATED path is needless CPU an attacker could
// amplify. Returns just the decrypted webhook secret (or null). Shares the TTL cache above.
async function getTenantWebhookSecret(tenantId) {
  const r = await _getConfigRow(tenantId);
  return r && r.wa_360dialog_webhook_secret_enc ? decrypt(r.wa_360dialog_webhook_secret_enc) : null;
}

// Public Meta webhook routes need only the verify token and app secret; never decrypt the
// System User access token on that unauthenticated path.
async function getTenantCloudWebhookConfig(tenantId) {
  const r = await _getConfigRow(tenantId);
  if (!r) return null;
  return {
    verifyToken: r.wa_cloud_webhook_verify_token_enc ? decrypt(r.wa_cloud_webhook_verify_token_enc) : null,
    appSecret: r.wa_cloud_app_secret_enc ? decrypt(r.wa_cloud_app_secret_enc) : null,
    // Not secret: which WhatsApp account and number this tenant's webhook speaks for.
    wabaId: r.wa_cloud_waba_id || null,
    phoneNumberId: r.wa_cloud_phone_number_id || null,
  };
}

// The human-readable text of an inbound message of any type (null when there is none).
function readableInboundText(m) {
  if (!m || typeof m !== 'object') return null;
  switch (m.type) {
    case 'text': return m.text && typeof m.text.body === 'string' ? m.text.body : null;
    case 'button': return m.button && (m.button.text || m.button.payload) ? String(m.button.text || m.button.payload) : null;
    case 'interactive': {
      const i = m.interactive || {};
      const pick = i.button_reply || i.list_reply || i.nfm_reply || null;
      return pick ? String(pick.title || pick.description || pick.id || '') || null : null;
    }
    case 'image': case 'video': case 'document': case 'audio': case 'sticker': {
      const media = m[m.type] || {};
      return media.caption ? String(media.caption) : null;
    }
    case 'location': {
      const l = m.location || {};
      const parts = [l.name, l.address, (l.latitude != null && l.longitude != null) ? `${l.latitude},${l.longitude}` : null].filter(Boolean);
      return parts.length ? `Shared location: ${parts.join(' · ')}` : null;
    }
    case 'contacts': return 'Shared a contact card';
    case 'reaction': return m.reaction && m.reaction.emoji ? `Reacted ${m.reaction.emoji}` : null;
    default: return null;
  }
}

// Parse a 360Dialog / WhatsApp Cloud API inbound payload → a flat list of inbound MESSAGES.
// Status-only payloads (delivery/read receipts) yield [] (handled in Day 76). Never throws.
function parseInbound(payload) {
  const out = [];
  if (!payload || typeof payload !== 'object') return out;
  const entries = Array.isArray(payload.entry) ? payload.entry : [];
  for (const entry of entries) {
    const changes = entry && Array.isArray(entry.changes) ? entry.changes : [];
    for (const ch of changes) {
      const value = ch && ch.value;
      const messages = value && Array.isArray(value.messages) ? value.messages : [];
      const contacts = value && Array.isArray(value.contacts) ? value.contacts : [];
      for (const m of messages) {
        // The sender's WhatsApp display name (contacts[].profile.name, keyed by wa_id === from) —
        // used to name an auto-created lead (Day 75). Absent on some payloads → null.
        const contact = contacts.find((c) => c && c.wa_id === m.from);
        out.push({
          messageId: m.id || null,
          from: m.from || null, // sender's WA number, digits only (no '+')
          type: m.type || 'unknown',
          text: m.type === 'text' && m.text ? m.text.body : null,
          // 22-Aug-2026 (AI agents): what the customer actually said for non-text types — a tapped
          // button / list row title, a media caption, a shared location — so an agent can answer.
          readableText: readableInboundText(m),
          timestamp: m.timestamp || null,
          profileName: (contact && contact.profile && contact.profile.name) || null,
        });
      }
    }
  }
  return out;
}

// Parse 360Dialog/Meta TEMPLATE webhook events. Separate from parseInbound (which keys on
// value.messages) — template events carry no messages, only a `field` discriminator:
//   • message_template_status_update  → APPROVED/REJECTED/PAUSED/DISABLED (+ a rejection reason)
//   • message_template_quality_update → a new quality score (GREEN/YELLOW/RED)
//   • template_category_update        → Meta recategorised the template (e.g. UTILITY→MARKETING)
// Returns a normalized list (kind: 'status' | 'quality' | 'category'). Empty for non-template payloads. Never throws.
function parseTemplateStatusEvents(payload) {
  const out = [];
  if (!payload || typeof payload !== 'object') return out;
  const entries = Array.isArray(payload.entry) ? payload.entry : [];
  for (const entry of entries) {
    const changes = entry && Array.isArray(entry.changes) ? entry.changes : [];
    for (const ch of changes) {
      const v = (ch && ch.value) || {};
      if (ch && ch.field === 'message_template_status_update') {
        out.push({
          kind: 'status',
          name: v.message_template_name || null,
          language: v.message_template_language || null,
          event: v.event || null,
          reason: v.reason || null,
          metaTemplateId: v.message_template_id != null ? String(v.message_template_id) : null,
        });
      } else if (ch && ch.field === 'message_template_quality_update') {
        out.push({
          kind: 'quality',
          name: v.message_template_name || null,
          language: v.message_template_language || null,
          qualityScore: v.new_quality_score || null,
        });
      } else if (ch && (ch.field === 'template_category_update' || ch.field === 'message_template_category_update')) {
        out.push({
          kind: 'category',
          name: v.message_template_name || v.template_name || null,
          language: v.message_template_language || v.template_language || v.language || null,
          category: v.correct_category || v.new_category || v.category || v.message_template_category || null,
          previousCategory: v.previous_category || v.old_category || null,
          metaTemplateId: v.message_template_id != null ? String(v.message_template_id) : null,
        });
      }
    }
  }
  return out;
}

// Parse 360Dialog / WhatsApp Cloud API DELIVERY/READ RECEIPTS → a flat list of status updates.
// value.statuses[] = [{ id: wamid, status: 'sent'|'delivered'|'read'|'failed', timestamp, errors? }].
// Keys on value.statuses (NOT value.messages — that's parseInbound). Entries with no `id` are
// dropped (we UPDATE the logged outbound row by external_id = wamid). Never throws (mirrors
// parseInbound's contract so a garbage/mixed payload can't 500 the shared webhook). [Day 76]
function parseStatuses(payload) {
  const out = [];
  if (!payload || typeof payload !== 'object') return out;
  const entries = Array.isArray(payload.entry) ? payload.entry : [];
  for (const entry of entries) {
    const changes = entry && Array.isArray(entry.changes) ? entry.changes : [];
    for (const ch of changes) {
      const value = ch && ch.value;
      const statuses = value && Array.isArray(value.statuses) ? value.statuses : [];
      const phoneNumberId = value && value.metadata && value.metadata.phone_number_id
        ? String(value.metadata.phone_number_id) : null;
      for (const s of statuses) {
        if (!s || !s.id) continue; // no wamid → nothing to match the UPDATE on
        out.push({
          messageId: s.id,
          status: s.status || null,
          timestamp: s.timestamp || null,
          errors: Array.isArray(s.errors) && s.errors.length ? s.errors : null,
          phoneNumberId, // the business number the receipt is about
        });
      }
    }
  }
  return out;
}

// Seed a NULL-keys config row for a new tenant (so configuring WhatsApp later is an UPDATE).
// to_regclass-guarded → no-op until the migration has run. Called inside provisionTenant's txn.
async function seedCommsConfig(client, tenantId) {
  if (!(await tableReady(client))) return;
  // Day 92: Meta Cloud API is the only provider — seed new tenants on cloud_api (was the
  // legacy '360dialog' column default) so a never-connected tenant is never on a dead BSP.
  await client.query(
    "INSERT INTO anvatrix.tenant_comms_config (tenant_id, wa_active_bsp) VALUES ($1, 'cloud_api') ON CONFLICT (tenant_id) DO NOTHING",
    [tenantId],
  );
  invalidateTenantCommsConfig(tenantId); // a pre-provision probe may have cached a null row
}

module.exports = {
  verifyD360Signature,
  verifyMetaSignature,
  registerPendingEmbeddedSignupVerifier,
  pendingEmbeddedSignupVerifierMatches,
  clearPendingEmbeddedSignupVerifier,
  getTenantCommsConfig,
  getTenantWebhookSecret,
  getTenantCloudWebhookConfig,
  invalidateTenantCommsConfig,
  parseInbound,
  parseTemplateStatusEvents,
  parseStatuses,
  seedCommsConfig,
  tableReady,
};
