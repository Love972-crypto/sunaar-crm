'use strict';
// ============================================================================
// WhatsApp send via Meta Cloud API (direct) — §7.6.
//
// 360Dialog + AiSensy were REMOVED (owner decision — docs/WHATSAPP-PROVIDER-DECISION.md,
// 2026-06-18): Meta Cloud API is the ONLY provider. send() POSTs to
// graph.facebook.com/<ver>/<phone_number_id>/messages with the tenant's System User token;
// a failed send surfaces as a BspError straight to the route (logged 'failed' + 502).
// HTTP shape mirrors services/razorpay.js (global fetch + AbortController + typed error).
// ============================================================================
const { config } = require('../config');
const logger = require('../logger');
const { getTenantCommsConfig } = require('./whatsapp');

// "Did this request ever leave the process?" lives in one place now — metaGraph asks the same
// question about Messenger / Instagram sends and the two answers must never differ.
const { PRE_CONNECT_CODES, causeCodes } = require('./netErrors');

class BspError extends Error {
  constructor(message, { provider, status = null, code = null, detail = null, outcomeUnknown = false } = {}) {
    super(message);
    this.name = 'BspError';
    this.provider = provider;
    this.status = status;
    this.code = code;
    this.detail = detail;
    // true → the request may ALREADY have been accepted; a retry would duplicate the message.
    this.outcomeUnknown = outcomeUnknown === true;
  }
}

function providerErrorDetail(json, text) {
  const err = json && typeof json === 'object' ? json.error : null;
  if (err && typeof err === 'object') {
    const parts = [];
    if (err.message) parts.push(String(err.message));
    if (err.error_user_title) parts.push(String(err.error_user_title));
    if (err.error_user_msg) parts.push(String(err.error_user_msg));
    if (err.type) parts.push(`type=${err.type}`);
    if (err.code != null) parts.push(`code=${err.code}`);
    if (err.error_subcode != null) parts.push(`subcode=${err.error_subcode}`);
    return parts.join(' · ') || null;
  }
  if (typeof text === 'string' && text.trim()) return text.trim().slice(0, 500);
  return null;
}

// Generic provider JSON POST with a hard timeout (mirrors razorpay.js rzpFetch).
// Message sending opts into the additional wamid integrity check below; template
// creation has a different successful response shape and uses transport checks only.
async function httpPostJson(provider, url, headers, payload, { requireMessageId = false } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), config.bsp.sendTimeoutMs);
  let res;
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...headers },
      body: JSON.stringify(payload),
      signal: controller.signal,
    });
  } catch (e) {
    // Our own deadline: the request WAS sent, the answer just never came — the classic may-have-been
    // -delivered case, so the flag says so for every caller, not only the ones checking code.
    if (e.name === 'AbortError') throw new BspError(`${provider} timed out`, { provider, code: 'timeout', outcomeUnknown: true });
    // A connect-phase failure (DNS, refused, TLS) provably wrote nothing — that reply must still be
    // retried. A reset/broken pipe mid-flight, or a cause we cannot read, stays ambiguous.
    const codes = causeCodes(e);
    const neverSent = codes.length > 0 && codes.every((c) => PRE_CONNECT_CODES.has(c));
    throw new BspError(`${provider} network error: ${e.message}`, {
      provider, code: 'network', outcomeUnknown: !neverSent,
    });
  } finally {
    clearTimeout(timer);
  }
  let text;
  try {
    text = await res.text();
  } catch (e) {
    // The response headers already arrived: the provider HAS the request and may well have sent the
    // message. Losing the body tells us nothing about that — never let a caller retry it blindly.
    throw new BspError(`${provider} body read error: ${e.message}`, {
      provider, status: res.status, code: 'network', outcomeUnknown: true,
    });
  }
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = null; } }
  if (!res.ok) {
    const detail = providerErrorDetail(json, text);
    throw new BspError(`${provider} responded ${res.status}${detail ? `: ${detail}` : ''}`, {
      provider, status: res.status, code: (json && json.error && json.error.code) || null, detail,
      // 408 / 5xx: the provider may have accepted the message before failing (metaGraph.js:102).
      outcomeUnknown: res.status === 408 || res.status >= 500,
    });
  }
  if (!requireMessageId) {
    return { provider, status: res.status, raw: json, text };
  }
  // Meta Cloud API response: { messages:[{id}] } — the wamid.
  const messageId = (json && ((json.messages && json.messages[0] && json.messages[0].id) || json.messageId)) || null;
  if (!messageId) {
    // A 2xx send with NO wamid is the silent killer of delivery/read tracking: external_id is
    // stored NULL, so the delivery/read receipt UPDATE (webhooks.js applyStatuses, matched by
    // external_id = wamid) can NEVER match → status stays 'sent' forever (no ✓✓, no blue, all
    // counts 0). Log the response SHAPE (keys only — not content) so an unexpected body is
    // diagnosable without a DB dump.
    logger.warn(
      {
        provider,
        status: res.status,
        jsonKeys: json && typeof json === 'object' ? Object.keys(json) : null,
        hasText: !!text,
      },
      '[bsp] send returned NO message id (wamid) — delivery/read receipts will not match (external_id null)',
    );
    throw new BspError(`${provider} response missing message id`, {
      provider,
      status: res.status,
      code: 'missing_message_id',
      detail: 'The provider accepted the request but returned no trackable message identifier.',
    });
  }
  return { provider, messageId, raw: json };
}

async function httpSend(provider, url, headers, payload) {
  return httpPostJson(provider, url, headers, payload, {
    requireMessageId: true,
  });
}

// Send via Meta Cloud API (the only provider). `bsp` is accepted for call-site/back-compat but
// is always treated as cloud_api.
async function sendVia(bsp, cfg, payload) {
  if (!cfg.cloudAccessToken || !cfg.cloudPhoneNumberId) {
    throw new BspError('Cloud API not configured', { provider: 'cloud_api', code: 'unconfigured' });
  }
  const url = `https://graph.facebook.com/${config.bsp.graphApiVersion}/${cfg.cloudPhoneNumberId}/messages`;
  return httpSend('cloud_api', url, { authorization: `Bearer ${cfg.cloudAccessToken}` }, payload);
}

// Send a WhatsApp message for a tenant via Meta Cloud API. Returns { provider, messageId, raw }.
// Throws BspError if the tenant is unconfigured or the send fails.
async function send(tenantId, payload) {
  const cfg = await getTenantCommsConfig(tenantId);
  if (!cfg) throw new BspError('tenant comms not configured', { provider: 'none', code: 'unconfigured' });
  return sendVia('cloud_api', cfg, payload);
}

// ── test seam ─────────────────────────────────────────────────────────────────
// No-op now (the 360Dialog↔AiSensy breaker state it once cleared is gone). Retained so
// existing tests that call bsp._reset() between cases keep working.
function _reset() {}

module.exports = { send, sendVia, httpPostJson, httpSend, BspError, _reset };
