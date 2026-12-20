// ============================================================================
// Lead routing rules by source (20-Dec-2026) — integration tests.
// ============================================================================
// "Leads from <source> go to these people": tenants.settings.lead_source_routing, read FIRST by
// services/leadRouter.assignLead and edited through GET/PUT /v1/settings/lead-routing.
// Drives the REAL Express app + the real router against the database (RLS roles active).
//
// Locks:
//   • a source WITH a rule → one of the named people (fewest leads today, then listed order);
//   • a source WITHOUT a rule, an unknown source, or a rule whose people are all inactive →
//     exactly the pre-existing auto-assignment (unchanged);
//   • only admin-tier may read/write; unknown sources and non-CRM / other-tenant users are refused.
//
// Also locks the two bulk-assign additions the same change brought (POST /v1/customers/bulk-assign):
//   • split_evenly → the batch itself is shared equally (default still levels the whole book);
//   • import_run_id → the still-unowned leads of one import run.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const leadRouter = require('../src/services/leadRouter');

const PREFIX = 'zzlr-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {};
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(id, tenantId, role) {
  return signAccessToken({
    id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
  });
}

// tenantContext COMMITs on the response 'finish' event — a read issued straight after a PUT can
// beat it. Poll until the stored rule is what the PUT returned (mirrors settings.test.js).
async function storedRules(tenantId, expected) {
  for (let i = 0; i < 40; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await adminPool.query(
      `SELECT settings -> 'lead_source_routing' AS r FROM anvatrix.tenants WHERE id = $1`, [tenantId]);
    const got = rows[0] ? rows[0].r : null;
    if (JSON.stringify(got) === JSON.stringify(expected)) return got;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, 25));
  }
  return undefined;
}

async function setRules(tenantId, rules) {
  await adminPool.query(
    `UPDATE anvatrix.tenants
        SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{lead_source_routing}', $2::jsonb, true)
      WHERE id = $1`,
    [tenantId, JSON.stringify(rules)]);
}

async function giveLeads(tenantId, agentId, n) {
  for (let i = 0; i < n; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id) VALUES ($1,$2,$3)`,
      [tenantId, `${PREFIX}lead-${RUN}-${agentId.slice(0, 4)}-${i}-${Math.random().toString(36).slice(2, 6)}`, agentId]);
  }
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // bulk-assign writes one "N leads assigned to you" notification per recipient (+ its events).
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();

  const mkTenant = async (label) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZLR ${label}`, `${PREFIX}${RUN}-${label}@zzlr.invalid`, 'real_estate'],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  let n = 0;
  const mkUser = async (tenantId, role, label, { crm = true, active = true } = {}) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users
         (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_crm_user, is_active)
       VALUES ($1,$2,$3,$4,$5,$6,TRUE,$7,$8) RETURNING id`,
      [tenantId, role, label, `97000${String(n).padStart(5, '0')}`,
        `${PREFIX}${RUN}-${label}@zzlr.invalid`, FAKE_HASH, crm, active],
    )).rows[0].id;
  };
  // superA is created FIRST → it is the tenant's "first super_admin" last-resort owner.
  ids.superA = await mkUser(ids.tenantA, 'super_admin', 'superA');
  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA');
  ids.riya = await mkUser(ids.tenantA, 'user', 'riya');
  ids.karan = await mkUser(ids.tenantA, 'user', 'karan');
  ids.gone = await mkUser(ids.tenantA, 'user', 'gone', { active: false });
  ids.hrOnly = await mkUser(ids.tenantA, 'user', 'hrOnly', { crm: false });
  ids.otherTenant = await mkUser(ids.tenantB, 'user', 'otherTenant');

  tokens.superA = mintToken(ids.superA, ids.tenantA, 'super_admin');
  tokens.adminA = mintToken(ids.adminA, ids.tenantA, 'admin');
  tokens.riya = mintToken(ids.riya, ids.tenantA, 'user');

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    // The last request's txn COMMITs on the response 'finish' event — let it land before sweeping.
    await new Promise((r) => setTimeout(r, 300));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('leadRouter.assignLead — source rule', { concurrency: false }, () => {
  it('no rule at all → the pre-existing assignment (unchanged)', async () => {
    const withSource = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, city: null, source: 'web_form' });
    const without = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, city: null });
    assert.deepEqual(withSource, without, 'a source with no rule changes nothing');
    assert.equal(without.agentId, ids.superA, 'branch-less test tenant → last-resort first super_admin');
  });

  it('a rule for the source → that person, whatever the normal router would pick', async () => {
    await setRules(ids.tenantA, { web_form: [ids.riya] });
    const r = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, city: null, source: 'web_form' });
    assert.equal(r.agentId, ids.riya);
  });

  it('other sources, an unknown source and a missing source keep the normal assignment', async () => {
    for (const source of ['fb_lead_ads', 'whatsapp_inbound', 'not_a_source', null, undefined]) {
      // eslint-disable-next-line no-await-in-loop
      const r = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, city: null, source });
      assert.equal(r.agentId, ids.superA, `source=${source}`);
    }
  });

  it('several people → fewest leads today first, then the order the owner listed them', async () => {
    await setRules(ids.tenantA, { web_form: [ids.karan, ids.riya] });
    const tie = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(tie.agentId, ids.karan, 'level → first listed');

    await giveLeads(ids.tenantA, ids.karan, 2);
    const lighter = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(lighter.agentId, ids.riya, 'karan now holds more → riya');

    await giveLeads(ids.tenantA, ids.riya, 3);
    const back = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(back.agentId, ids.karan, 'riya now holds more → karan');
  });

  it('inactive / non-CRM / other-tenant people in a rule are skipped; none usable → normal assignment', async () => {
    await setRules(ids.tenantA, { web_form: [ids.gone, ids.hrOnly, ids.otherTenant, ids.riya] });
    const r = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(r.agentId, ids.riya, 'the only usable person named');

    await setRules(ids.tenantA, { web_form: [ids.gone, ids.hrOnly, ids.otherTenant, 'not-a-uuid'] });
    const fallback = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(fallback.agentId, ids.superA, 'nobody usable → the normal router');
  });

  it("one workspace's rule never applies to another workspace", async () => {
    await setRules(ids.tenantA, { web_form: [ids.riya] });
    const b = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantB, source: 'web_form' });
    assert.notEqual(b.agentId, ids.riya);
  });
});

describe('GET/PUT /v1/settings/lead-routing', { concurrency: false }, () => {
  it('lists every routable source with its rule (empty when unset)', async () => {
    await setRules(ids.tenantA, {});
    const r = await api('GET', '/v1/settings/lead-routing', { token: tokens.superA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const keys = r.json.lead_routing.sources.map((s) => s.key);
    assert.deepEqual(keys, ['web_form', 'webhook', 'fb_lead_ads', 'whatsapp_inbound', 'google_sheets']);
    for (const key of keys) assert.deepEqual(r.json.lead_routing.rules[key], []);
  });

  it('owner and admin can save; the rule is stored and then drives the router', async () => {
    const put = await api('PUT', '/v1/settings/lead-routing', {
      token: tokens.superA, body: { rules: { web_form: [ids.riya, ids.riya], fb_lead_ads: [ids.karan, ids.riya], webhook: [] } },
    });
    assert.equal(put.status, 200, JSON.stringify(put.json));
    assert.deepEqual(put.json.lead_routing.rules.web_form, [{ id: ids.riya, name: 'riya', usable: true }]);
    assert.deepEqual(put.json.lead_routing.rules.fb_lead_ads.map((p) => p.id), [ids.karan, ids.riya]);
    assert.deepEqual(put.json.lead_routing.rules.webhook, []);
    // De-duplicated, and an empty list stores no rule for that source.
    const stored = await storedRules(ids.tenantA, { web_form: [ids.riya], fb_lead_ads: [ids.karan, ids.riya] });
    assert.ok(stored, 'the rule set is persisted');

    const routed = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(routed.agentId, ids.riya);

    const byAdmin = await api('PUT', '/v1/settings/lead-routing', { token: tokens.adminA, body: { rules: {} } });
    assert.equal(byAdmin.status, 200, JSON.stringify(byAdmin.json));
    assert.ok(await storedRules(ids.tenantA, {}), 'an empty rule set clears every rule');
    const cleared = await leadRouter.assignLead(adminPool, { tenantId: ids.tenantA, source: 'web_form' });
    assert.equal(cleared.agentId, ids.superA, 'rule removed → normal assignment again');
  });

  it('other workspace settings are untouched by a save', async () => {
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = settings || '{"timezone":"Asia/Dubai"}'::jsonb WHERE id = $1`, [ids.tenantA]);
    const put = await api('PUT', '/v1/settings/lead-routing', { token: tokens.superA, body: { rules: { web_form: [ids.karan] } } });
    assert.equal(put.status, 200, JSON.stringify(put.json));
    assert.ok(await storedRules(ids.tenantA, { web_form: [ids.karan] }));
    const { rows } = await adminPool.query(`SELECT settings ->> 'timezone' AS tz FROM anvatrix.tenants WHERE id = $1`, [ids.tenantA]);
    assert.equal(rows[0].tz, 'Asia/Dubai');
  });

  it('refuses unknown sources, non-CRM / inactive / other-tenant people and malformed bodies', async () => {
    const bad = [
      { rules: { carrier_pigeon: [ids.riya] } },
      { rules: { web_form: [ids.hrOnly] } },
      { rules: { web_form: [ids.gone] } },
      { rules: { web_form: [ids.otherTenant] } },
      { rules: { web_form: ['not-a-uuid'] } },
      { rules: { web_form: ids.riya } },
      { nope: true },
      {},
    ];
    for (const body of bad) {
      // eslint-disable-next-line no-await-in-loop
      const r = await api('PUT', '/v1/settings/lead-routing', { token: tokens.superA, body });
      assert.equal(r.status, 400, `${JSON.stringify(body)} → ${JSON.stringify(r.json)}`);
    }
    assert.ok(await storedRules(ids.tenantA, { web_form: [ids.karan] }), 'a refused save changes nothing');
  });

  it('a person who is later deactivated stays listed as not usable', async () => {
    await setRules(ids.tenantA, { web_form: [ids.gone, ids.riya] });
    const r = await api('GET', '/v1/settings/lead-routing', { token: tokens.adminA });
    assert.deepEqual(r.json.lead_routing.rules.web_form, [
      { id: ids.gone, name: 'gone', usable: false },
      { id: ids.riya, name: 'riya', usable: true },
    ]);
  });

  it('a plain member can neither read nor write; no token → 401', async () => {
    assert.equal((await api('GET', '/v1/settings/lead-routing', { token: tokens.riya })).status, 403);
    assert.equal((await api('PUT', '/v1/settings/lead-routing', { token: tokens.riya, body: { rules: {} } })).status, 403);
    assert.equal((await api('GET', '/v1/settings/lead-routing')).status, 401);
  });
});

describe('POST /v1/customers/bulk-assign — split_evenly + import_run_id', { concurrency: false }, () => {
  const mkLeads = async (n, { agentId = null, importRunId = null } = {}) => {
    const out = [];
    for (let i = 0; i < n; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const { rows } = await adminPool.query(
        `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id, import_run_id)
         VALUES ($1,$2,$3,$4) RETURNING id`,
        [ids.tenantA, `${PREFIX}bulk-${RUN}-${Math.random().toString(36).slice(2, 8)}`, agentId, importRunId]);
      out.push(rows[0].id);
    }
    return out;
  };
  const held = async (agentId) => (await adminPool.query(
    `SELECT COUNT(*)::int AS n FROM anvatrix.customers
      WHERE tenant_id = $1 AND assigned_agent_id = $2 AND deleted_at IS NULL`, [ids.tenantA, agentId])).rows[0].n;
  const counts = (json) => Object.fromEntries(json.per_agent.map((p) => [p.user_id, p.count]));

  it('split_evenly shares the batch equally, whatever each person already holds', async () => {
    // Make the book lopsided: riya carries 6 more than karan.
    await mkLeads(6, { agentId: ids.riya });
    const before = { riya: await held(ids.riya), karan: await held(ids.karan) };
    assert.ok(before.riya - before.karan >= 4, 'riya holds clearly more');

    const batch = await mkLeads(4);
    const r = await api('POST', '/v1/customers/bulk-assign', {
      token: tokens.superA, body: { customer_ids: batch, agent_ids: [ids.riya, ids.karan], split_evenly: true },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.assigned, 4);
    assert.deepEqual(counts(r.json), { [ids.riya]: 2, [ids.karan]: 2 });
  });

  it('without split_evenly the whole book is levelled, exactly as before', async () => {
    const batch = await mkLeads(4);
    const r = await api('POST', '/v1/customers/bulk-assign', {
      token: tokens.superA, body: { customer_ids: batch, agent_ids: [ids.riya, ids.karan] },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(counts(r.json), { [ids.karan]: 4 }, 'all four go to the lighter book');
  });

  it('import_run_id moves only that run\'s still-unowned leads', async () => {
    const run = '30000000-0000-4000-8000-0000000000aa';
    const fresh = await mkLeads(3, { importRunId: run });
    const merged = await mkLeads(1, { importRunId: run, agentId: ids.riya });
    const stranger = await mkLeads(1); // unassigned, but not from this run

    const r = await api('POST', '/v1/customers/bulk-assign', {
      token: tokens.adminA, body: { import_run_id: run, agent_ids: [ids.karan] },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.assigned, 3);

    const owner = async (id) => (await adminPool.query(
      `SELECT assigned_agent_id AS a FROM anvatrix.customers WHERE id = $1`, [id])).rows[0].a;
    let moved = null;
    for (let i = 0; i < 40 && moved !== ids.karan; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      moved = await owner(fresh[0]);
      // eslint-disable-next-line no-await-in-loop
      if (moved !== ids.karan) await new Promise((res) => setTimeout(res, 25));
    }
    for (const id of fresh) assert.equal(await owner(id), ids.karan); // eslint-disable-line no-await-in-loop
    assert.equal(await owner(merged[0]), ids.riya, 'an already-owned lead keeps its owner');
    assert.equal(await owner(stranger[0]), null, 'a lead from outside the run is untouched');

    const again = await api('POST', '/v1/customers/bulk-assign', {
      token: tokens.adminA, body: { import_run_id: run, agent_ids: [ids.karan] },
    });
    assert.equal(again.json.assigned, 0, 'nothing left to move');
  });

  it('still refuses a body that names no leads, and a plain member', async () => {
    const none = await api('POST', '/v1/customers/bulk-assign', { token: tokens.superA, body: { agent_ids: [ids.karan] } });
    assert.equal(none.status, 400);
    const member = await api('POST', '/v1/customers/bulk-assign', {
      token: tokens.riya, body: { import_run_id: '30000000-0000-4000-8000-0000000000aa', agent_ids: [ids.karan] },
    });
    assert.equal(member.status, 403);
  });
});
