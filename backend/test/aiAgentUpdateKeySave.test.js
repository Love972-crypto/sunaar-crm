'use strict';
// ============================================================================
// 14-Sep-2026 — PUT /v1/ai-agents/:id with the body the app ACTUALLY sends (provider + model on every
// save) plus a freshly pasted key. The route used to add `last_error = NULL` twice, Postgres rejected
// the UPDATE ("multiple assignments to same column"), and pasting a key or token into an existing agent
// always failed with a 500 — seen live while pointing an agent at a self-hosted Ollama.
//
// DB-free: auth + tenantContext are swapped for fakes before the router loads, and the fake client
// refuses a duplicated column exactly like Postgres does, so no live database is needed.
// ============================================================================

process.env.DB_ENCRYPTION_KEY = process.env.DB_ENCRYPTION_KEY
  || '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');

const TENANT_ID = '30000000-0000-4000-8000-000000000001';
const USER_ID = '30000000-0000-4000-8000-000000000002';
const AGENT_ID = '30000000-0000-4000-8000-000000000003';

const auth = require('../src/middleware/auth');
const tenantCtx = require('../src/middleware/tenantContext');

let currentDb = null;
auth.authRequired = (req, _res, next) => { req.auth = { tenantId: TENANT_ID, userId: USER_ID, role: 'admin' }; next(); };
auth.requireRole = () => (_req, _res, next) => next();
tenantCtx.tenantContext = (req, _res, next) => { req.db = currentDb; next(); };

const aiAgents = require('../src/services/aiAgents');
const { router } = require('../src/routes/aiAgents');

// Every column the UPDATE assigns, in order. A repeat is what Postgres refuses.
function assignedColumns(sql) {
  const set = /SET (.*) WHERE tenant_id = \$1 AND id = \$2/s.exec(sql);
  assert.ok(set, `not an agent UPDATE: ${sql}`);
  return set[1].split(', ').map((s) => s.split(' = ')[0].trim());
}

function fakeDb(existing) {
  const state = { updates: [] };
  const client = {
    async query(sql, params = []) {
      const text = String(sql).replace(/\s+/g, ' ').trim();
      if (text.includes('FROM anvatrix.tenant_subscriptions')) return { rows: [{ code: 'test', limits: {}, features: {} }] };
      if (text.includes('FROM anvatrix.ai_agents a WHERE a.tenant_id = $1 AND a.id = $2')) {
        return { rows: [{ ...existing, channels: [] }] };
      }
      if (text.startsWith('UPDATE anvatrix.ai_agents SET')) {
        const cols = assignedColumns(text);
        const seen = new Set();
        for (const c of cols) {
          if (seen.has(c)) {
            const e = new Error(`multiple assignments to same column "${c}"`);
            e.code = '42601';
            throw e;
          }
          seen.add(c);
        }
        state.updates.push({ text, params, cols });
        return { rows: [], rowCount: 1 };
      }
      if (text.startsWith('DELETE FROM anvatrix.ai_agent_channels')) return { rows: [], rowCount: 0 };
      if (text.startsWith('INSERT INTO anvatrix.ai_agent_channels')) return { rows: [], rowCount: 1 };
      throw new Error(`unexpected query: ${text}`);
    },
  };
  return { state, client };
}

// The exact key set app/lib/pages/app/ai_agents_page.dart `_body()` sends.
function appBody(overrides = {}) {
  return {
    name: 'Sunaar assistant',
    business_name: 'Sunaar The Jeweller',
    enabled: false,
    provider: 'ollama',
    model: 'qwen3:30b-a3b-instruct-2507-q4_K_M',
    base_url: 'https://ollama.example.com',
    instructions: 'Reply warmly and briefly.',
    tone: 'friendly',
    language: 'auto',
    disclosure_enabled: true,
    disclosure_text: null,
    handoff_enabled: true,
    handoff_keywords: ['human', 'agent'],
    handoff_message: null,
    temperature: 0.4,
    max_output_tokens: 400,
    max_context_messages: 20,
    daily_token_cap: null,
    monthly_token_cap: null,
    monthly_cost_cap_inr: null,
    max_replies_per_day: 40,
    reply_cooldown_seconds: 2,
    human_pause_minutes: 120,
    faq_direct_answer: true,
    capture_fields: [],
    template_actions: [],
    channels: [{ channel: 'whatsapp' }],
    ...overrides,
  };
}

let server;
let BASE;

before(async () => {
  const app = express();
  app.use(express.json());
  app.use('/v1/ai-agents', router);
  // eslint-disable-next-line no-unused-vars
  app.use((err, _req, res, _next) => res.status(500).json({ error: 'internal_error', message: err.message }));
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  if (server) await new Promise((r) => server.close(r));
});

function quietAgentService(t) {
  t.mock.method(aiAgents, 'tablesReady', async () => true);
  t.mock.method(aiAgents, 'actionColumnsReady', async () => true);
  t.mock.method(aiAgents, 'withAgentCols', async (db, run) => run('a.*'));
  t.mock.method(aiAgents, 'encryptSecret', (v) => (v ? `enc:${v.length}` : null));
  t.mock.method(aiAgents, 'invalidate', () => {});
}

async function put(body) {
  const res = await fetch(`${BASE}/v1/ai-agents/${AGENT_ID}`, {
    method: 'PUT', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
  });
  return { status: res.status, json: await res.json() };
}

describe('PUT /v1/ai-agents/:id — saving the app body with a key', { concurrency: false }, () => {
  it('pasting a key into an existing agent saves (last_error is reset once, not twice)', async (t) => {
    quietAgentService(t);
    const db = fakeDb({ id: AGENT_ID, tenant_id: TENANT_ID, provider: 'ollama', base_url: 'https://ollama.example.com', model: 'old-model' });
    currentDb = db.client;

    const res = await put(appBody({ api_key: 'a'.repeat(64) }));

    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(db.state.updates.length, 1);
    const { cols } = db.state.updates[0];
    assert.equal(cols.filter((c) => c === 'last_error').length, 1);
    assert.ok(cols.includes('api_key_enc'), 'the new key is stored');
    assert.ok(cols.includes('last_validated_at'), 'the old validation stamp is dropped with the old key');
  });

  it('switching provider without a key still clears the stale key and resets last_error once', async (t) => {
    quietAgentService(t);
    const db = fakeDb({ id: AGENT_ID, tenant_id: TENANT_ID, provider: 'openrouter', base_url: null, model: 'anthropic/claude-sonnet-4.5' });
    currentDb = db.client;

    const res = await put(appBody());

    assert.equal(res.status, 200, JSON.stringify(res.json));
    const { cols, text } = db.state.updates[0];
    assert.equal(cols.filter((c) => c === 'last_error').length, 1);
    assert.match(text, /api_key_enc = NULL/, 'a key never follows the agent to a new provider');
  });
});
