// ============================================================================
// Day 40 T3 — E2E happy path (HTTP vs live Neon, zze2eday40 tenants).
// Chains the real flow per locked decision D11: self-serve provision (real_estate
// Free + loan_dsa Starter) → complete onboarding → create the first lead; plus
// Edu-tech proven at the TEMPLATE level only (self-serve still 400s — DPDP).
// SELF-SKIPS until tenant_onboarding_progress is migrated so `npm test` stays green.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { applyTemplate, TEMPLATE_CATALOG } = require('../src/services/templates');

const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const MARK = `zze2eday40${RUN}`;
const SKIP = 'anvatrix.tenant_onboarding_progress not migrated yet — run: npm run migrate && npm run migrate:rls';
let tableReady = false;
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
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

async function seedVerifiedOtp(email) {
  await adminPool.query(
    `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at, used_at)
          VALUES ($1, 'x', now() + interval '10 minutes', now())`,
    [email]
  );
}

function provBody(suffix, over) {
  return {
    company: `${MARK} ${suffix} co`,
    city: 'Bengaluru',
    state_code: '29',
    name: 'Owner',
    mobile: '9876500000',
    email: `${MARK}-${suffix}@x.invalid`,
    password: 'secret12',
    industry_key: 'real_estate',
    plan_key: 'free',
    grievance_officer_name: 'Grievance Officer',
    grievance_officer_email: `${MARK}-grievance@x.invalid`,
    terms_accepted: true,
    data_authority_confirmed: true,
    ...(over || {}),
  };
}

// PATCH all 4 steps + tour_completed with the tenant's own token. Returns the final response.
async function completeOnboarding(token) {
  for (const step of ['welcome_seen', 'invite_team', 'import_leads', 'wa_template']) {
    await api('PATCH', '/v1/onboarding/progress', { token, body: { step } });
  }
  return api('PATCH', '/v1/onboarding/progress', { token, body: { step: 'tour_completed' } });
}

// applyTemplate owns NO txn (its advisory lock needs one) — the caller wraps it.
async function applyOnce(opts) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const r = await applyTemplate(client, opts);
    await client.query('COMMIT');
    return r;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

async function mkBareTenant(suffix) {
  const slug = `${MARK}-bare-${suffix}`;
  return (
    await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, 'E2E bare', $2) RETURNING id`,
      [slug, `${slug}@x.invalid`]
    )
  ).rows[0].id;
}

async function sweep() {
  const like = [`${MARK}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  const tables = [
    'refresh_tokens', 'customer_stage_transitions', 'customer_sources', 'customers',
    'pipeline_stages', 'pipelines', 'tenant_subscriptions', 'users', 'branches',
  ];
  if (tableReady) tables.unshift('tenant_onboarding_progress');
  for (const tbl of tables) {
    await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
  await adminPool.query('DELETE FROM anvatrix.otp_verifications WHERE email LIKE $1', like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.tenant_onboarding_progress') AS t`)).rows[0].t;
  if (!tableReady) return; // tests self-skip; nothing to set up
  await sweep();
  for (const tpl of TEMPLATE_CATALOG) {
    await adminPool.query(
      `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
            VALUES ($1, $2, $3, $4, TRUE)
       ON CONFLICT (key) DO UPDATE SET name = EXCLUDED.name, version = EXCLUDED.version,
                                       config = EXCLUDED.config, is_active = TRUE`,
      [tpl.key, tpl.name, tpl.version, JSON.stringify(tpl.config)]
    );
  }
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

describe('Day 40 — E2E signup → onboarding → first lead', () => {
  it('real_estate (Free): provision → complete onboarding → create first lead', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const b = provBody('re');
    await seedVerifiedOtp(b.email);
    const prov = await api('POST', '/auth/provision', { body: b });
    assert.equal(prov.status, 200);
    const token = prov.json.access_token;
    assert.ok(token, 'provision returns an access token (auto-login)');

    const done = await completeOnboarding(token);
    assert.equal(done.status, 200);
    assert.equal(done.json.progress.tour_completed, true);

    const lead = await api('POST', '/v1/customers', { token, body: { name: 'First Lead' } });
    assert.equal(lead.status, 201);
    assert.ok(lead.json.customer.id, 'the first lead is created');
  });

  it('loan_dsa (Starter trial): provision seeds the 8-stage pipeline → onboarding → first lead', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const b = provBody('loan', { industry_key: 'loan_dsa', plan_key: 'starter' });
    await seedVerifiedOtp(b.email);
    const prov = await api('POST', '/auth/provision', { body: b });
    assert.equal(prov.status, 200);
    const token = prov.json.access_token;
    const tid = prov.json.user.tenant_id;

    // NEW coverage: a loan_dsa self-serve signup applies its template (8 stages) end-to-end.
    const stages = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.pipeline_stages WHERE tenant_id = $1`, [tid])).rows[0].n;
    assert.equal(stages, 8);

    const done = await completeOnboarding(token);
    assert.equal(done.json.progress.tour_completed, true);

    const lead = await api('POST', '/v1/customers', { token, body: { name: 'First DSA Lead' } });
    assert.equal(lead.status, 201);
  });

  it('edutech: self-serve now provisions (enabled 2026-06-16) + the template applies', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    // edutech enabled in the self-serve enum 2026-06-16 (owner decision; DPDP §10.2.1
    // parental-consent UX still pending — accepted risk).
    const b = provBody('edu', { industry_key: 'edutech' });
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', { body: b });
    assert.equal(res.status, 200);
    const tid = res.json.user.tenant_id;

    // edutech is now in the self-serve enum: provisioning succeeds (200) and applies the
    // template's pipeline + 8 stages. Like every self-serve signup it's a CLEAN start —
    // provisionTenant runs applyTemplate with includeSampleData:false, so NO demo leads seed.
    const n = async (tbl) => (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.${tbl} WHERE tenant_id = $1`, [tid])).rows[0].n;
    assert.equal(await n('pipeline_stages'), 8);
    assert.equal(await n('customers'), 0); // clean workspace — no sample leads on a real signup
  });
});
