'use strict';
// Ollama native API (self-hosted). No auth by default; a tenant may add bearer / tunnel headers.
// stream:false is mandatory (the default streams), num_ctx is sent explicitly (Ollama's default
// 4096 silently truncates long CRM prompts), and cost is always 0.

function headers(c) {
  const h = { ...c.extraHeaders };
  if (c.apiKey) h.authorization = `Bearer ${c.apiKey}`;
  return h;
}

function providerError(res, c, LlmError) {
  const body = res.json || {};
  const message = (typeof body.error === 'string' ? body.error : body.error && body.error.message) || (res.text || '').slice(0, 300) || `HTTP ${res.status}`;
  const map = {
    400: { code: 'bad_request', retryable: false },
    401: { code: 'auth', retryable: false },
    403: { code: 'auth', retryable: false },
    404: { code: 'model_not_found', retryable: false },
    500: { code: 'provider', retryable: true },
    503: { code: 'provider', retryable: true },
  };
  const m = map[res.status] || { code: 'provider', retryable: res.status >= 500 };
  return new LlmError(`ollama responded ${res.status}: ${message}`, { code: m.code, status: res.status, retryable: m.retryable, detail: message });
}

async function chat(c, req, request, LlmError) {
  const body = {
    model: c.model,
    messages: [
      ...(([req.system, req.systemVolatile].filter((t) => t && String(t).trim()).join('\n\n')) ? [{ role: 'system', content: [req.system, req.systemVolatile].filter((t) => t && String(t).trim()).join('\n\n') }] : []),
      ...req.messages.map((m) => ({ role: m.role === 'assistant' ? 'assistant' : 'user', content: m.content })),
    ],
    stream: false,
    keep_alive: '10m',
    options: { num_predict: req.maxTokens || 400, num_ctx: 8192 },
  };
  if (req.temperature != null) body.options.temperature = req.temperature;
  if (req.jsonMode) body.format = 'json';
  const res = await request({ url: `${c.baseUrl}/api/chat`, method: 'POST', headers: headers(c), body, timeoutMs: Math.max(c.timeoutMs, 120000) });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  return {
    text: ((json.message && json.message.content) || '').trim(),
    finishReason: json.done_reason || null,
    refusal: null,
    usage: { input: Number(json.prompt_eval_count || 0), output: Number(json.eval_count || 0), cached: 0, costUsd: 0 },
    model: json.model || c.model,
    raw: json,
  };
}

async function listModels(c, request, LlmError) {
  const res = await request({ url: `${c.baseUrl}/api/tags`, method: 'GET', headers: headers(c), timeoutMs: 10000 });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const models = ((res.json && res.json.models) || []).map((m) => ({
    id: m.name || m.model,
    name: m.name || m.model,
    context: null,
    maxOutput: null,
    price: { input: 0, output: 0 },
    shutdownDate: null,
    embedding: /embed|bge|minilm|e5/i.test(m.name || ''),
    size: m.size || null,
    family: m.details && m.details.family,
  }));
  return models.sort((a, b) => a.id.localeCompare(b.id));
}

async function validate(c, request, LlmError) {
  const version = await request({ url: `${c.baseUrl}/api/version`, method: 'GET', headers: headers(c), timeoutMs: 10000 });
  if (version.status >= 400) throw providerError(version, c, LlmError);
  const models = await listModels(c, request, LlmError);
  const known = !c.model || models.some((m) => m.id === c.model || m.id === `${c.model}:latest`);
  return {
    detail: known ? `Ollama ${(version.json && version.json.version) || ''} reachable`.trim() : `Ollama reachable, but model "${c.model}" is not pulled (ollama pull ${c.model})`,
    models,
    modelKnown: known,
  };
}

async function embed(c, texts, request, LlmError) {
  const model = c.embeddingModel || 'nomic-embed-text';
  const res = await request({ url: `${c.baseUrl}/api/embed`, method: 'POST', headers: headers(c), body: { model, input: texts, truncate: true, keep_alive: '10m' }, timeoutMs: Math.max(c.timeoutMs, 60000) });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const vectors = (res.json && res.json.embeddings) || [];
  return { vectors, dimensions: vectors[0] ? vectors[0].length : 0, model, usage: { input: Number((res.json && res.json.prompt_eval_count) || 0), output: 0 } };
}

module.exports = { chat, listModels, validate, embed };
