'use strict';
// ============================================================================
// LLM price table — USD per 1M tokens (input / output), verified against provider pricing pages on
// 22-Aug-2026. Used for COST ESTIMATES when the provider does not return a live cost (OpenRouter
// returns usage.cost; xAI and OpenRouter expose live per-model prices on their models endpoints
// and override these rows at runtime). Local providers (ollama / openai_compatible) cost 0.
// Tier presets drive the "Best / Balanced / Cheapest" suggestions in the agent builder.
// ============================================================================
const { config } = require('../../config');

const PRICES = [
  // provider, model, input $/1M, output $/1M, context
  ['openai', 'gpt-5.6-sol', 4, 20, 1050000],
  ['openai', 'gpt-5.6-terra', 2, 12, 1050000],
  ['openai', 'gpt-5.6-luna', 0.2, 1.2, 1050000],
  ['openai', 'gpt-4.1', 2, 8, 1047576],
  ['openai', 'gpt-4.1-mini', 0.4, 1.6, 1047576],
  ['openai', 'gpt-4.1-nano', 0.1, 0.4, 1047576],
  ['openai', 'gpt-4o', 2.5, 10, 128000],
  ['openai', 'gpt-4o-mini', 0.15, 0.6, 128000],
  ['openai', 'text-embedding-3-small', 0.02, 0, 8192],
  ['openai', 'text-embedding-3-large', 0.13, 0, 8192],
  ['anthropic', 'claude-opus-5', 5, 25, 1000000],
  ['anthropic', 'claude-sonnet-5', 2, 10, 1000000],
  ['anthropic', 'claude-haiku-4-5', 1, 5, 200000],
  ['anthropic', 'claude-haiku-4-5-20251001', 1, 5, 200000],
  ['gemini', 'gemini-3.7-flash', 0.75, 3.75, 1048576],
  ['gemini', 'gemini-3.5-flash-lite', 0.3, 2.5, 1048576],
  ['gemini', 'gemini-3.1-flash-lite', 0.25, 1.5, 1048576],
  ['gemini', 'gemini-3.1-pro', 2, 12, 1048576],
  ['gemini', 'gemini-2.5-flash', 0.3, 2.5, 1048576],
  ['gemini', 'gemini-2.5-flash-lite', 0.1, 0.4, 1048576],
  ['gemini', 'gemini-2.5-pro', 1.25, 10, 1048576],
  ['gemini', 'gemini-embedding-2', 0.2, 0, 8192],
  ['groq', 'openai/gpt-oss-120b', 0.15, 0.6, 131072],
  ['groq', 'openai/gpt-oss-20b', 0.075, 0.3, 131072],
  ['groq', 'qwen/qwen3.6-27b', 0.3, 0.9, 131072],
  ['xai', 'grok-4.6', 2, 6, 500000],
  ['xai', 'grok-4.5', 1.5, 5, 500000],
  ['xai', 'grok-4.3', 1.25, 2.5, 1000000],
  ['openrouter', 'anthropic/claude-opus-5', 5, 25, 1000000],
  ['openrouter', 'anthropic/claude-sonnet-5', 2, 10, 1000000],
  ['openrouter', 'anthropic/claude-haiku-4.5', 1, 5, 200000],
  ['openrouter', 'openai/gpt-5.6-sol', 2, 10, 1050000],
  ['openrouter', 'openai/gpt-5.6-terra', 2, 12, 1050000],
  ['openrouter', 'openai/gpt-5.6-luna', 0.2, 1.2, 1050000],
  ['openrouter', 'google/gemini-3.7-flash', 0.75, 3.75, 1048576],
  ['openrouter', 'google/gemini-3.1-flash-lite', 0.25, 1.5, 1048576],
  ['openrouter', 'deepseek/deepseek-v4-flash', 0.08, 0.18, 1310720],
  ['openrouter', 'x-ai/grok-4.3', 1.25, 2.5, 1000000],
  ['openrouter', 'openai/text-embedding-3-small', 0.02, 0, 8192],
];

const TIER_PRESETS = {
  openai: { best: 'gpt-5.6-sol', balanced: 'gpt-5.6-terra', cheapest: 'gpt-5.6-luna' },
  anthropic: { best: 'claude-opus-5', balanced: 'claude-sonnet-5', cheapest: 'claude-haiku-4-5' },
  gemini: { best: 'gemini-3.7-flash', balanced: 'gemini-3.5-flash-lite', cheapest: 'gemini-3.1-flash-lite' },
  openrouter: { best: 'anthropic/claude-opus-5', balanced: 'anthropic/claude-sonnet-5', cheapest: 'openai/gpt-5.6-luna' },
  groq: { best: 'openai/gpt-oss-120b', balanced: 'openai/gpt-oss-120b', cheapest: 'openai/gpt-oss-20b' },
  xai: { best: 'grok-4.6', balanced: 'grok-4.3', cheapest: 'grok-4.3' },
  ollama: { best: 'qwen2.5:14b', balanced: 'llama3.1:8b', cheapest: 'llama3.2:3b' },
  openai_compatible: {},
};

const INDEX = new Map(PRICES.map(([provider, model, input, output, context]) => [`${provider}:${model}`, { input, output, context }]));

// Cache multipliers vs the model's BASE INPUT price (verified 22-Aug-2026 against each provider's
// pricing page). read = a cache HIT, write = putting a prefix in the cache.
//   Anthropic  5m TTL: write 1.25x, read 0.1x        OpenAI GPT-5.6+: write 1.25x, read 0.1x
//   Gemini     implicit: write 1x,  read 0.1x        Groq: write 1x, read 0.5x     xAI: write 1x, read 0.25x
// OpenRouter returns usage.cost, so its rows are only a fallback.
const CACHE_RATES = {
  openai: { read: 0.1, write: 1.25 },
  anthropic: { read: 0.1, write: 1.25 },
  gemini: { read: 0.1, write: 1 },
  groq: { read: 0.5, write: 1 },
  xai: { read: 0.25, write: 1 },
  openrouter: { read: 0.1, write: 1.25 },
};

// Smallest prefix a provider will cache. Marking a shorter prefix is silently ignored (no cache, no
// write charge) — but on OpenAI an explicit breakpoint REPLACES the implicit one, so we only mark
// when the prefix can actually qualify. NOT monotonic: Haiku 4.5 needs 8x what Opus 5 needs.
const CACHE_MIN_TOKENS = [
  [/^(anthropic\/)?claude-(opus-5|fable-5|mythos-5)/, 512],
  [/^(anthropic\/)?claude-(haiku-4[-.]5|opus-4[-.][56])/, 4096],
  [/^(anthropic\/)?claude-(haiku-3[-.]5|opus-4[-.]7)/, 2048],
  [/^(anthropic\/)?claude-/, 1024],
  [/^(openai\/)?gpt-/, 1024],
  [/^(google\/)?gemini-3/, 4096],
  [/^(google\/)?gemini-2\.5/, 2048],
];

// Providers whose cache must be asked for explicitly (the rest cache automatically or not at all).
const EXPLICIT_CACHE_PROVIDERS = new Set(['anthropic', 'openai', 'openrouter']);

function cacheMinTokens(provider, model) {
  if (!EXPLICIT_CACHE_PROVIDERS.has(provider)) return Infinity;
  const id = String(model || '');
  for (const [re, min] of CACHE_MIN_TOKENS) if (re.test(id)) return min;
  return provider === 'openrouter' ? Infinity : 1024;
}

// Rough token count for a prompt fragment (~4 chars/token). Only used to decide whether a prefix is
// long enough to bother caching — never for billing.
function estimateTokens(text) {
  return Math.ceil(String(text || '').length / 4);
}

function priceFor(provider, model) {
  if (!provider || !model) return null;
  const exact = INDEX.get(`${provider}:${model}`);
  if (exact) return exact;
  // Dated snapshots / suffixed ids fall back to their base id (claude-sonnet-5-20260101 → claude-sonnet-5).
  const base = String(model).replace(/[-_]\d{8}$/, '').replace(/:latest$/, '');
  return INDEX.get(`${provider}:${base}`) || null;
}

function usdToInr(usd) {
  return Math.round(Number(usd || 0) * config.ai.usdInrRate * 10000) / 10000;
}

// Cost for one call. `live` (USD per 1M in/out from a provider's models endpoint or usage.cost)
// wins over the seeded table; local providers are always free.
// `tokensIn` is the TOTAL input (cached reads and cache writes included); they are then re-priced at
// their own multipliers, so a cached reply costs a tenth of a fresh one.
// The dearest rate we know for a provider. An unpriced model is charged at this rather than at
// zero: a spend cap that never fires is worse than one that fires early, and the owner can always
// see it was an estimate (source 'estimated').
const FALLBACK_USD_PER_1M = { input: 5, output: 25 };
function ceilingFor(provider) {
  const rows = PRICES.filter((r) => r[0] === provider && !/embedding/i.test(r[1]));
  if (!rows.length) return FALLBACK_USD_PER_1M;
  return {
    input: Math.max(FALLBACK_USD_PER_1M.input, ...rows.map((r) => Number(r[2]) || 0)),
    output: Math.max(FALLBACK_USD_PER_1M.output, ...rows.map((r) => Number(r[3]) || 0)),
  };
}

function estimateCost({
  provider, model, tokensIn = 0, tokensOut = 0, cached = 0, cacheWrite = 0, live = null, costUsd = null,
}) {
  // Ollama only. 'openai_compatible' is LiteLLM / Azure / Together / Fireworks — a paid gateway
  // behind an OpenAI-shaped URL, and pricing it at zero disabled the ₹ cap for exactly those agents.
  if (provider === 'ollama') return { usd: 0, inr: 0, source: 'local' };
  if (costUsd != null && Number.isFinite(Number(costUsd))) {
    return { usd: Number(costUsd), inr: usdToInr(costUsd), source: 'provider' };
  }
  const known = live || priceFor(provider, model);
  const rate = known || ceilingFor(provider);
  const rates = CACHE_RATES[provider] || { read: 1, write: 1 };
  const hits = Math.max(0, Number(cached) || 0);
  const writes = Math.max(0, Number(cacheWrite) || 0);
  const full = Math.max(0, Number(tokensIn) - hits - writes);
  const billableIn = full + hits * rates.read + writes * rates.write;
  const usd = (billableIn / 1e6) * (rate.input || 0) + (tokensOut / 1e6) * (rate.output || 0);
  const source = live ? 'live' : (known ? 'table' : 'estimated');
  return { usd: Math.round(usd * 1e6) / 1e6, inr: usdToInr(usd), source };
}

// Seeded chat models for a provider (the dropdown is populated before any key is pasted; a live
// listing replaces it once the key works). Embedding models are excluded.
function catalogueModelsFor(provider) {
  return PRICES
    .filter((r) => r[0] === provider && !/embedding/i.test(r[1]))
    .map((r) => ({ id: r[1], name: r[1], context: r[4] || null, price: { input: r[2], output: r[3] }, embedding: false, source: 'catalogue' }));
}

function tierPresetsFor(provider) {
  const presets = TIER_PRESETS[provider] || {};
  return Object.entries(presets).map(([tier, model]) => ({ tier, model, price: priceFor(provider, model) }));
}

module.exports = {
  PRICES, TIER_PRESETS, CACHE_RATES, priceFor, estimateCost, usdToInr, tierPresetsFor, catalogueModelsFor,
  cacheMinTokens, estimateTokens,
};
