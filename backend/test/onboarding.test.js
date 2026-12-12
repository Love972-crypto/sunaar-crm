// ============================================================================
// Day 40 T1/T2 — onboarding progress API (HTTP vs live Neon, zztonb tenants).
// SELF-SKIPS if anvatrix.tenant_onboarding_progress doesn't exist yet — so `npm test`
// stays green before Vipin runs the migration. Provisions throwaway tenants via
// provisionTenant() + mints access tokens to exercise the real authRequired+tenantContext
// (RLS-scoped) route chain.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { provisionTenant } = require('../src/services/provisionTenant');
const { signAccessToken } = require('../src/middleware/auth');
const { REAL_ESTATE_CONFIG } = require('../src/services/templates');

const PREFIX = 'zztonb'; // stable fixture prefix — sweep ALL of it (see sweep()), not just this run
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const MARK = `${PREFIX}${RUN}`;
const SKIP = 'anvatrix.tenant_onboarding_progress not migrated yet — run: npm run migrate && npm run migrate:rls';
let tableReady = false;
let server;
let BASE;

async function sweep() {
  // Prefix-WIDE (zztonb%), not just this run's MARK: an interrupted run skips its `after`
  // sweep and orphans zztonb%% tenants + tenant_onboarding_progress rows. Those accumulate and
  // eventually FK-violate the tenants delete (tenant_onboarding_progress_tenant_id_fkey). Clearing
  // the whole prefix at `before` time (like whatsappPolicy.test.js) keeps the suite self-healing.
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  const tables = [
    'refresh_tokens', 'customer_stage_transitions', 'customer_sources', 'customers',
    'pipeline_stages', 'pipelines', 'tenant_subscriptions', 'users', 'branches',
  ];
  if (tableReady) tables.unshift('tenant_onboarding_progress'); // FK child of tenants → before it
  for (const tbl of tables) {
    await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant(suffix) {
  const { user } = await provisionTenant(adminPool, {
    company: `${MARK} ${suffix} co`,
    billingEmail: `${MARK}-${suffix}@x.invalid`,
    industryKey: 'real_estate',
    planKey: 'free',
    branchCity: 'Bengaluru',
    branchState: '29',
    admin: { name: 'Owner', mobile: '9876500000', email: `${MARK}-${suffix}@x.invalid`, passwordHash: 'x' },
  });
  return { user, token: signAccessToken(user) };
}

async function api(method, path, token, body) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.tenant_onboarding_progress') AS t`)).rows[0].t;
  if (!tableReady) return; // tests self-skip; nothing to set up
  await sweep();
  await adminPool.query(
    `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
          VALUES ('real_estate', 'Real Estate', 1, $1, TRUE)
     ON CONFLICT (key) DO UPDATE SET config = EXCLUDED.config, is_active = TRUE`,
    [JSON.stringify(REAL_ESTATE_CONFIG)]
  );
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Day 40 — onboarding progress API', () => {
  it('GET /progress returns zero-state for a fresh tenant (never 404s)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const { token } = await mkTenant('a');
    const res = await api('GET', '/v1/onboarding/progress', token);
    assert.equal(res.status, 200);
    assert.deepEqual(res.json.progress, {
      welcome_seen: false, invite_team: false, import_leads: false, wa_template: false, tour_completed: false,
    });
  });

  it('PATCH marks a step; tour_completed stamps completion; earlier steps persist', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const { token } = await mkTenant('b');
    let res = await api('PATCH', '/v1/onboarding/progress', token, { step: 'invite_team' });
    assert.equal(res.status, 200);
    assert.equal(res.json.progress.invite_team, true);
    assert.equal(res.json.progress.tour_completed, false);

    res = await api('PATCH', '/v1/onboarding/progress', token, { step: 'tour_completed' });
    assert.equal(res.status, 200);
    assert.equal(res.json.progress.tour_completed, true);
    assert.equal(res.json.progress.invite_team, true);
  });

  it('rejects an unknown step with 400 (no arbitrary column writes)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const { token } = await mkTenant('c');
    assert.equal((await api('PATCH', '/v1/onboarding/progress', token, { step: 'updated_at' })).status, 400);
  });

  it('is tenant-isolated: tenant B never sees tenant A\'s progress', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const a = await mkTenant('iso-a');
    const b = await mkTenant('iso-b');
    await api('PATCH', '/v1/onboarding/progress', a.token, { step: 'welcome_seen' });
    const res = await api('GET', '/v1/onboarding/progress', b.token);
    assert.equal(res.status, 200);
    assert.equal(res.json.progress.welcome_seen, false); // B's own zero-state, not A's true
  });

  it('requires auth (401 without a token)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/onboarding/progress', null)).status, 401);
  });
});
