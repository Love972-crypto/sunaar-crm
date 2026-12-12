'use strict';
// Anthropic Messages API. system is a top-level field, turns must alternate and end with a user
// turn, max_tokens is REQUIRED, and Claude 4.7+ rejects any non-default temperature.
const { priceFor, cacheMinTokens, estimateTokens } = require('../pricing');

const VERSION = '2023-06-01';
const TEMPERATURE_OK = /^claude-(haiku-4-5|sonnet-4-6|sonnet-4-5|opus-4-6|opus-4-5)/;

function headers(c) {
  return { ...c.extraHeaders, 'x-api-key': c.apiKey || '', 'anthropic-version': VERSION };
}

function providerError(res, c, LlmError) {
  const body = res.json || {};
  const err = body.error && typeof body.error === 'object' ? body.error : {};
  const message = err.message || (res.text || '').slice(0, 300) || `HTTP ${res.status}`;
  const spendCap = err.details && err.details.error_code === 'enforced_spend_limit_reached';
  const map = {
    400: { code: 'bad_request', retryable: false },
    401: { code: 'auth', retryable: false },
    402: { code: 'quota', retryable: false },
    403: { code: 'auth', retryable: false },
    404: { code: 'model_not_found', retryable: false },
    413: { code: 'bad_request', retryable: false },
    429: spendCap ? { code: 'quota', retryable: false } : { code: 'rate_limited', retryable: true },
    500: { code: 'provider', retryable: true },
    504: { code: 'provider', retryable: true },
    529: { code: 'provider', retryable: true },
  };
  const m = map[res.status] || { code: 'provider', retryable: res.status >= 500 };
  const e = new LlmError(`anthropic responded ${res.status}: ${message}`, { code: m.code, status: res.status, retryable: m.retryable, detail: message });
  const ra = res.headers && res.headers['retry-after'];
  if (ra && Number.isFinite(Number(ra))) e.retryAfterMs = Math.min(15000, Number(ra) * 1000);
  return e;
}

// Merge consecutive same-role turns and guarantee the thread ends with a user turn.
function normalizeTurns(messages) {
  const out = [];
  for (const m of messages) {
    const role = m.role === 'assistant' ? 'assistant' : 'user';
    const last = out[out.length - 1];
    if (last && last.role === role) last.content += `\n${m.content}`;
    else out.push({ role, content: m.content });
  }
  if (!out.length || out[out.length - 1].role !== 'user') out.push({ role: 'user', content: '(continue)' });
  if (out[0].role !== 'user') out.unshift({ role: 'user', content: '(conversation start)' });
  return out;
}

async function chat(c, req, request, LlmError) {
  const body = {
    model: c.model,
    // Claude 5 models may think before answering; keep headroom above the visible-reply budget.
    max_tokens: Math.max(req.maxTokens || 400, 256) + (/claude-(opus|sonnet|haiku)-5/.test(c.model) ? 1024 : 0),
    messages: normalizeTurns(req.messages),
  };
  // system = [stable prefix][per-message suffix]. The breakpoint on the stable block makes it a
  // 0.1x cache read on the next call; a write costs 1.25x, so we only mark it while the agent is
  // warm (req.cache) and the prefix is long enough for this model to cache at all.
  const stable = String(req.system || '');
  const volatilePart = String(req.systemVolatile || '');
  if (stable || volatilePart) {
    const cacheable = req.cache === true && !!stable
      && estimateTokens(stable) >= cacheMinTokens('anthropic', c.model);
    body.system = cacheable
      ? [
        { type: 'text', text: stable, cache_control: { type: 'ephemeral' } },
        ...(volatilePart ? [{ type: 'text', text: volatilePart }] : []),
      ]
      : [stable, volatilePart].filter(Boolean).join('\n\n');
  }
  if (req.temperature != null && TEMPERATURE_OK.test(c.model)) body.temperature = req.temperature;
  const res = await request({ url: `${c.baseUrl}/v1/messages`, method: 'POST', headers: headers(c), body, timeoutMs: c.timeoutMs });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  const text = (json.content || []).filter((b) => b.type === 'text').map((b) => b.text).join('').trim();
  const usage = json.usage || {};
  return {
    text,
    finishReason: json.stop_reason || null,
    refusal: json.stop_reason === 'refusal' ? 'refusal' : null,
    usage: {
      // input_tokens EXCLUDES cache reads/writes on this API — sum them for the true input total.
      input: Number(usage.input_tokens || 0) + Number(usage.cache_creation_input_tokens || 0) + Number(usage.cache_read_input_tokens || 0),
      output: Number(usage.output_tokens || 0),
      cached: Number(usage.cache_read_input_tokens || 0),
      cacheWrite: Number(usage.cache_creation_input_tokens || 0),
      costUsd: null,
    },
    model: json.model || c.model,
    raw: json,
  };
}

async function listModels(c, request, LlmError) {
  const out = [];
  let after = null;
  for (let page = 0; page < 5; page += 1) {
    const url = `${c.baseUrl}/v1/models?limit=100${after ? `&after_id=${encodeURIComponent(after)}` : ''}`;
    const res = await request({ url, method: 'GET', headers: headers(c), timeoutMs: 10000 });
    if (res.status >= 400) throw providerError(res, c, LlmError);
    const json = res.json || {};
    for (const m of json.data || []) {
      const price = priceFor('anthropic', m.id);
      out.push({
        id: m.id,
        name: m.display_name || m.id,
        context: m.max_input_tokens || (price && price.context) || null,
        maxOutput: m.max_tokens || null,
        price: price ? { input: price.input, output: price.output } : null,
        shutdownDate: null,
        embedding: false,
      });
    }
    if (!json.has_more || !json.last_id) break;
    after = json.last_id;
  }
  return out.filter((m) => !/claude-3|claude-sonnet-4$|claude-opus-4$|claude-opus-4-1$/.test(m.id)).sort((a, b) => a.id.localeCompare(b.id));
}

async function validate(c, request, LlmError) {
  if (!c.apiKey) throw new LlmError('Anthropic needs an API key', { code: 'auth' });
  const models = await listModels(c, request, LlmError);
  const known = !c.model || models.some((m) => m.id === c.model);
  return { detail: known ? 'Key accepted' : `Key accepted, but model "${c.model}" was not listed for this key`, models, modelKnown: known };
}

module.exports = { chat, listModels, validate };
