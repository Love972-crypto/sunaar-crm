'use strict';
// Google Gemini API (Generative Language, API-key auth via x-goog-api-key header — never ?key=).
// Roles are user/model, the system prompt is systemInstruction, thinking is dialled down for a
// CRM reply, and a safety block yields an empty text with finishReason SAFETY.
const { priceFor } = require('../pricing');

function headers(c) {
  return { ...c.extraHeaders, 'x-goog-api-key': c.apiKey || '' };
}

function providerError(res, c, LlmError) {
  const body = res.json || {};
  const err = body.error && typeof body.error === 'object' ? body.error : {};
  const message = err.message || (res.text || '').slice(0, 300) || `HTTP ${res.status}`;
  const reason = (Array.isArray(err.details) ? err.details : []).map((d) => d && d.reason).find(Boolean) || err.status || '';
  const map = {
    400: reason === 'API_KEY_INVALID' ? { code: 'auth', retryable: false } : { code: 'bad_request', retryable: false },
    401: { code: 'auth', retryable: false },
    403: { code: 'auth', retryable: false },
    404: { code: 'model_not_found', retryable: false },
    408: { code: 'timeout', retryable: true },
    429: { code: 'rate_limited', retryable: true },
    500: { code: 'provider', retryable: true },
    503: { code: 'provider', retryable: true },
    504: { code: 'provider', retryable: true },
  };
  const m = map[res.status] || { code: 'provider', retryable: res.status >= 500 };
  return new LlmError(`gemini responded ${res.status}: ${message}`, { code: m.code, status: res.status, retryable: m.retryable, detail: message });
}

function thinkingConfig(model) {
  if (/^gemini-3\.1-flash-lite/.test(model)) return { thinkingLevel: 'minimal' };
  if (/^gemini-3/.test(model)) return { thinkingLevel: 'low' };
  if (/^gemini-2\.5-pro/.test(model)) return { thinkingBudget: 128 };
  if (/^gemini-2\.5/.test(model)) return { thinkingBudget: 0 };
  return null;
}

function normalizeTurns(messages) {
  const out = [];
  for (const m of messages) {
    const role = m.role === 'assistant' ? 'model' : 'user';
    const last = out[out.length - 1];
    if (last && last.role === role) last.parts[0].text += `\n${m.content}`;
    else out.push({ role, parts: [{ text: m.content }] });
  }
  if (!out.length || out[out.length - 1].role !== 'user') out.push({ role: 'user', parts: [{ text: '(continue)' }] });
  if (out[0].role !== 'user') out.unshift({ role: 'user', parts: [{ text: '(conversation start)' }] });
  return out;
}

async function chat(c, req, request, LlmError) {
  const thinking = thinkingConfig(c.model);
  // Thoughts count against maxOutputTokens: add headroom whenever thinking is not fully off.
  const thinks = thinking && thinking.thinkingBudget !== 0;
  const generationConfig = { maxOutputTokens: Math.max(req.maxTokens || 400, 256) + (thinks ? 1024 : 0) };
  if (req.temperature != null && /^gemini-2\.5/.test(c.model)) generationConfig.temperature = req.temperature;
  if (thinking) generationConfig.thinkingConfig = thinking;
  if (req.jsonMode) generationConfig.responseMimeType = 'application/json';
  const body = { contents: normalizeTurns(req.messages), generationConfig };
  // Implicit caching is longest-common-prefix: stable text first, per-message text after it.
  const systemParts = [req.system, req.systemVolatile].filter((t) => t && String(t).trim()).map((t) => ({ text: String(t) }));
  if (systemParts.length) body.systemInstruction = { parts: systemParts };
  const res = await request({
    url: `${c.baseUrl}/models/${encodeURIComponent(c.model)}:generateContent`, method: 'POST', headers: headers(c), body, timeoutMs: c.timeoutMs,
  });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const json = res.json || {};
  const candidate = (json.candidates || [])[0] || {};
  const parts = (candidate.content && candidate.content.parts) || [];
  const text = parts.filter((p) => !p.thought && typeof p.text === 'string').map((p) => p.text).join('').trim();
  const blocked = (json.promptFeedback && json.promptFeedback.blockReason) || (['SAFETY', 'PROHIBITED_CONTENT', 'BLOCKLIST'].includes(candidate.finishReason) ? candidate.finishReason : null);
  const usage = json.usageMetadata || {};
  return {
    text,
    finishReason: candidate.finishReason || null,
    refusal: blocked || null,
    usage: {
      input: Number(usage.promptTokenCount || 0),
      output: Number(usage.candidatesTokenCount || 0) + Number(usage.thoughtsTokenCount || 0),
      cached: Number(usage.cachedContentTokenCount || 0),
      costUsd: null,
    },
    model: c.model,
    raw: json,
  };
}

async function listModels(c, request, LlmError) {
  const out = [];
  let token = null;
  for (let page = 0; page < 5; page += 1) {
    const url = `${c.baseUrl}/models?pageSize=50${token ? `&pageToken=${encodeURIComponent(token)}` : ''}`;
    const res = await request({ url, method: 'GET', headers: headers(c), timeoutMs: 10000 });
    if (res.status >= 400) throw providerError(res, c, LlmError);
    const json = res.json || {};
    for (const m of json.models || []) {
      const id = String(m.name || '').replace(/^models\//, '');
      const methods = m.supportedGenerationMethods || [];
      const chatOk = methods.includes('generateContent');
      const embedOk = methods.includes('embedContent');
      if (!chatOk && !embedOk) continue;
      if (/-latest$|-preview|-exp$|imagen|veo|tts|live|audio|image/i.test(id) && !embedOk) continue;
      const price = priceFor('gemini', id);
      out.push({
        id,
        name: m.displayName || id,
        context: m.inputTokenLimit || (price && price.context) || null,
        maxOutput: m.outputTokenLimit || null,
        price: price ? { input: price.input, output: price.output } : null,
        shutdownDate: null,
        embedding: embedOk && !chatOk,
      });
    }
    if (!json.nextPageToken) break;
    token = json.nextPageToken;
  }
  return out.sort((a, b) => a.id.localeCompare(b.id));
}

async function validate(c, request, LlmError) {
  if (!c.apiKey) throw new LlmError('Gemini needs an API key', { code: 'auth' });
  const models = await listModels(c, request, LlmError);
  const known = !c.model || models.some((m) => m.id === c.model);
  return { detail: known ? 'Key accepted' : `Key accepted, but model "${c.model}" was not listed for this key`, models, modelKnown: known };
}

async function embed(c, texts, request, LlmError) {
  const model = c.embeddingModel || 'gemini-embedding-2';
  const body = {
    requests: texts.map((t) => ({ model: `models/${model}`, content: { parts: [{ text: t }] }, outputDimensionality: 768 })),
  };
  const res = await request({ url: `${c.baseUrl}/models/${model}:batchEmbedContents`, method: 'POST', headers: headers(c), body, timeoutMs: c.timeoutMs });
  if (res.status >= 400) throw providerError(res, c, LlmError);
  const vectors = ((res.json && res.json.embeddings) || []).map((e) => e.values);
  return { vectors, dimensions: vectors[0] ? vectors[0].length : 0, model, usage: { input: Math.ceil(texts.join(' ').length / 4), output: 0 } };
}

module.exports = { chat, listModels, validate, embed };
