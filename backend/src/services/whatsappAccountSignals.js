'use strict';
// ============================================================================
// Meta's warnings about a tenant's WhatsApp account (26-Sep-2026). A tenant's number was warned,
// then restricted, for spam, and nothing in the CRM noticed. account_update (ACCOUNT_VIOLATION,
// ACCOUNT_RESTRICTION, DISABLED_UPDATE …) now switches the tenant's WhatsApp AI replies off.
//
// Two ways in: the tenant's own webhook (routes/webhooks.js), and the platform app's default callback
// (routes/metaWebhooks.js). Meta never sends account_update to a WABA's override callback URL, so a
// tenant connected through Embedded Signup only gets it on the app-level route.
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');
const aiAgents = require('./aiAgents');
const aiReplyGuards = require('./aiReplyGuards');
const { getTenantCloudWebhookConfig } = require('./whatsapp');

// Apply the signals in `payload` to ONE tenant. An entry for a different WhatsApp Business Account
// than the tenant's is ignored. Throws when a pause-worthy signal could not be applied, so the caller
// answers 5xx and Meta redelivers (the pause is idempotent: it only notifies once).
async function applyMetaAccountSignals(tenantId, payload) {
  let signals = [];
  try {
    signals = aiReplyGuards.metaAccountSignals(payload);
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[wa-account] account signal parse failed');
    return;
  }
  if (!signals.length) return;
  const cfg = await getTenantCloudWebhookConfig(tenantId).catch(() => null);
  const ownWaba = cfg && cfg.wabaId ? String(cfg.wabaId) : null;
  for (const s of signals) {
    if (ownWaba && s.wabaId && s.wabaId !== ownWaba) {
      logger.warn({ tenantId, wabaId: s.wabaId, field: s.field, event: s.event }, '[wa-account] signal for another WhatsApp account - ignored');
      continue;
    }
    logger.warn({ tenantId, field: s.field, event: s.event, detail: s.detail }, '[wa-account] Meta account signal');
    if (!s.pause) continue;
    // eslint-disable-next-line no-await-in-loop
    const res = await aiAgents.pauseWhatsAppReplies(tenantId, { reason: `Meta ${s.field} ${s.event}`, detail: s.detail });
    if (res && res.failed) throw new Error('whatsapp_pause_failed');
  }
}

// App-level delivery: find the tenant(s) by the entry id (the WhatsApp Business Account id).
// Returns how many tenants the payload was applied to.
async function applyWabaAccountSignals(payload) {
  const signals = aiReplyGuards.metaAccountSignals(payload);
  const wabaIds = [...new Set(signals.map((s) => s.wabaId).filter(Boolean))];
  if (!wabaIds.length) return 0;
  let rows = [];
  try {
    ({ rows } = await adminPool.query(
      'SELECT tenant_id, wa_cloud_waba_id FROM anvatrix.tenant_comms_config WHERE wa_cloud_waba_id = ANY($1::text[])',
      [wabaIds],
    ));
  } catch (e) {
    // Before the Cloud API columns exist there is no tenant to find; do not make Meta retry forever.
    if (e.code === '42703' || e.code === '42P01') return 0;
    throw e;
  }
  for (const r of rows) {
    const entry = (payload.entry || []).filter((en) => en && String(en.id) === String(r.wa_cloud_waba_id));
    // eslint-disable-next-line no-await-in-loop
    await applyMetaAccountSignals(r.tenant_id, { object: payload.object, entry });
  }
  if (!rows.length) logger.info({ wabaIds }, '[wa-account] account signal for an unlinked WhatsApp account - dropped');
  return rows.length;
}

module.exports = { applyMetaAccountSignals, applyWabaAccountSignals };
