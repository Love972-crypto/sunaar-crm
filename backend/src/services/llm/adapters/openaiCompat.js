'use strict';
// OpenAI-compatible chat completions: OpenAI, OpenRouter, Groq, xAI, LM Studio, vLLM, llama.cpp,
// Ollama's /v1. Differences are handled per provider below (header names, max-token field name,
// temperature support on reasoning models, live pricing fields, key-validation endpoint).
const { priceFor, cacheMinTokens, estimateTokens } = require('../pricing');

const REASONING_NO_TEMPERATURE = /^(gpt-5|o[1-9]|grok-4\.6|grok-4\.5)/;
const NON_CHAT = /embedding|whisper|tts|dall-e|image|realtime|moderation|transcribe|audio|babbage|davinci|sora|orpheus|prompt-guard|safeguard|compound|rerank|vision-only/i;

function headers(c) {
  const h = { ...c.extraHeaders };
  if (c.apiKey) h.authorization = `Bearer ${c.apiKey}`;
  if (c.provider === 'openrouter') {
    h['http-referer'] = 'https://anvatrix.org';
    h['x-title'] = 'Anvatrix AI CRM';
  }
  return h;
}

function providerError(res, c, LlmError) {
  const body = res.json || {};
  // OpenAI-style {error:{message,type,code}}; xAI may return a flat {code, error}.
  const err = body.error && typeof body.error === 'object' ? body.error : null;
  const message = (err && err.message) || (typeof body.error === 'string' ? body.error : null) || (res.text || '').slice(0, 300) || `HTTP ${res.status}`;
  const type = err && (err.type || err.code);
  // Quota = structured "you have no money" signals only. A plain 429 whose free-text mentions
  // "billing" (OpenAI/Groq rate-limit copy) is a transient rate limit and must be retried.
  const structured = `${err && err.code ? err.code : ''} ${err && err.type ? err.type : ''}`.toLowerCase();
  const quota = res.status === 402
    || /insufficient_quota|billing_not_active|billing_hard_limit_reached|insufficient_credits|spend_limit_exceeded|quota_exceeded/.test(structured)
    || (res.status !== 429 && /insufficient_quota|spend_limit/i.test(message));
  const map = {
    401: { code: 'auth', retryable: false },
    403: { code: 'auth', retryable: false },
    404: { code: 'model_not_found', retryable: false },
    400: { code: 'bad_request', retryable: false },
    413: { code: 'bad_request', retryable: false },
    422: { code: 'bad_request', retryable: false },
    408: { code: 'timeout', retryable: true },
    409: { code: 'provider', retryable: true },
    429: quota ? { code: 'quota', retryable: false } : { code: 'rate_limited', retryable: true },
    498: { code: 'rate_limited', retryable: true },
    500: { code: 'provider', retryable: true },
    502: { code: 'provider', retryable: true },
    503: { code: 'provider', retryable: true },
    504: { code: 'provider', retryable: true },
    524: { code: 'provider', retryable: true },
    529: { code: 'provider', retryable: true },
  };
  const m = map[res.status] || { code: quota ? 'quota' : 'provider', retryable: res.status >= 500 };
  const e = new LlmError(`${c.provider} responded ${res.status}: ${message}`, { code: m.code, status: res.status, retryable: m.retryable, detail: message });
  const ra = res.headers && res.headers['retry-after'];
  if (ra && Number.isFinite(Number(ra))) e.retryAfterMs = Math.min(15000, Number(ra) * 1000);
  return e;
}

// GPT-5.6+ matches only at a marked breakpoint (no longest-prefix fallback), so an explicit one at
// the end of the stable block is what actually earns the 0.1x read.
const OPENAI_EXPLICIT_CACHE = /^gpt-([5-9]\.[6-9]|[6-9])/;

const REASONING_MODEL = /(^|\/)(gpt-5|o[1-9](-|$)|gpt-oss|deepseek-r1|deepseek-reasoner|qwq|qwen3|grok-4|claude-(opus|sonnet)-5|gemini-3|gemini-2\.5)|reason|think/i;
const REASONING_HEADROOM = 1024;

function maxTokenField(c) {
  return c.provider === 'openai' || c.provider === 'groq' || c.provider === 'xai' ? 'max_completion_tokens' : 'max_tokens';
}

async function chat(c, req, request, LlmError) {
  // Hidden reasoning tokens share the output budget on reasoning models: give them headroom so the
  // admin's max_output_tokens still yields a visible reply.
  const reasoning = REASONING_MODEL.test(c.model);
  // The cacheable prefix comes first and the per-message part after it, so every provider's
  // automatic caching (and our explicit breakpoint) sees a byte-stable prefix.
  const stable = String(req.system || '');
  const volatilePart = String(req.systemVolatile || '');
  const systemText = [stable, volatilePart].filter(Boolean).join('\n\n');
  const body = {
    model: c.model,
    messages: [
      ...(systemText ? [{ role: 'system', content: systemText }] : []),
      ...req.messages.map((m) => ({ role: m.role === 'assistant' ? 'assistant' : 'user', content: m.content })),
    ],
    [maxTokenField(c)]: reasoning ? Number(req.maxTokens || 400) + REASONING_HEADROOM : req.maxTokens,
    stream: false,
  };
  const cacheable = req.cache === true && !!stable
    && estimateTokens(stable) >= cacheMinTokens(c.provider, c.model);
  if (c.provider === 'openai') {
    // Routing key: same agent → same machine → the warm prefix is actually found.
    if (req.cacheKey || c.tenantRef) body.prompt_cache_key = String(req.cacheKey || c.tenantRef).slice(0, 128);
    // Explicit mode REPLACES the implicit breakpoint, so only switch when the prefix clears the
    // 1,024-token floor with room to spare (our chars/4 estimate is approximate).
    if (cacheable && estimateTokens(stable) >= cacheMinTokens(c.provider, c.model) * 1.3 && OPENAI_EXPLICIT_CACHE.test(c.model)) {
      body.prompt_cache_options = { mode: 'explicit', ttl: '30m' };
      body.messages[0] = {
        role: 'system',
        content: [
          { type: 'text', text: stable, prompt_cache_breakpoint: { mode: 'explicit' } },
          ...(volatilePart ? [{ type: 'text', text: volatilePart }] : []),
        ],
      };
    }
  } else if (c.provider === 'openrouter' && cacheable && /^anthropic\//.test(c.model)) {
    // OpenRouter passes Anthropic cache_control straight through.
    body.messages[0] = {
      role: 'system',
      content: [
        { type: 'text', text: stable, cache_control: { type: 'ephemeral' } },
        ...(volatilePart ? [{ type: 'text', text: volatilePart }] : []),
      ],
    };
  }
  if (req.temperature != null && !REASONING_NO_TEMPERATURE.test(c.model)) body.temperature = req.temperature;
  if (c.provider === 'openai' && /^gpt-5/.test(c.model)) body.reasoning_effort = 'low';
  if (c.provider === 'groq' && /gpt-oss/.test(c.model)) { body.reasoning_effort = 'low'; body.reasoning_format = 'hidden'; }
  if (c.provider === 'xai' && /^grok-4\.3/.test(c.model)) body.reasoning_effort = 'none';
  if (req.jsonMode) body.response_format = { type: 'json_object' };
  if (c.provider === 'openrouter') {
    body.provider = { data_collection: 'deny' };
    body.usage = { include: true }; // returns usage.cost → exact metering for every model
    if (reasoning) body.reasoning = { effort: 'low' };
    if (c.tenantRef) body.user = c.tenantRef;
  }
  const res = await request({ url: `${c.baseUrl}/chat/completions`, method: 'POST', headers: headers(c), body, timeoutMs: c.timeoutMs });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  const choice = (json.choices || [])[0] || {};
  const message = choice.message || {};
  let text = typeof message.content === 'string' ? message.content : Array.isArray(message.content) ? message.content.map((p) => p.text || '').join('') : '';
  if (!text && message.refusal) text = '';
  const usage = json.usage || {};
  return {
    text: text.trim(),
    finishReason: choice.finish_reason || null,
    refusal: message.refusal || null,
    usage: {
      input: Number(usage.prompt_tokens || 0),
      output: Number(usage.completion_tokens || 0),
      cached: Number((usage.prompt_tokens_details && usage.prompt_tokens_details.cached_tokens) || 0),
      cacheWrite: Number((usage.prompt_tokens_details && usage.prompt_tokens_details.cache_write_tokens) || 0),
      costUsd: usage.cost != null && Number.isFinite(Number(usage.cost)) ? Number(usage.cost) : null,
    },
    model: json.model || c.model,
    raw: json,
  };
}

function mapModel(c, m) {
  const id = String(m.id || m.name || '');
  let price = priceFor(c.provider, id);
  if (c.provider === 'openrouter' && m.pricing) {
    const input = Math.round(Number(m.pricing.prompt) * 1e12) / 1e6;
    const output = Math.round(Number(m.pricing.completion) * 1e12) / 1e6;
    if (Number.isFinite(input) && Number.isFinite(output)) price = { input, output, context: m.context_length || null };
  }
  if (c.provider === 'xai' && m.prompt_text_token_price != null) {
    price = {
      input: Math.round(Number(m.prompt_text_token_price) * 100) / 1e6,
      output: Math.round(Number(m.completion_text_token_price) * 100) / 1e6,
      context: m.context_length || null,
    };
  }
  return {
    id,
    name: m.name || m.display_name || id,
    context: m.context_length || m.context_window || (price && price.context) || null,
    maxOutput: (m.top_provider && m.top_provider.max_completion_tokens) || m.max_completion_tokens || null,
    price: price ? { input: price.input, output: price.output } : null,
    shutdownDate: m.shutdown_date || m.expiration_date || null,
    embedding: /embedding/i.test(id),
  };
}

async function listModels(c, request, LlmError) {
  const path = c.provider === 'openrouter' && c.apiKey ? '/models/user' : c.provider === 'xai' ? '/language-models' : '/models';
  let res = await request({ url: `${c.baseUrl}${path}`, method: 'GET', headers: headers(c), timeoutMs: Math.min(c.timeoutMs, 15000) });
  if (res.status === 404 && path !== '/models') {
    res = await request({ url: `${c.baseUrl}/models`, method: 'GET', headers: headers(c), timeoutMs: Math.min(c.timeoutMs, 15000) });
  }
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  const list = Array.isArray(json.data) ? json.data : Array.isArray(json.models) ? json.models : [];
  return list
    .filter((m) => m && (m.id || m.name) && !(m.active === false))
    .map((m) => mapModel(c, m))
    .filter((m) => !NON_CHAT.test(m.id) || m.embedding)
    .sort((a, b) => a.id.localeCompare(b.id));
}

async function validate(c, request, LlmError) {
  if (c.provider === 'openai' && c.apiKey && /^sk-admin-/.test(c.apiKey)) {
    throw new LlmError('Admin keys cannot call chat — create a project API key', { code: 'auth' });
  }
  if (c.provider === 'openrouter' && c.apiKey) {
    const res = await request({ url: `${c.baseUrl}/key`, method: 'GET', headers: headers(c), timeoutMs: 10000 });
    if (res.status >= 400) throw providerError(res, c, LlmError);
    const d = (res.json && res.json.data) || {};
    if (d.is_management_key || d.is_provisioning_key) throw new LlmError('This is a management key — use an inference key', { code: 'auth' });
    const models = await listModels(c, request, LlmError);
    return { detail: d.limit_remaining != null ? `Credit remaining $${Number(d.limit_remaining).toFixed(2)}` : 'Key accepted', models };
  }
  if (c.provider === 'xai' && c.apiKey) {
    const res = await request({ url: `${c.baseUrl}/api-key`, method: 'GET', headers: headers(c), timeoutMs: 10000 });
    if (res.status >= 400) throw providerError(res, c, LlmError);
    const d = res.json || {};
    if (d.api_key_blocked || d.api_key_disabled || d.team_blocked) throw new LlmError('This xAI key is blocked or disabled', { code: 'auth' });
  }
  const models = await listModels(c, request, LlmError);
  if (c.model && models.length && !models.some((m) => m.id === c.model)) {
    return { detail: `Key accepted, but model "${c.model}" is not in the key's model list`, models, modelKnown: false };
  }
  return { detail: 'Key accepted', models, modelKnown: true };
}

async function embed(c, texts, request, LlmError) {
  const model = c.embeddingModel || (c.provider === 'openrouter' ? 'openai/text-embedding-3-small' : 'text-embedding-3-small');
  const res = await request({
    url: `${c.baseUrl}/embeddings`, method: 'POST', headers: headers(c), timeoutMs: c.timeoutMs,
    body: { model, input: texts, encoding_format: 'float' },
  });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  const data = Array.isArray(json.data) ? json.data.slice().sort((a, b) => a.index - b.index) : [];
  const vectors = data.map((d) => d.embedding);
  return { vectors, dimensions: vectors[0] ? vectors[0].length : 0, model, usage: { input: Number((json.usage && json.usage.prompt_tokens) || 0), output: 0 } };
}

module.exports = { chat, listModels, validate, embed };
