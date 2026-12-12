'use strict';
// ============================================================================
// AI Agents — admin API (owner ask 22-Aug-2026). Mounted at /v1/ai-agents (super_admin/admin).
//   GET    /providers                 provider catalogue + tier presets (no secrets)
//   POST   /models                    list models for a provider with a key (stored or supplied)
//   GET    /                          agents (+ channel bindings, usage this month)
//   POST   /                          create
//   GET    /:id · PUT /:id · DELETE /:id
//   POST   /:id/validate              check the key / endpoint, stamp last_validated_at / last_error
//   POST   /:id/test-chat             playground turn (real LLM call, logged as 'playground')
//   GET    /conversations             recent AI conversations (state, customer, agent)
//   GET    /conversations/by-customer/:customerId   the WhatsApp conversation state for the thread UI
//   POST   /conversations/:id/state   ai | human | paused
//   GET    /usage                     per-agent token + cost sums for a month
//   GET    /jobs                      recent reply jobs (debugging: skipped / dead reasons)
// Secrets: encrypted at rest, never returned (api_key_set booleans only), redacted from errors.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');
const { isConfigured } = require('../services/encrypt');
const { planFor } = require('../services/planLimits');
const { redactSecrets } = require('../services/redactSecrets');
const aiAgents = require('../services/aiAgents');
const llm = require('../services/llm');
const { baseUrlError } = require('../services/llm/ssrf');
const { tierPresetsFor, priceFor, catalogueModelsFor } = require('../services/llm/pricing');
const aiKnowledge = require('../services/aiKnowledge');
const aiActions = require('../services/aiActions');
const r2 = require('../services/r2');
const crypto = require('node:crypto');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const OPERATORS = requireRole('super_admin', 'admin', 'manager', 'user');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const writeLimiter = rateLimit({ windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false, message: { error: 'too_many_requests' } });
const readLimiter = rateLimit({ windowMs: 60_000, max: config.isTest ? 100000 : 240, standardHeaders: true, legacyHeaders: false, message: { error: 'too_many_requests' } });
const llmLimiter = rateLimit({ windowMs: 60_000, max: config.isTest ? 100000 : 20, standardHeaders: true, legacyHeaders: false, keyGenerator: (req) => req.auth?.tenantId || req.ip, message: { error: 'too_many_requests' } });

const CUSTOM = new Set(['ollama', 'openai_compatible']);

const channelSchema = z.object({
  channel: z.enum(aiAgents.CHANNELS),
  account_external_id: z.string().trim().min(1).max(100).nullable().optional(),
}).strict().refine((c) => c.channel !== 'whatsapp' || !c.account_external_id, {
  message: 'WhatsApp bindings are account-wide (leave account_external_id empty)', path: ['account_external_id'],
});

const agentBody = z.object({
  name: z.string().trim().min(1).max(80),
  description: z.string().trim().max(300).nullable().optional(),
  enabled: z.boolean().optional(),
  provider: z.enum(aiAgents.PROVIDERS),
  model: z.string().trim().min(1).max(120),
  base_url: z.string().trim().max(512).nullable().optional(),
  api_key: z.string().max(512).nullable().optional(),          // omit = unchanged, null/'' = clear
  extra_headers: z.record(z.string().max(64), z.string().max(512)).nullable().optional(),
  instructions: z.string().max(12000).optional(),
  tone: z.enum(aiAgents.TONES).optional(),
  language: z.string().trim().min(2).max(20).optional(),
  business_name: z.string().trim().max(120).nullable().optional(),
  disclosure_enabled: z.boolean().optional(),
  disclosure_text: z.string().trim().max(400).nullable().optional(),
  handoff_enabled: z.boolean().optional(),
  handoff_keywords: z.array(z.string().trim().min(1).max(60)).max(40).optional(),
  handoff_message: z.string().trim().max(600).nullable().optional(),
  temperature: z.coerce.number().min(0).max(2).optional(),
  max_output_tokens: z.coerce.number().int().min(32).max(8192).optional(),
  max_context_messages: z.coerce.number().int().min(2).max(100).optional(),
  daily_token_cap: z.coerce.number().int().positive().nullable().optional(),
  monthly_token_cap: z.coerce.number().int().positive().nullable().optional(),
  monthly_cost_cap_inr: z.coerce.number().positive().nullable().optional(),
  max_replies_per_day: z.coerce.number().int().min(1).max(1000).optional(),
  reply_cooldown_seconds: z.coerce.number().int().min(0).max(3600).optional(),
  human_pause_minutes: z.coerce.number().int().min(0).max(10080).optional(),
  knowledge_enabled: z.boolean().optional(),
  faq_direct_answer: z.boolean().optional(),
  // Details the agent should pick out of the chat and write to the CRM record.
  capture_fields: z.array(z.object({
    key: z.string().trim().regex(/^[a-z][a-z0-9_]{0,39}$/),
    label: z.string().trim().min(1).max(60),
    target: z.string().trim().refine(
      (t) => Object.prototype.hasOwnProperty.call(aiActions.CUSTOMER_TARGETS, t) || /^custom\.[a-z][a-z0-9_]{0,39}$/.test(t),
      'unknown target',
    ),
  }).strict()).max(12)
    .refine((a) => new Set(a.map((f) => f.key)).size === a.length, 'duplicate key')
    .refine((a) => new Set(a.map((f) => f.target)).size === a.length, 'two fields cannot write to the same place')
    .optional(),
  // Approved WhatsApp templates the agent may ask us to send, each with a plain "use when" line.
  template_actions: z.array(z.object({
    name: z.string().trim().min(1).max(120),
    language: z.string().trim().min(2).max(10).optional(),
    when: z.string().trim().max(160).optional(),
  }).strict()).max(10)
    .refine((a) => new Set(a.map((t) => t.name)).size === a.length, 'the same template can only be listed once')
    .optional(),
  channels: z.array(channelSchema).max(10).optional(),
}).strict();

const createSchema = agentBody;
const updateSchema = agentBody.partial().strict();

const modelsSchema = z.object({
  provider: z.enum(aiAgents.PROVIDERS),
  api_key: z.string().max(512).nullable().optional(),
  base_url: z.string().trim().max(512).nullable().optional(),
  extra_headers: z.record(z.string().max(64), z.string().max(512)).nullable().optional(),
  agent_id: z.string().uuid().optional(),
}).strict();

const testChatSchema = z.object({
  messages: z.array(z.object({ role: z.enum(['user', 'assistant']), content: z.string().min(1).max(4000) })).min(1).max(40),
  customer_name: z.string().trim().max(120).optional(),
}).strict();

const stateSchema = z.object({
  state: z.enum(['ai', 'human', 'paused']),
  resume_in_minutes: z.coerce.number().int().min(1).max(10080).optional(),
}).strict();

// Everything that must never echo back: the key and every custom header value (with/without Bearer).
function secretList(secrets, body) {
  return [
    ...llm.secretValues(secrets || {}),
    ...llm.secretValues({ apiKey: body && body.api_key, extraHeaders: body && body.extra_headers }),
  ];
}

// routes/social.js owns the inbox operator + scope rules; required lazily (module cycle).
function socialOperator(req, res, next) {
  // eslint-disable-next-line global-require
  return require('./social').requireSocialOperator(req, res, next);
}
function threadScope(req, params, alias) {
  // eslint-disable-next-line global-require
  return require('./social').threadExistsScopeClause(req, params, alias);
}

// ---- guards ---------------------------------------------------------------------------------------
async function preflight(req, res) {
  if (!(await aiAgents.tablesReady(req.db))) { res.status(503).json({ error: 'not_migrated' }); return false; }
  if (!config.ai.enabled) { res.status(503).json({ error: 'ai_agents_disabled' }); return false; }
  try {
    const plan = await planFor(req.db, req.auth.tenantId);
    if (plan && plan.features && plan.features.ai_agents === false) {
      res.status(403).json({ error: 'plan_upgrade_required', feature: 'ai_agents', current_plan: plan.code });
      return false;
    }
  } catch (e) {
    logger.warn({ err: e.message }, '[ai-agents] plan lookup failed — allowing');
  }
  return true;
}

function customUrlCheck(provider, baseUrl) {
  if (!CUSTOM.has(provider)) return null;
  if (!baseUrl) return 'llm_base_url_required';
  return baseUrlError(baseUrl);
}

function publicAgent(row) {
  if (!row) return row;
  const { channels, ...rest } = row;
  return { ...rest, channels: Array.isArray(channels) ? channels : [], temperature: row.temperature != null ? Number(row.temperature) : null, monthly_cost_cap_inr: row.monthly_cost_cap_inr != null ? Number(row.monthly_cost_cap_inr) : null };
}

async function fetchAgent(db, tenantId, id) {
  const { rows } = await aiAgents.withAgentCols(db, (cols) => db.query(
    `SELECT ${cols},
            COALESCE((SELECT json_agg(json_build_object('id', c.id, 'channel', c.channel, 'account_external_id', c.account_external_id, 'enabled', c.enabled) ORDER BY c.created_at)
                        FROM anvatrix.ai_agent_channels c WHERE c.agent_id = a.id AND c.tenant_id = a.tenant_id), '[]'::json) AS channels
       FROM anvatrix.ai_agents a WHERE a.tenant_id = $1 AND a.id = $2`,
    [tenantId, id],
  ));
  return rows[0] || null;
}

async function replaceChannels(db, tenantId, agentId, channels) {
  await db.query('DELETE FROM anvatrix.ai_agent_channels WHERE tenant_id = $1 AND agent_id = $2', [tenantId, agentId]);
  for (const c of channels) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      'INSERT INTO anvatrix.ai_agent_channels (tenant_id, agent_id, channel, account_external_id, enabled) VALUES ($1, $2, $3, $4, TRUE)',
      [tenantId, agentId, c.channel, c.account_external_id || null],
    );
  }
}

function llmErrorResponse(res, e, secrets) {
  const code = e && e.code ? e.code : 'provider';
  const status = code === 'auth' ? 401 : code === 'quota' ? 402 : code === 'model_not_found' || code === 'bad_request' ? 422 : code.startsWith('llm_') ? 400 : 502;
  return res.status(status).json({ error: 'llm_error', code, detail: redactSecrets(e.detail || e.message, secrets) });
}

// ---- catalogue ---------------------------------------------------------------------------------------
router.get('/providers', readLimiter, authRequired, tenantContext, ADMIN, async (req, res) => {
  // A provider no longer offered (hidden) is still listed for a tenant whose agent uses it, or the
  // editor could not show - or save - that agent.
  let inUse = new Set();
  if (Object.values(llm.PROVIDERS).some((p) => p.hidden)) {
    const { rows } = await req.db.query('SELECT DISTINCT provider FROM anvatrix.ai_agents WHERE tenant_id = $1', [req.auth.tenantId]);
    inUse = new Set(rows.map((r) => r.provider));
  }
  const providers = Object.entries(llm.PROVIDERS).filter(([id, p]) => !p.hidden || inUse.has(id)).map(([id, p]) => ({
    id, label: p.label, key_hint: p.keyHint, custom: !!p.custom, embeddings: !!p.embeddings,
    presets: tierPresetsFor(id).map((t) => ({ tier: t.tier, model: t.model, price: t.price ? { input: t.price.input, output: t.price.output } : null })),
    models: catalogueModelsFor(id),
  }));
  return res.json({ providers, tones: aiAgents.TONES, channels: aiAgents.CHANNELS, usd_inr_rate: config.ai.usdInrRate, enabled: config.ai.enabled, encryption_ready: isConfigured() });
});

router.post('/models', llmLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = modelsSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const { provider, agent_id: agentId } = parsed.data;
  let apiKey = parsed.data.api_key || null;
  let baseUrl = parsed.data.base_url || null;
  let extraHeaders = parsed.data.extra_headers || {};
  try {
    if (!(await preflight(req, res))) return undefined;
    let stored = null;
    if (agentId) {
      const agent = await fetchAgent(req.db, req.auth.tenantId, agentId);
      if (!agent) return res.status(404).json({ error: 'not_found' });
      if (!apiKey) {
        // The STORED key (and stored headers) may only ever be sent to the agent's OWN provider and
        // endpoint — never to a base_url supplied in this request.
        if (provider !== agent.provider) return res.status(400).json({ error: 'provider_mismatch' });
        if (CUSTOM.has(provider) && baseUrl && baseUrl.replace(/\/+$/, '') !== String(agent.base_url || '').replace(/\/+$/, '')) return res.status(400).json({ error: 'base_url_mismatch' });
        stored = await aiAgents.agentSecrets(req.auth.tenantId, agentId);
        apiKey = stored.apiKey;
        baseUrl = agent.base_url;
        extraHeaders = stored.extraHeaders;
      } else if (!baseUrl) {
        baseUrl = agent.base_url;
      }
    }
    const urlErr = customUrlCheck(provider, baseUrl);
    if (urlErr) return res.status(400).json({ error: urlErr });
    const models = await llm.listModels({ provider, apiKey, baseUrl, extraHeaders, tenantRef: req.auth.tenantId });
    return res.json({ models, presets: tierPresetsFor(provider) });
  } catch (e) {
    if (e instanceof llm.LlmError || (e && typeof e.code === 'string' && e.code.startsWith('llm_'))) return llmErrorResponse(res, e, secretList({ apiKey, extraHeaders }, parsed.data));
    return next(e);
  }
});

// ---- CRUD -----------------------------------------------------------------------------------------------
router.get('/', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ agents: [], not_migrated: true });
    const tenantId = req.auth.tenantId;
    const { rows } = await aiAgents.withAgentCols(req.db, (cols, savings) => req.db.query(
      `SELECT ${cols},
              COALESCE((SELECT json_agg(json_build_object('id', c.id, 'channel', c.channel, 'account_external_id', c.account_external_id, 'enabled', c.enabled) ORDER BY c.created_at)
                          FROM anvatrix.ai_agent_channels c WHERE c.agent_id = a.id AND c.tenant_id = a.tenant_id), '[]'::json) AS channels,
              COALESCE((SELECT json_build_object(
                          'replies', COUNT(*) FILTER (WHERE u.feature = 'reply' AND u.status = 'ok'),
                          'free_replies', ${savings ? "COUNT(*) FILTER (WHERE u.feature = 'reply' AND u.status = 'ok' AND u.answer_source = 'faq')" : '0'},
                          'tokens', COALESCE(SUM(u.tokens_in + u.tokens_out), 0),
                          'cost_inr', COALESCE(SUM(u.cost_inr), 0))
                          FROM anvatrix.ai_usage_events u
                         WHERE u.tenant_id = a.tenant_id AND u.agent_id = a.id AND u.billing_month = date_trunc('month', now())::date), '{}'::json) AS usage_month
         FROM anvatrix.ai_agents a
        WHERE a.tenant_id = $1
        ORDER BY a.created_at ASC`,
      [tenantId],
    ));
    return res.json({ agents: rows.map(publicAgent), enabled: config.ai.enabled, encryption_ready: isConfigured() });
  } catch (e) { return next(e); }
});

router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  try {
    if (!(await preflight(req, res))) return undefined;
    if (d.api_key && !isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
    const urlErr = customUrlCheck(d.provider, d.base_url);
    if (urlErr) return res.status(400).json({ error: urlErr });
    const tenantId = req.auth.tenantId;
    const canAct = await aiAgents.actionColumnsReady(req.db);
    // Never pretend to have stored what this database cannot hold (mirrors the PUT).
    if (!canAct && ((d.capture_fields && d.capture_fields.length) || (d.template_actions && d.template_actions.length))) {
      return res.status(409).json({ error: 'migration_required', detail: 'run npm run migrate:all' });
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.ai_agents
         (tenant_id, name, description, enabled, provider, model, base_url, api_key_enc, extra_headers_enc, instructions, tone, language,
          business_name, disclosure_enabled, disclosure_text, handoff_enabled, handoff_keywords, handoff_message, temperature,
          max_output_tokens, max_context_messages, daily_token_cap, monthly_token_cap, monthly_cost_cap_inr, max_replies_per_day,
          reply_cooldown_seconds, human_pause_minutes, knowledge_enabled, faq_direct_answer,
          ${canAct ? 'capture_fields, template_actions,' : ''} created_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21,$22,$23,$24,$25,$26,$27,$28,$29${canAct ? ',$30::jsonb,$31::jsonb,$32' : ',$30'})
       RETURNING id`,
      [tenantId, d.name, d.description || null, d.enabled === true, d.provider, d.model, CUSTOM.has(d.provider) ? d.base_url : null,
        aiAgents.encryptSecret(d.api_key), d.extra_headers && Object.keys(d.extra_headers).length ? aiAgents.encryptSecret(JSON.stringify(d.extra_headers)) : null,
        d.instructions || '', d.tone || 'friendly', d.language || 'auto', d.business_name || null,
        d.disclosure_enabled !== false, d.disclosure_text || null, d.handoff_enabled !== false,
        d.handoff_keywords || ['human', 'agent', 'representative', 'real person', 'call me', 'talk to someone', 'insaan', 'baat karni', 'baat karna'],
        d.handoff_message || null, d.temperature != null ? d.temperature : 0.4, d.max_output_tokens || 400, d.max_context_messages || 20,
        d.daily_token_cap || null, d.monthly_token_cap || null, d.monthly_cost_cap_inr || null, d.max_replies_per_day || 40,
        d.reply_cooldown_seconds != null ? d.reply_cooldown_seconds : 2, d.human_pause_minutes != null ? d.human_pause_minutes : 120,
        d.knowledge_enabled !== false, d.faq_direct_answer !== false,
        ...(canAct ? [JSON.stringify(d.capture_fields || []), JSON.stringify(d.template_actions || [])] : []),
        req.auth.userId],
    );
    const id = rows[0].id;
    if (d.channels) await replaceChannels(req.db, tenantId, id, d.channels);
    aiAgents.invalidate(tenantId);
    const agent = await fetchAgent(req.db, tenantId, id);
    return res.status(201).json({ agent: publicAgent(agent) });
  } catch (e) {
    if (e && e.code === '23505') return res.status(409).json({ error: 'channel_already_bound' });
    if (e && e.code === 'encryption_not_configured') return res.status(503).json({ error: 'encryption_not_configured' });
    return next(e);
  }
});

// NOTE: registered before the /:id routes so GET /knowledge is never read as an agent id.
// ---- knowledge base ------------------------------------------------------------------------------------
const KB_EXT = { 'text/plain': 'txt', 'text/markdown': 'md', 'text/csv': 'csv', 'application/json': 'json', [aiKnowledge.DOCX]: 'docx', [aiKnowledge.PDF]: 'pdf' };
const kbPrefix = (tenantId) => `tenant/${tenantId}/ai_knowledge/`;

const knowledgeCreateSchema = z.discriminatedUnion('source_type', [
  z.object({ source_type: z.literal('text'), title: z.string().trim().min(1).max(200), text: z.string().min(1).max(aiKnowledge.MAX_TEXT_CHARS), agent_id: z.string().uuid().nullable().optional(), scope: z.enum(['shared', 'agent']).optional() }).strict(),
  z.object({ source_type: z.literal('faq'), title: z.string().trim().min(1).max(200), entries: z.array(z.object({ question: z.string().trim().min(1).max(500), answer: z.string().trim().min(1).max(4000) }).strict()).min(1).max(500), agent_id: z.string().uuid().nullable().optional(), scope: z.enum(['shared', 'agent']).optional() }).strict(),
  z.object({ source_type: z.literal('url'), title: z.string().trim().max(200).optional(), url: z.string().trim().url().max(2000), agent_id: z.string().uuid().nullable().optional(), scope: z.enum(['shared', 'agent']).optional() }).strict(),
]);
const knowledgePresignSchema = z.object({ content_type: z.string().min(1).max(200), file_name: z.string().trim().min(1).max(255) }).strict();
const knowledgeConfirmSchema = z.object({
  title: z.string().trim().min(1).max(200), r2_key: z.string().trim().min(1).max(512), file_name: z.string().trim().min(1).max(255),
  mime_type: z.string().trim().min(1).max(200), size_bytes: z.coerce.number().int().nonnegative().optional(), agent_id: z.string().uuid().nullable().optional(),
  scope: z.enum(['shared', 'agent']).optional(),
}).strict();

// Audit 26-Aug-2026 (P0-5). Sharing is now an EXPLICIT decision, not something inferred from a
// nullable FK. Callers that predate `scope` keep working: naming an agent means "private to it",
// naming none means "shared" - exactly the old semantics. A scoped document must reference an
// agent IN THIS TENANT, checked here so a cross-tenant id can never be stored.
async function resolveKnowledgeScope(db, tenantId, body) {
  const agentId = body.agent_id || null;
  const scope = body.scope || (agentId ? 'agent' : 'shared');
  if (scope === 'agent') {
    if (!agentId) return { error: 'scope_agent_requires_agent_id' };
    const { rows } = await db.query(
      'SELECT 1 FROM anvatrix.ai_agents WHERE tenant_id = $1 AND id = $2',
      [tenantId, agentId],
    );
    if (!rows.length) return { error: 'agent_not_found' };
    return { scope, agentId };
  }
  // A shared document is shared with everyone; carrying an agent id would only be misleading.
  return { scope: 'shared', agentId: null };
}

// The scope column ships in migrate-ai-knowledge-scope.sql; a server that pulled the code first
// must still be able to write. Positive-only probe, like the other AI column gates.
let _kbScopeCol = false;
async function knowledgeScopeReady(db) {
  if (_kbScopeCol === true && !config.isTest) return true;
  try {
    const { rows } = await db.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'ai_knowledge_docs' AND column_name = 'scope' LIMIT 1`,
    );
    _kbScopeCol = rows.length > 0;
  } catch { _kbScopeCol = false; }
  return _kbScopeCol;
}

function kbError(res, e) {
  let code = (e && e.code) || '';
  if (code === 'ENOTFOUND' || code === 'EAI_AGAIN' || code === 'ENODATA') code = 'webhook_dns_unresolved';
  if (code === 'NoSuchKey' || code === 'NotFound' || (e && e.$metadata && e.$metadata.httpStatusCode === 404)) code = 'upload_missing';
  const map = {
    file_unreadable: [422, 'That file could not be read — it may be corrupt or password-protected.'],
    upload_missing: [400, 'The uploaded file was not found. Please upload it again.'],
    url_timeout: [422, 'The page took too long to load.'], url_unreachable: [422, 'The page could not be reached.'], url_redirects: [422, 'The page redirects — paste the final URL.'],
    url_http_error: [422, 'The page returned an error.'], url_too_large: [422, 'The page is too large (max 2 MB).'], url_no_text: [422, 'No readable text was found on that page.'],
    file_too_large: [422, 'The file is too large (max 10 MB).'], file_no_text: [422, 'No readable text was found in that file.'], pdf_support_unavailable: [422, 'PDF extraction is not available on this server.'],
    webhook_must_be_https: [400, 'Only https:// pages can be added.'], webhook_private_address_blocked: [400, 'Private network addresses are not allowed.'], webhook_resolves_to_private_address: [400, 'Private network addresses are not allowed.'], webhook_dns_unresolved: [422, 'That domain could not be resolved.'], invalid_url: [400, 'That URL is not valid.'],
  };
  const hit = map[code] || map[e && e.message];
  if (!hit) return null;
  return res.status(hit[0]).json({ error: 'knowledge_source_failed', code: code || e.message, detail: hit[1] });
}

router.get('/knowledge', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiKnowledge.tablesReady(req.db))) return res.json({ documents: [], not_migrated: true });
    const { rows } = await req.db.query(
      `SELECT d.id, d.agent_id, a.name AS agent_name, d.source_type, d.title, d.source_url, d.file_name, d.mime_type, d.size_bytes, d.char_count, d.chunk_count, d.embedding_model, d.status, d.last_error, d.created_at, d.updated_at
         FROM anvatrix.ai_knowledge_docs d LEFT JOIN anvatrix.ai_agents a ON a.id = d.agent_id AND a.tenant_id = d.tenant_id
        WHERE d.tenant_id = $1 ORDER BY d.created_at DESC`,
      [req.auth.tenantId],
    );
    return res.json({ documents: rows, file_types: [...aiKnowledge.ALLOWED_FILE_TYPES], storage_ready: r2.isConfigured() });
  } catch (e) { return next(e); }
});

router.post('/knowledge', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = knowledgeCreateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  try {
    if (!(await preflight(req, res))) return undefined;
    if (!(await aiKnowledge.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const tenantId = req.auth.tenantId;
    // Audit 26-Aug-2026 (P0-5): the sharing decision is resolved and validated ONCE, here.
    const kbScope = await resolveKnowledgeScope(req.db, tenantId, d);
    if (kbScope.error) return res.status(kbScope.error === 'agent_not_found' ? 404 : 400).json({ error: kbScope.error });
    const scopeReady = await knowledgeScopeReady(req.db);
    const scopeCol = scopeReady ? ', scope' : '';
    const scopeVal = scopeReady ? ', $9' : '';
    let text;
    let title = d.title;
    let sourceUrl = null;
    let mimeType = null;
    let bytes = null;
    if (d.source_type === 'text') text = d.text;
    else if (d.source_type === 'faq') text = d.entries.map((e) => `Q: ${e.question}\nA: ${e.answer}`).join('\n\n');
    else {
      let fetched;
      try { fetched = await aiKnowledge.fetchUrlText(d.url); } catch (e) { const r = kbError(res, e); if (r) return r; throw e; }
      text = fetched.text; sourceUrl = d.url; mimeType = fetched.mimeType; bytes = fetched.bytes;
      if (!title) { try { title = new URL(d.url).hostname + new URL(d.url).pathname; } catch { title = d.url; } title = title.slice(0, 200); }
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.ai_knowledge_docs (tenant_id, agent_id, source_type, title, source_url, mime_type, size_bytes, created_by${scopeCol})
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8${scopeVal}) RETURNING id`,
      [tenantId, kbScope.agentId, d.source_type, title, sourceUrl, mimeType, bytes, req.auth.userId, ...(scopeCol ? [kbScope.scope] : [])],
    );
    const docId = rows[0].id;
    const result = await aiKnowledge.ingestDocument(req.db, {
      tenantId, docId, text, userId: req.auth.userId,
      // FAQ pairs stay structured: one chunk per question, so a repeat question can be answered
      // from the stored answer without any model call.
      faqEntries: d.source_type === 'faq' ? d.entries : null,
    });
    if (!result.chunks) {
      await req.db.query('DELETE FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2', [tenantId, docId]);
      return res.status(422).json({ error: 'knowledge_source_failed', code: 'no_usable_text', detail: 'No readable text was found in that source.' });
    }
    const { rows: doc } = await req.db.query('SELECT * FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2', [tenantId, docId]);
    return res.status(201).json({ document: doc[0], ...result });
  } catch (e) { return next(e); }
});

router.post('/knowledge/presign', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = knowledgePresignSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const contentType = parsed.data.content_type.split(';')[0].trim().toLowerCase();
  if (!aiKnowledge.ALLOWED_FILE_TYPES.has(contentType)) return res.status(400).json({ error: 'unsupported_media_type' });
  try {
    if (!(await preflight(req, res))) return undefined;
    if (!(await aiKnowledge.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
    const key = `${kbPrefix(req.auth.tenantId)}${crypto.randomUUID()}.${KB_EXT[contentType] || 'bin'}`;
    const uploadUrl = await r2.presignPut({ key, contentType, expiresIn: 600 });
    return res.json({ upload_url: uploadUrl, key, content_type: contentType, max_bytes: aiKnowledge.MAX_FILE_BYTES });
  } catch (e) { return next(e); }
});

router.post('/knowledge/confirm', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = knowledgeConfirmSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  try {
    if (!(await preflight(req, res))) return undefined;
    if (!(await aiKnowledge.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const tenantId = req.auth.tenantId;
    if (!d.r2_key.startsWith(kbPrefix(tenantId))) return res.status(400).json({ error: 'invalid_key' });
    const kbScope = await resolveKnowledgeScope(req.db, tenantId, d);
    if (kbScope.error) return res.status(kbScope.error === 'agent_not_found' ? 404 : 400).json({ error: kbScope.error });
    const scopeReady = await knowledgeScopeReady(req.db);
    const scopeCol = scopeReady ? ', scope' : '';
    const scopeVal = scopeReady ? ', $9' : '';
    let fetched;
    try {
      fetched = await aiKnowledge.fetchFileText(d.r2_key, d.mime_type, d.file_name);
    } catch (e) {
      // Nothing usable → the uploaded object must not linger in the private bucket.
      r2.deleteObject(d.r2_key).catch(() => {});
      const r = kbError(res, e);
      if (r) return r;
      throw e;
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.ai_knowledge_docs (tenant_id, agent_id, source_type, title, r2_key, file_name, mime_type, size_bytes, created_by${scopeCol})
       VALUES ($1, $2, 'file', $3, $4, $5, $6, $7, $8${scopeVal}) RETURNING id`,
      [tenantId, kbScope.agentId, d.title, d.r2_key, d.file_name, d.mime_type, fetched.bytes, req.auth.userId, ...(scopeCol ? [kbScope.scope] : [])],
    );
    const docId = rows[0].id;
    const result = await aiKnowledge.ingestDocument(req.db, { tenantId, docId, text: fetched.text, userId: req.auth.userId });
    if (!result.chunks) {
      await req.db.query('DELETE FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2', [tenantId, docId]);
      r2.deleteObject(d.r2_key).catch(() => {});
      return res.status(422).json({ error: 'knowledge_source_failed', code: 'no_usable_text', detail: 'No readable text was found in that file.' });
    }
    const { rows: doc } = await req.db.query('SELECT * FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2', [tenantId, docId]);
    return res.status(201).json({ document: doc[0], ...result });
  } catch (e) { return next(e); }
});

router.delete('/knowledge/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await aiKnowledge.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await req.db.query('DELETE FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2 RETURNING r2_key', [req.auth.tenantId, req.params.id]);
    if (!rows.length) return res.status(404).json({ error: 'not_found' });
    if (rows[0].r2_key && r2.isConfigured()) r2.deleteObject(rows[0].r2_key).catch(() => {});
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

// What the agent would read for a question — lets the admin check coverage before going live.
router.get('/knowledge/search', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const q = typeof req.query.q === 'string' ? req.query.q.trim() : '';
  if (!q) return res.status(400).json({ error: 'invalid_query' });
  try {
    const agentId = typeof req.query.agent_id === 'string' && UUID_RE.test(req.query.agent_id) ? req.query.agent_id : null;
    if (agentId && !(await fetchAgent(req.db, req.auth.tenantId, agentId))) return res.status(404).json({ error: 'agent_not_found' });
    const results = await aiKnowledge.retrieve(req.db, { tenantId: req.auth.tenantId, agentId, query: q, limit: 6, usage: { userId: req.auth.userId } });
    return res.json({ results });
  } catch (e) { return next(e); }
});

// ---- usage + jobs -----------------------------------------------------------------------------------------
// NOTE: single-segment GET routes live above /:id — Express matches in registration order.
router.get('/conversations', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ conversations: [] });
    const params = [req.auth.tenantId];
    const where = ['v.tenant_id = $1'];
    if (typeof req.query.channel === 'string' && aiAgents.CHANNELS.includes(req.query.channel)) { params.push(req.query.channel); where.push(`v.channel = $${params.length}`); }
    if (typeof req.query.state === 'string' && ['ai', 'human', 'paused'].includes(req.query.state)) { params.push(req.query.state); where.push(`v.state = $${params.length}`); }
    const { rows } = await req.db.query(
      `SELECT v.id, v.channel, v.thread_key, v.customer_id, c.name AS customer_name, v.agent_id, a.name AS agent_name,
              v.state, v.state_reason, v.state_changed_at, v.resume_at, v.last_inbound_at, v.last_ai_reply_at, v.ai_reply_count, v.updated_at
         FROM anvatrix.ai_conversations v
         LEFT JOIN anvatrix.customers c ON c.id = v.customer_id AND c.tenant_id = v.tenant_id
         LEFT JOIN anvatrix.ai_agents a ON a.id = v.agent_id AND a.tenant_id = v.tenant_id
        WHERE ${where.join(' AND ')}
        ORDER BY v.updated_at DESC
        LIMIT 200`,
      params,
    );
    return res.json({ conversations: rows });
  } catch (e) { return next(e); }
});

router.get('/usage', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ month: null, agents: [] });
    const month = typeof req.query.month === 'string' && /^\d{4}-\d{2}$/.test(req.query.month) ? `${req.query.month}-01` : null;
    const { rows } = await req.db.query(
      `SELECT u.agent_id, a.name AS agent_name, u.provider, u.model,
              COUNT(*) FILTER (WHERE u.feature = 'reply' AND u.status = 'ok')::int AS replies,
              COUNT(*) FILTER (WHERE u.feature = 'reply' AND u.status = 'ok' AND u.answer_source = 'faq')::int AS free_replies,
              COALESCE(SUM(u.tokens_cached), 0)::bigint AS tokens_cached,
              COUNT(*) FILTER (WHERE u.feature = 'playground')::int AS playground_turns,
              COUNT(*) FILTER (WHERE u.status = 'error')::int AS errors,
              COALESCE(SUM(u.tokens_in), 0)::bigint AS tokens_in, COALESCE(SUM(u.tokens_out), 0)::bigint AS tokens_out,
              COALESCE(SUM(u.cost_usd), 0)::numeric AS cost_usd, COALESCE(SUM(u.cost_inr), 0)::numeric AS cost_inr,
              MAX(u.created_at) AS last_used_at
         FROM anvatrix.ai_usage_events u LEFT JOIN anvatrix.ai_agents a ON a.id = u.agent_id AND a.tenant_id = u.tenant_id
        WHERE u.tenant_id = $1 AND u.billing_month = COALESCE($2::date, date_trunc('month', now())::date)
        GROUP BY u.agent_id, a.name, u.provider, u.model
        ORDER BY cost_inr DESC, replies DESC`,
      [req.auth.tenantId, month],
    );
    return res.json({
      month: month || new Date().toISOString().slice(0, 7),
      usd_inr_rate: config.ai.usdInrRate,
      rows: rows.map((r) => ({
        ...r,
        tokens_in: Number(r.tokens_in), tokens_out: Number(r.tokens_out), tokens_cached: Number(r.tokens_cached || 0),
        free_replies: Number(r.free_replies || 0), cost_usd: Number(r.cost_usd), cost_inr: Number(r.cost_inr),
      })),
    });
  } catch (e) { return next(e); }
});

// One row per answered message: who wrote, what they asked, what the agent replied, what it picked
// out (name / city / …) and what it cost. `?format=csv` exports the SAME filtered set, not the page.
router.get('/activity', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ rows: [] });
    // The capture/action columns and reply_source arrive with two different migrations; inside this
    // request's transaction a missing column would abort everything, so select NULLs instead.
    const hasActions = await aiAgents.actionColumnsReady(req.db);
    const hasSavings = await aiAgents.savingsColumnsReady(req.db);
    const csv = String(req.query.format || '') === 'csv';
    const params = [req.auth.tenantId];
    // 'done' = answered. Everything else the sweeper finished with (skipped / error / dead) is a
    // message the customer never got a reply to — the owner needs to see those most of all.
    const outcome = ['answered', 'not_answered', 'waiting', 'all'].includes(String(req.query.outcome || ''))
      ? String(req.query.outcome)
      : 'all';
    const where = ['j.tenant_id = $1'];
    // 'pending'/'processing'/'sending' = still on its way: either queued, or deferred until a pause
    // lifts. Leaving those out of 'all' is what made a waiting agent look like a dead one.
    if (outcome === 'answered') where.push("j.status = 'done'");
    else if (outcome === 'not_answered') where.push("j.status IN ('skipped','error','dead')");
    else if (outcome === 'waiting') where.push("j.status IN ('pending','processing','sending')");
    if (typeof req.query.channel === 'string' && aiAgents.CHANNELS.includes(req.query.channel)) {
      params.push(req.query.channel); where.push(`j.channel = $${params.length}`);
    }
    if (typeof req.query.agent_id === 'string' && UUID_RE.test(req.query.agent_id)) {
      params.push(req.query.agent_id); where.push(`j.agent_id = $${params.length}`);
    }
    params.push(csv ? 5000 : 100);
    const { rows } = await req.db.query(
      `SELECT j.id, j.channel, j.created_at, j.status, j.skip_reason, LEFT(COALESCE(j.last_error,''), 200) AS last_error,
              ${hasSavings ? 'j.reply_source' : "NULL::text AS reply_source"},
              ${hasActions ? 'j.captured, j.action' : 'NULL::jsonb AS captured, NULL::jsonb AS action'},
              j.inbound_text, j.reply_text, j.customer_id,
              c.name AS customer_name, c.phone_e164 AS customer_phone, c.city AS customer_city,
              a.name AS agent_name,
              COALESCE(u.cost_inr, 0)::float8 AS cost_inr -- a row-level NUMERIC reaches the client as a STRING
         FROM anvatrix.ai_reply_jobs j
         LEFT JOIN anvatrix.customers c ON c.id = j.customer_id AND c.tenant_id = j.tenant_id
         LEFT JOIN anvatrix.ai_agents a ON a.id = j.agent_id AND a.tenant_id = j.tenant_id
         LEFT JOIN anvatrix.ai_usage_events u ON u.id = j.usage_event_id AND u.tenant_id = j.tenant_id
        WHERE ${where.join(' AND ')}
        ORDER BY j.created_at DESC
        LIMIT $${params.length}`,
      params,
    );
    if (!csv) return res.json({ rows });
    // §7.10 cell escaping + formula-injection guard (mirror of routes/auditLog.js): a customer can
    // type "=cmd|' /C calc'!A1" into WhatsApp and that text lands in this export.
    const cell = (v) => {
      let s = v == null ? '' : String(v).replace(/[\r\n]+/g, ' ');
      if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
      if (/[",\r\n]/.test(s)) s = `"${s.replace(/"/g, '""')}"`;
      return s;
    };
    const head = ['Date', 'Channel', 'Agent', 'Customer', 'Phone', 'City', 'Customer message', 'AI reply', 'Captured', 'Sent template', 'Answered by', 'Why not answered', 'Cost INR'];
    const body = rows.map((r) => [
      new Date(r.created_at).toISOString(), r.channel, r.agent_name || '', r.customer_name || '', r.customer_phone || '', r.customer_city || '',
      r.inbound_text || '', r.reply_text || '',
      // Same honesty as the app's chips: mark what did NOT reach the record.
      r.captured
        ? Object.entries(r.captured).filter(([k]) => k !== '_saved')
          // No _saved list means nothing reached the record — say so, exactly like the app's chips.
          .map(([k, v]) => `${k}=${v}${(Array.isArray(r.captured._saved) ? r.captured._saved : []).includes(k) ? '' : ' (not saved)'}`)
          .join('; ')
        : '',
      r.action && r.action.status === 'sent' ? r.action.name : '',
      r.status === 'done'
        ? (r.reply_source === 'faq' ? 'FAQ (free)' : r.reply_source === 'llm_fallback' ? 'Holding message (AI model down)' : 'model')
        : 'not answered',
      r.status === 'done' ? (r.reply_source === 'llm_fallback' ? (r.last_error || '') : '') : (r.skip_reason || r.last_error || ''),
      Number(r.cost_inr || 0).toFixed(4),
    ].map(cell).join(','));
    res.setHeader('content-type', 'text/csv; charset=utf-8');
    res.setHeader('content-disposition', `attachment; filename="ai-activity-${new Date().toISOString().slice(0, 10)}.csv"`);
    return res.send(`\ufeff${[head.map(cell).join(','), ...body].join('\r\n')}`); // BOM → Excel reads UTF-8
  } catch (e) { return next(e); }
});

router.get('/jobs', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ jobs: [] });
    const params = [req.auth.tenantId];
    let statusClause = '';
    if (typeof req.query.status === 'string' && ['pending', 'processing', 'sending', 'done', 'skipped', 'error', 'dead'].includes(req.query.status)) {
      params.push(req.query.status); statusClause = ` AND j.status = $${params.length}`;
    }
    const { rows } = await req.db.query(
      `SELECT j.id, j.channel, j.thread_key, j.customer_id, c.name AS customer_name, j.status, j.attempts, j.skip_reason, j.last_error,
              j.inbound_type, LEFT(j.inbound_text, 160) AS inbound_preview, LEFT(j.reply_text, 200) AS reply_preview, j.reply_source, j.agent_id, j.created_at, j.updated_at
         FROM anvatrix.ai_reply_jobs j LEFT JOIN anvatrix.customers c ON c.id = j.customer_id AND c.tenant_id = j.tenant_id
        WHERE j.tenant_id = $1${statusClause}
        ORDER BY j.created_at DESC LIMIT 100`,
      params,
    );
    return res.json({ jobs: rows });
  } catch (e) { return next(e); }
});

router.get('/:id', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const agent = await fetchAgent(req.db, req.auth.tenantId, req.params.id);
    if (!agent) return res.status(404).json({ error: 'not_found' });
    return res.json({ agent: publicAgent(agent) });
  } catch (e) { return next(e); }
});

const COLUMN_MAP = {
  name: 'name', description: 'description', enabled: 'enabled', provider: 'provider', model: 'model', base_url: 'base_url',
  instructions: 'instructions', tone: 'tone', language: 'language', business_name: 'business_name',
  disclosure_enabled: 'disclosure_enabled', disclosure_text: 'disclosure_text', handoff_enabled: 'handoff_enabled',
  handoff_keywords: 'handoff_keywords', handoff_message: 'handoff_message', temperature: 'temperature',
  max_output_tokens: 'max_output_tokens', max_context_messages: 'max_context_messages', daily_token_cap: 'daily_token_cap',
  monthly_token_cap: 'monthly_token_cap', monthly_cost_cap_inr: 'monthly_cost_cap_inr', max_replies_per_day: 'max_replies_per_day',
  reply_cooldown_seconds: 'reply_cooldown_seconds', human_pause_minutes: 'human_pause_minutes', knowledge_enabled: 'knowledge_enabled',
  faq_direct_answer: 'faq_direct_answer',
};

// JSONB columns are written as parameters, not through COLUMN_MAP's plain assignment.
const JSON_COLUMNS = { capture_fields: 'capture_fields', template_actions: 'template_actions' };

router.put('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = updateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  try {
    if (!(await preflight(req, res))) return undefined;
    const tenantId = req.auth.tenantId;
    const existing = await fetchAgent(req.db, tenantId, req.params.id);
    if (!existing) return res.status(404).json({ error: 'not_found' });
    const provider = d.provider || existing.provider;
    const baseUrl = d.base_url !== undefined ? d.base_url : existing.base_url;
    const urlErr = customUrlCheck(provider, baseUrl);
    if (urlErr) return res.status(400).json({ error: urlErr });
    if (d.api_key && !isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });

    const sets = [];
    const params = [tenantId, req.params.id];
    for (const [key, col] of Object.entries(COLUMN_MAP)) {
      if (d[key] === undefined) continue;
      params.push(key === 'base_url' ? (CUSTOM.has(provider) ? d[key] : null) : d[key]);
      sets.push(`${col} = $${params.length}`);
    }
    // A stored secret belongs to ONE provider + endpoint. Re-pointing the agent (new provider, or a
    // new base_url for a self-hosted provider) without pasting a fresh key clears it — the admin
    // re-enters the key for the new destination; it is never replayed to a different host.
    const endpointChanged = (d.provider !== undefined && d.provider !== existing.provider)
      || (CUSTOM.has(provider) && d.base_url !== undefined && String(d.base_url || '').replace(/\/+$/, '') !== String(existing.base_url || '').replace(/\/+$/, ''));
    if (d.api_key !== undefined) { params.push(aiAgents.encryptSecret(d.api_key)); sets.push(`api_key_enc = $${params.length}`); sets.push('last_validated_at = NULL'); sets.push('last_error = NULL'); }
    else if (endpointChanged) { sets.push('api_key_enc = NULL'); sets.push('last_validated_at = NULL'); }
    if (d.extra_headers !== undefined) {
      params.push(d.extra_headers && Object.keys(d.extra_headers).length ? aiAgents.encryptSecret(JSON.stringify(d.extra_headers)) : null);
      sets.push(`extra_headers_enc = $${params.length}`);
    } else if (endpointChanged) { sets.push('extra_headers_enc = NULL'); }
    // Same guard as POST: pre-migration these columns do not exist, and a 42703 would abort this
    // request's transaction — an admin could not edit an agent at all.
    const canAct = await aiAgents.actionColumnsReady(req.db);
    for (const [key, col] of Object.entries(JSON_COLUMNS)) {
      if (!canAct) break;
      if (d[key] === undefined) continue;
      params.push(JSON.stringify(d[key]));
      sets.push(`${col} = $${params.length}::jsonb`);
    }
    // A fresh key has already reset last_error above. The app sends provider + model on EVERY save, so
    // pushing it again made Postgres reject the UPDATE ("multiple assignments to same column") and
    // pasting a key into an existing agent always failed with a 500.
    if ((d.provider !== undefined || d.model !== undefined) && d.api_key === undefined) sets.push('last_error = NULL');
    if (sets.length) {
      sets.push('updated_at = now()');
      await req.db.query(`UPDATE anvatrix.ai_agents SET ${sets.join(', ')} WHERE tenant_id = $1 AND id = $2`, params);
    }
    if (d.channels) await replaceChannels(req.db, tenantId, req.params.id, d.channels);
    aiAgents.invalidate(tenantId);
    const agent = await fetchAgent(req.db, tenantId, req.params.id);
    return res.json({ agent: publicAgent(agent) });
  } catch (e) {
    if (e && e.code === '23505') return res.status(409).json({ error: 'channel_already_bound' });
    if (e && e.code === 'encryption_not_configured') return res.status(503).json({ error: 'encryption_not_configured' });
    return next(e);
  }
});

router.delete('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const r = await req.db.query('DELETE FROM anvatrix.ai_agents WHERE tenant_id = $1 AND id = $2', [req.auth.tenantId, req.params.id]);
    if (!r.rowCount) return res.status(404).json({ error: 'not_found' });
    aiAgents.invalidate(req.auth.tenantId);
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

// ---- validation + playground -------------------------------------------------------------------------
router.post('/:id/validate', llmLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  let secrets = { apiKey: null, extraHeaders: {} };
  try {
    if (!(await preflight(req, res))) return undefined;
    const tenantId = req.auth.tenantId;
    const agent = await fetchAgent(req.db, tenantId, req.params.id);
    if (!agent) return res.status(404).json({ error: 'not_found' });
    secrets = await aiAgents.agentSecrets(tenantId, agent.id);
    const result = await llm.validate(aiAgents.llmConfigFor(agent, secrets));
    await req.db.query(
      'UPDATE anvatrix.ai_agents SET last_validated_at = CASE WHEN $3::boolean THEN now() ELSE last_validated_at END, last_error = $4, updated_at = now() WHERE tenant_id = $1 AND id = $2',
      [tenantId, agent.id, result.ok, result.ok ? null : redactSecrets(`${result.code}: ${result.detail}`, secretList(secrets))],
    );
    aiAgents.invalidate(tenantId);
    return res.status(result.ok ? 200 : 422).json({
      ok: result.ok, code: result.code || null, detail: redactSecrets(result.detail || '', secretList(secrets)),
      model_known: result.modelKnown !== false, models: (result.models || []).slice(0, 200),
    });
  } catch (e) {
    if (e instanceof llm.LlmError || (e && typeof e.code === 'string' && e.code.startsWith('llm_'))) return llmErrorResponse(res, e, secretList(secrets));
    return next(e);
  }
});

router.post('/:id/test-chat', llmLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = testChatSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  let secrets = { apiKey: null, extraHeaders: {} };
  try {
    if (!(await preflight(req, res))) return undefined;
    const tenantId = req.auth.tenantId;
    const agent = await fetchAgent(req.db, tenantId, req.params.id);
    if (!agent) return res.status(404).json({ error: 'not_found' });
    const budget = await aiAgents.budgetStatus(req.db, agent);
    if (budget.blocked) return res.status(402).json({ error: 'budget_exceeded', reason: budget.blocked, budget });
    secrets = await aiAgents.agentSecrets(tenantId, agent.id);
    const started = Date.now();
    let reply;
    let knowledge = [];
    const lastCustomerMessage = [...parsed.data.messages].reverse().find((m) => m.role === 'user');
    // Same free path as the live runtime, so the playground shows exactly what a customer would get.
    if (agent.faq_direct_answer && agent.knowledge_enabled && lastCustomerMessage) {
      const disclosureLen = agent.disclosure_enabled
        ? ((agent.disclosure_text && agent.disclosure_text.trim()) || aiAgents.defaultDisclosure(agent.business_name)).length + 2
        : 0;
      const faq = await aiKnowledge.directAnswer(req.db, {
        tenantId, agentId: agent.id, question: lastCustomerMessage.content,
        maxAnswerChars: 4000 - disclosureLen, // the same limit the live WhatsApp runtime applies
        usage: { userId: req.auth.userId },
      }).catch(() => null);
      if (faq) {
        await aiAgents.recordUsage(req.db, {
          tenantId, agentId: agent.id, userId: req.auth.userId, feature: 'playground',
          provider: agent.provider, model: agent.model, usage: {}, answerSource: 'faq', latencyMs: Date.now() - started,
        });
        return res.json({
          reply: faq.answer, handoff: false, refusal: null, finish_reason: 'faq', model: agent.model,
          answer_source: 'faq',
          faq: { doc_id: faq.docId, title: faq.title, question: faq.question, method: faq.method, score: faq.score },
          usage: { tokens_in: 0, tokens_out: 0, cost_usd: 0, cost_inr: 0, latency_ms: Date.now() - started },
          knowledge_used: [{ doc_id: faq.docId, title: faq.title, score: faq.score }],
          system_prompt_preview: null,
        });
      }
    }
    try {
      const lastUser = lastCustomerMessage;
      knowledge = agent.knowledge_enabled && lastUser
        ? await aiKnowledge.retrieve(req.db, { tenantId, agentId: agent.id, query: lastUser.content, usage: { userId: req.auth.userId } }).catch(() => [])
        : [];
      reply = await aiAgents.generateReply({
        agent, secrets, history: parsed.data.messages,
        context: { channel: 'whatsapp', businessName: agent.business_name, customer: parsed.data.customer_name ? { name: parsed.data.customer_name } : null, knowledge, now: new Date() },
      });
    } catch (e) {
      const err = e instanceof llm.LlmError ? e : null;
      await aiAgents.recordUsage(req.db, { tenantId, agentId: agent.id, userId: req.auth.userId, feature: 'playground', provider: agent.provider, model: agent.model, status: 'error', error: err ? `${err.code}: ${err.detail || err.message}` : e.message, latencyMs: Date.now() - started });
      if (err || (e && typeof e.code === 'string' && e.code.startsWith('llm_'))) return llmErrorResponse(res, e, secretList(secrets));
      throw e;
    }
    const usage = await aiAgents.recordUsage(req.db, { tenantId, agentId: agent.id, userId: req.auth.userId, feature: 'playground', provider: reply.provider, model: reply.model, usage: reply.usage, latencyMs: reply.latencyMs });
    return res.json({
      reply: reply.text, handoff: reply.handoff, refusal: reply.refusal, finish_reason: reply.finishReason, model: reply.model,
      answer_source: 'model',
      usage: {
        tokens_in: reply.usage.input, tokens_out: reply.usage.output,
        tokens_cached: Number(reply.usage.cached || 0), tokens_cache_write: Number(reply.usage.cacheWrite || 0),
        cost_usd: usage.cost.usd, cost_inr: usage.cost.inr, latency_ms: reply.latencyMs,
      },
      // one entry per DOCUMENT (best score) — the app shows "From: Deduction policy.pdf, SOP.docx"
      capture: reply.capture || {},
      template_action: reply.templateAction ? reply.templateAction.name : null,
      knowledge_used: [...new Map(knowledge.map((k) => [k.docId || k.title, k])).values()].map((k) => ({ doc_id: k.docId || null, title: k.title, score: k.score })),
      system_prompt_preview: aiAgents.buildSystemPrompt(agent, { channel: 'whatsapp', businessName: agent.business_name }).slice(0, 4000),
    });
  } catch (e) { return next(e); }
});

// ---- conversations ----------------------------------------------------------------------------------------

// The thread UI (any sender who can open the customer) reads the AI state for one customer.
router.get('/conversations/by-customer/:customerId', readLimiter, authRequired, tenantContext, OPERATORS, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.customerId)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ conversation: null, agent: null });
    const params = [req.auth.tenantId, req.params.customerId];
    const scope = req.scope.customerClause(params);
    const { rows: crow } = await req.db.query(
      `SELECT id FROM anvatrix.customers c WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL${scope ? ` AND ${scope}` : ''}`,
      params,
    );
    if (!crow.length) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `SELECT v.id, v.channel, v.state, v.state_reason, v.state_changed_at, v.resume_at, v.last_ai_reply_at, v.ai_reply_count, v.agent_id, a.name AS agent_name, a.enabled AS agent_enabled
         FROM anvatrix.ai_conversations v LEFT JOIN anvatrix.ai_agents a ON a.id = v.agent_id AND a.tenant_id = v.tenant_id
        WHERE v.tenant_id = $1 AND v.customer_id = $2 AND v.channel = 'whatsapp'
        ORDER BY v.updated_at DESC LIMIT 1`,
      [req.auth.tenantId, req.params.customerId],
    );
    const bound = await aiAgents.resolveAgent(req.auth.tenantId, 'whatsapp', null);
    return res.json({ conversation: rows[0] || null, agent: bound ? { id: bound.id, name: bound.name } : null });
  } catch (e) { return next(e); }
});

router.post('/conversations/:id/state', writeLimiter, authRequired, tenantContext, OPERATORS, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = stateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const { state, resume_in_minutes: resumeIn } = parsed.data;
    const resumeAt = state === 'human' && resumeIn ? new Date(Date.now() + resumeIn * 60000) : null;
    const params = [req.auth.tenantId, req.params.id, state, `manual:${req.auth.role}`, req.auth.userId, resumeAt];
    const customerScope = req.scope.customerClause(params, { assignedCol: 'c.assigned_agent_id', branchCol: 'c.branch_id' });
    const r = await req.db.query(
      `UPDATE anvatrix.ai_conversations v
          SET state = $3, state_reason = $4, state_changed_at = now(), state_changed_by = $5, resume_at = $6, updated_at = now()
        WHERE v.tenant_id = $1 AND v.id = $2
          ${customerScope ? `AND (v.customer_id IS NULL OR EXISTS (SELECT 1 FROM anvatrix.customers c WHERE c.tenant_id = v.tenant_id AND c.id = v.customer_id AND ${customerScope}))` : ''}
        RETURNING id, state, state_reason, resume_at`,
      params,
    );
    if (!r.rowCount) return res.status(404).json({ error: 'not_found' });
    return res.json({ conversation: r.rows[0] });
  } catch (e) { return next(e); }
});

// Create-or-set the WhatsApp conversation state for a customer directly from the thread UI.
router.post('/conversations/by-customer/:customerId/state', writeLimiter, authRequired, tenantContext, OPERATORS, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.customerId)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = stateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const params = [req.auth.tenantId, req.params.customerId];
    const scope = req.scope.customerClause(params);
    const { rows: crow } = await req.db.query(
      `SELECT id, phone_e164 FROM anvatrix.customers c WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL${scope ? ` AND ${scope}` : ''}`,
      params,
    );
    if (!crow.length) return res.status(404).json({ error: 'not_found' });
    if (!crow[0].phone_e164) return res.status(422).json({ error: 'no_phone' });
    const { state, resume_in_minutes: resumeIn } = parsed.data;
    const resumeAt = state === 'human' && resumeIn ? new Date(Date.now() + resumeIn * 60000) : null;
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.ai_conversations (tenant_id, channel, thread_key, customer_id, state, state_reason, state_changed_by, resume_at)
       VALUES ($1, 'whatsapp', $2, $3, $4, $5, $6, $7)
       ON CONFLICT (tenant_id, channel, thread_key) DO UPDATE
         SET state = EXCLUDED.state, state_reason = EXCLUDED.state_reason, state_changed_at = now(), state_changed_by = EXCLUDED.state_changed_by,
             resume_at = EXCLUDED.resume_at, customer_id = COALESCE(anvatrix.ai_conversations.customer_id, EXCLUDED.customer_id), updated_at = now()
       RETURNING id, state, state_reason, resume_at`,
      [req.auth.tenantId, crow[0].phone_e164, req.params.customerId, state, `manual:${req.auth.role}`, req.auth.userId, resumeAt],
    );
    return res.json({ conversation: rows[0] });
  } catch (e) { return next(e); }
});

// The social inbox reads / sets the AI state for one Facebook / Instagram thread.
router.get('/conversations/by-thread/:threadId', readLimiter, authRequired, tenantContext, OPERATORS, socialOperator, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.threadId)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.json({ conversation: null, agent: null });
    const tparams = [req.auth.tenantId, req.params.threadId];
    const tscope = threadScope(req, tparams, 't');
    const { rows: trow } = await req.db.query(
      `SELECT t.id, t.platform, t.context->>'account_external_id' AS account_external_id FROM anvatrix.social_threads t WHERE t.tenant_id = $1 AND t.id = $2${tscope ? ` AND ${tscope}` : ''}`,
      tparams,
    );
    if (!trow.length) return res.status(404).json({ error: 'not_found' });
    const thread = trow[0];
    const { rows } = await req.db.query(
      `SELECT v.id, v.channel, v.state, v.state_reason, v.state_changed_at, v.resume_at, v.last_ai_reply_at, v.ai_reply_count, v.agent_id, a.name AS agent_name, a.enabled AS agent_enabled
         FROM anvatrix.ai_conversations v LEFT JOIN anvatrix.ai_agents a ON a.id = v.agent_id AND a.tenant_id = v.tenant_id
        WHERE v.tenant_id = $1 AND v.channel = $2 AND v.thread_key = $3`,
      [req.auth.tenantId, thread.platform, String(thread.id)],
    );
    const bound = await aiAgents.resolveAgent(req.auth.tenantId, thread.platform, thread.account_external_id);
    return res.json({ conversation: rows[0] || null, agent: bound ? { id: bound.id, name: bound.name } : null });
  } catch (e) { return next(e); }
});

router.post('/conversations/by-thread/:threadId/state', writeLimiter, authRequired, tenantContext, OPERATORS, socialOperator, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.threadId)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = stateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await aiAgents.tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const tparams = [req.auth.tenantId, req.params.threadId];
    const tscope = threadScope(req, tparams, 't');
    const { rows: trow } = await req.db.query(
      `SELECT t.id, t.platform, t.customer_id FROM anvatrix.social_threads t WHERE t.tenant_id = $1 AND t.id = $2${tscope ? ` AND ${tscope}` : ''}`,
      tparams,
    );
    if (!trow.length) return res.status(404).json({ error: 'not_found' });
    const thread = trow[0];
    const { state, resume_in_minutes: resumeIn } = parsed.data;
    const resumeAt = state === 'human' && resumeIn ? new Date(Date.now() + resumeIn * 60000) : null;
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.ai_conversations (tenant_id, channel, thread_key, customer_id, state, state_reason, state_changed_by, resume_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
       ON CONFLICT (tenant_id, channel, thread_key) DO UPDATE
         SET state = EXCLUDED.state, state_reason = EXCLUDED.state_reason, state_changed_at = now(), state_changed_by = EXCLUDED.state_changed_by,
             resume_at = EXCLUDED.resume_at, customer_id = COALESCE(anvatrix.ai_conversations.customer_id, EXCLUDED.customer_id), updated_at = now()
       RETURNING id, state, state_reason, resume_at`,
      [req.auth.tenantId, thread.platform, String(thread.id), thread.customer_id || null, state, `manual:${req.auth.role}`, req.auth.userId, resumeAt],
    );
    return res.json({ conversation: rows[0] });
  } catch (e) { return next(e); }
});



module.exports = { router, priceFor };
