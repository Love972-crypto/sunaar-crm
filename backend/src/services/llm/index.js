'use strict';
// ============================================================================
// LLM provider layer (owner ask 22-Aug-2026). One canonical contract over every provider a tenant
// can bring their own key for:
//   chat(cfg, { system, messages, maxTokens, temperature, jsonMode })  → { text, usage, finishReason, raw }
//   listModels(cfg)                                                     → [{ id, name, context, price }]
//   validate(cfg)                                                       → { ok, detail, models? }
//   embed(cfg, texts)                                                   → { vectors, dimensions, usage }
// cfg = { provider, model, apiKey, baseUrl, extraHeaders, timeoutMs }
// Adapters: openaiCompat (OpenAI, OpenRouter, Groq, xAI, LM Studio / vLLM / any /v1 server),
// anthropic, gemini, ollama (native API). All built on global fetch + AbortSignal; the transport is
// injectable for tests and refuses the network under NODE_ENV=test unless a fake is installed.
// Errors are LlmError { code, status, retryable, detail } with the API key scrubbed from detail.
// ============================================================================
const { config } = require('../../config');
const { pinnedRequest } = require('../pinnedRequest');
const { redactSecrets } = require('../redactSecrets');
const openaiCompat = require('./adapters/openaiCompat');
const anthropic = require('./adapters/anthropic');
const gemini = require('./adapters/gemini');
const ollama = require('./adapters/ollama');
const { assertSafeBaseUrl } = require('./ssrf');

class LlmError extends Error {
  constructor(message, { code = 'provider', status = null, retryable = false, detail = null } = {}) {
    super(message);
    this.name = 'LlmError';
    this.code = code;
    this.status = status;
    this.retryable = retryable;
    this.detail = detail;
  }
}

// Fixed endpoints for cloud providers (never tenant-editable); custom ones come from the agent row.
const PROVIDERS = {
  openai: { kind: 'openai_compat', baseUrl: 'https://api.openai.com/v1', label: 'OpenAI', keyHint: 'sk-…', embeddings: true },
  openrouter: { kind: 'openai_compat', baseUrl: 'https://openrouter.ai/api/v1', label: 'OpenRouter', keyHint: 'sk-or-…', embeddings: true },
  groq: { kind: 'openai_compat', baseUrl: 'https://api.groq.com/openai/v1', label: 'Groq', keyHint: 'gsk_…', embeddings: false },
  xai: { kind: 'openai_compat', baseUrl: 'https://api.x.ai/v1', label: 'xAI Grok', keyHint: 'xai-…', embeddings: false },
  anthropic: { kind: 'anthropic', baseUrl: 'https://api.anthropic.com', label: 'Anthropic Claude', keyHint: 'sk-ant-…', embeddings: false },
  gemini: { kind: 'gemini', baseUrl: 'https://generativelanguage.googleapis.com/v1beta', label: 'Google Gemini', keyHint: 'AIza…', embeddings: true },
  ollama: { kind: 'ollama', baseUrl: null, label: 'Ollama', keyHint: 'optional', embeddings: true, custom: true },
  // 26-Sep-2026 (owner): no longer offered in the provider picker (hidden from GET /providers).
  // Still a valid provider, so an agent that already uses it keeps working.
  openai_compatible: { kind: 'openai_compat', baseUrl: null, label: 'OpenAI-compatible server', keyHint: 'optional', embeddings: true, custom: true, hidden: true },
};
const ADAPTERS = { openai_compat: openaiCompat, anthropic, gemini, ollama };

// ---- transport -------------------------------------------------------------------------------
let transport = null; // tests install a fake: async ({ url, method, headers, body, timeoutMs }) => { status, headers, json, text }
function _setTransportForTest(fn) { transport = fn; }

async function request({ url, method = 'POST', headers = {}, body, timeoutMs }) {
  if (transport) return transport({ url, method, headers, body, timeoutMs });
  if (config.isTest) {
    throw new LlmError('LLM network access is disabled under NODE_ENV=test', { code: 'network_disabled_in_test' });
  }
  // Audit 26-Aug-2026 (P0-6): node:https with the validated address PINNED, never `fetch`.
  // ssrf.assertSafeBaseUrl screens the host before the call, but fetch would resolve the name a
  // SECOND time at connect — a TTL-0 rebind swaps a private IP into that gap. `pinnedRequest` hands
  // the socket a re-screened address (the same `safeLookup` the webhook dispatcher uses) while TLS
  // keeps the original hostname for SNI and certificate validation. It also never follows redirects,
  // so a 3xx cannot bounce an approved request to an internal host — matching the old
  // `redirect: 'error'`, which surfaces here as a plain non-2xx the adapters already handle.
  let res;
  try {
    res = await pinnedRequest(url, {
      method,
      headers: { 'content-type': 'application/json', ...headers },
      body: body === undefined ? undefined : JSON.stringify(body),
      timeoutMs: timeoutMs || config.ai.llmTimeoutMs,
      maxBytes: MAX_BODY_BYTES,
      allowPrivate: config.ai.allowPrivateHosts === true,
    });
  } catch (e) {
    const code = e && e.code;
    if (code === 'timeout' || code === 'ETIMEDOUT') throw new LlmError('LLM request timed out', { code: 'timeout', retryable: true });
    if (code === 'response_too_large') throw new LlmError('LLM response too large', { code: 'bad_request', retryable: false });
    // A rebind caught at connect time is a refusal, not a transport blip - never retry it.
    if (e && /resolves_to_private_address/.test(String(e.message))) {
      throw new LlmError('LLM endpoint resolved to a private address', { code: 'llm_resolves_to_private_address', retryable: false });
    }
    throw new LlmError(`LLM network error: ${e.message}`, { code: 'network', retryable: true, detail: e.message });
  }
  const text = res.text;
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = null; } }
  return { status: res.status, headers: res.headers, json, text };
}

const MAX_BODY_BYTES = 8 * 1024 * 1024;

// ---- helpers ---------------------------------------------------------------------------------
function resolveConfig(cfg) {
  const spec = PROVIDERS[cfg.provider];
  if (!spec) throw new LlmError(`Unknown provider ${cfg.provider}`, { code: 'bad_request' });
  const baseUrl = spec.custom ? String(cfg.baseUrl || '').replace(/\/+$/, '') : spec.baseUrl;
  if (!baseUrl) throw new LlmError('This provider needs a base URL', { code: 'bad_request' });
  return {
    provider: cfg.provider,
    kind: spec.kind,
    baseUrl,
    custom: !!spec.custom,
    model: cfg.model,
    apiKey: cfg.apiKey ? String(cfg.apiKey).trim() : null,
    extraHeaders: cfg.extraHeaders && typeof cfg.extraHeaders === 'object' ? cfg.extraHeaders : {},
    timeoutMs: cfg.timeoutMs || config.ai.llmTimeoutMs,
    tenantRef: cfg.tenantRef || null,
  };
}

// Every value that must never appear in an error, a last_error column or a response: the key and
// the custom header values (Azure 'api-key', LiteLLM tokens, Cloudflare Access secrets …), with and
// without a "Bearer " prefix.
function secretsOf(c) {
  const out = [];
  const add = (v) => { const s = v == null ? '' : String(v).trim(); if (s.length >= 6) { out.push(s); if (/^bearer\s+/i.test(s)) out.push(s.replace(/^bearer\s+/i, '')); } };
  add(c.apiKey);
  for (const v of Object.values(c.extraHeaders || {})) add(v);
  return out;
}

function scrub(c, e) {
  if (e instanceof LlmError) {
    e.message = redactSecrets(e.message, secretsOf(c));
    if (e.detail) e.detail = redactSecrets(String(e.detail), secretsOf(c));
    return e;
  }
  return new LlmError(redactSecrets(e && e.message ? e.message : 'LLM call failed', secretsOf(c)), { code: 'provider' });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const RETRY_BASE_MS = 400;

// `retryTimeouts` is FALSE for chat: our deadline abort does not stop the provider generating, and
// it still bills. Repeating a whole generation to save a slow minute costs the tenant three times
// over and can still time out. Cheap idempotent calls (listModels / validate / embed) keep it.
async function withRetry(c, fn, { retryTimeouts = true } = {}) {
  const max = c.custom ? 1 : 2;
  let attempt = 0;
  for (;;) {
    try {
      return await fn();
    } catch (e) {
      const err = scrub(c, e);
      if (!err.retryable || attempt >= max) throw err;
      if (!retryTimeouts && err.code === 'timeout') throw err;
      attempt += 1;
      const wait = err.retryAfterMs || Math.min(8000, RETRY_BASE_MS * 2 ** attempt + Math.floor(Math.random() * 200));
      await sleep(transport ? 1 : wait);
    }
  }
}

async function guardCustom(c) {
  if (c.custom) await assertSafeBaseUrl(c.baseUrl);
}

// ---- public API ------------------------------------------------------------------------------
async function chat(cfg, req) {
  const c = resolveConfig(cfg);
  if (!c.model) throw new LlmError('Model is required', { code: 'bad_request' });
  await guardCustom(c);
  const adapter = ADAPTERS[c.kind];
  const started = Date.now();
  const result = await withRetry(c, () => adapter.chat(c, req, request, LlmError), { retryTimeouts: false });
  result.latencyMs = Date.now() - started;
  result.provider = c.provider;
  result.model = result.model || c.model;
  return result;
}

async function listModels(cfg) {
  const c = resolveConfig(cfg);
  await guardCustom(c);
  const adapter = ADAPTERS[c.kind];
  return withRetry(c, () => adapter.listModels(c, request, LlmError));
}

async function validate(cfg) {
  const c = resolveConfig(cfg);
  await guardCustom(c);
  const adapter = ADAPTERS[c.kind];
  try {
    const out = await withRetry(c, () => adapter.validate(c, request, LlmError));
    return { ok: true, ...out };
  } catch (e) {
    const err = scrub(c, e);
    return { ok: false, code: err.code, status: err.status, detail: err.detail || err.message };
  }
}

async function embed(cfg, texts) {
  const c = resolveConfig(cfg);
  await guardCustom(c);
  const adapter = ADAPTERS[c.kind];
  if (!adapter.embed) throw new LlmError('This provider has no embeddings endpoint', { code: 'unsupported' });
  return withRetry(c, () => adapter.embed(c, texts, request, LlmError));
}

function supportsEmbeddings(provider) {
  return !!(PROVIDERS[provider] && PROVIDERS[provider].embeddings);
}

// Redaction list for route-level messages (same rule as secretsOf, for an arbitrary secrets bag).
function secretValues({ apiKey = null, extraHeaders = null } = {}) {
  return secretsOf({ apiKey, extraHeaders: extraHeaders || {} });
}

module.exports = {
  LlmError, PROVIDERS, chat, listModels, validate, embed, supportsEmbeddings, secretValues, _setTransportForTest,
};
