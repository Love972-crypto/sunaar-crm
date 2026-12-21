// ============================================================================
// Day 107 (§7.8) — lead.assigned producer + centralized dispatch, end-to-end.
// ============================================================================
// The T5 acceptance test: PATCH /v1/customers/:id changing the assignee must write a
// durable in-app `lead.assigned` notification for the NEW assignee (the contractual
// deliverable — the FCM push itself is post-commit best-effort, verified on a real device).
//
// Runs against the LIVE Neon DB, safe by construction: ONLY creates rows under the
// `zz9test-` prefix (disjoint from zztest-/zz2test-/…/zz8test- — files run in PARALLEL),
// FK-safe teardown. NO self-skip — the notifications + customers tables have always existed.
//
// Covers: (a) a real reassignment notifies ONLY the new assignee (old assignee untouched) with
// the correct deep_link/priority/payload + the public unread-count reflects it; (b) re-patching
// the SAME assignee is a no-op (the != old guard — no duplicate / no double-notify); (c) a
// non-assignment patch fires nothing.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → no auto-listen
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz9test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';

let server;
let BASE;
const ids = { tenant: null, admin: null, agentA: null, agentB: null, lead: null };
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({
    id: u.id, tenant_id: ids.tenant, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// The in-app row is INSERTed inside the PATCH txn and COMMITs on the response 'finish' event,
// so it may land a tick AFTER fetch() resolves — poll for it.
async function leadAssignedRows(userId) {
  return (await adminPool.query(
    `SELECT id, event_type, deep_link, payload, priority FROM anvatrix.notifications
      WHERE tenant_id = $1 AND user_id = $2 AND event_type = 'lead.assigned'
      ORDER BY id`,
    [ids.tenant, userId]
  )).rows;
}

async function eventually(fn, ms = 3000) {
  const t0 = Date.now();
  for (;;) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    if (Date.now() - t0 > ms) return v;
    await new Promise((r) => setTimeout(r, 50)); // eslint-disable-line no-await-in-loop
  }
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ9 Lead-assign', `${SLUG}@zz9test.invalid`]
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
      [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz9test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.admin = await mkUser('admin', 'admin', '9700000001'); // actor (full scope)
  ids.agentA = await mkUser('user', 'agentA', '9700000002'); // initial assignee
  ids.agentB = await mkUser('user', 'agentB', '9700000003'); // the reassignment target

  ids.lead = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id)
     VALUES ($1, 'ZZ9 Lead', 'lead', $2) RETURNING id`,
    [ids.tenant, ids.agentA]
  )).rows[0].id;

  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'admin', email: 'admin@x' });
  tokens.agentB = mint({ id: ids.agentB, role: 'user', name: 'agentB', email: 'b@x' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('PATCH /v1/customers/:id — lead.assigned producer (Day 107 §7.8)', () => {
  it('reassigning to a different agent notifies ONLY the new assignee', async () => {
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, {
      token: tokens.admin, body: { assigned_agent_id: ids.agentB },
    });
    assert.equal(r.status, 200);
    assert.equal(r.json.customer.assigned_agent_id, ids.agentB);

    const rows = await eventually(async () => {
      const x = await leadAssignedRows(ids.agentB);
      return x.length ? x : null;
    });
    assert.equal(rows.length, 1, 'exactly one lead.assigned row for the new assignee');
    assert.equal(rows[0].deep_link, `anvatrix://lead/${ids.lead}`, 'deep link targets the lead');
    assert.equal(rows[0].priority, 'HIGH', 'lead.assigned is HIGH per the catalogue');
    assert.equal(rows[0].payload.customer_id, ids.lead, 'payload carries the customer id');

    // The OLD assignee (agentA) must NOT be notified.
    const aRows = await leadAssignedRows(ids.agentA);
    assert.equal(aRows.length, 0, 'the previous assignee is not notified');

    // The new assignee sees the unread badge via the public API (the in-app deliverable).
    const c = await api('GET', '/v1/notifications/unread-count', { token: tokens.agentB });
    assert.equal(c.status, 200);
    assert.ok(c.json.count >= 1, 'new assignee has an unread notification');
  });

  it('re-patching the SAME assignee creates no duplicate (the != old guard)', async () => {
    const before = (await leadAssignedRows(ids.agentB)).length;
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, {
      token: tokens.admin, body: { assigned_agent_id: ids.agentB },
    });
    assert.equal(r.status, 200);
    await new Promise((res) => setTimeout(res, 300)); // let any erroneous afterCommit land
    const after = (await leadAssignedRows(ids.agentB)).length;
    assert.equal(after, before, 'no new row when the assignee did not change');
  });

  it('a non-assignment patch (name only) fires no lead.assigned', async () => {
    const before = (await leadAssignedRows(ids.agentB)).length;
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, {
      token: tokens.admin, body: { name: 'ZZ9 Lead Renamed' },
    });
    assert.equal(r.status, 200);
    await new Promise((res) => setTimeout(res, 300));
    const after = (await leadAssignedRows(ids.agentB)).length;
    assert.equal(after, before, 'no lead.assigned for a non-assignment patch');
  });
});

// 21-Dec-2026 — the lead form's "Assign to" said "they are notified as soon as the lead is saved",
// but only a later reassign notified. Creating a lead for someone else now tells them.
describe('POST /v1/customers — creating a lead for someone notifies them', () => {
  it('an admin creates a lead assigned to an agent → that agent gets lead.assigned', async () => {
    const before = (await leadAssignedRows(ids.agentA)).length;
    const r = await api('POST', '/v1/customers', {
      token: tokens.admin,
      body: { name: 'ZZ9 Created For A', phone: '+919811100771', assigned_agent_id: ids.agentA },
    });
    assert.equal(r.status, 201);
    assert.equal(r.json.customer.assigned_agent_id, ids.agentA);
    const rows = await eventually(async () => {
      const x = await leadAssignedRows(ids.agentA);
      return x.length > before ? x : null;
    });
    assert.equal(rows.length, before + 1, 'exactly one new lead.assigned row');
    assert.equal(rows[rows.length - 1].deep_link, `anvatrix://lead/${r.json.customer.id}`);
  });

  it('a CRM user creating their own lead is not notified about it', async () => {
    const before = (await leadAssignedRows(ids.agentB)).length;
    const r = await api('POST', '/v1/customers', {
      token: tokens.agentB, body: { name: 'ZZ9 Own Lead', phone: '+919811100772' },
    });
    assert.equal(r.status, 201);
    assert.equal(r.json.customer.assigned_agent_id, ids.agentB);
    await new Promise((res) => setTimeout(res, 300));
    assert.equal((await leadAssignedRows(ids.agentB)).length, before, 'no notification for a self-made lead');
  });

  it('an unassigned new lead notifies nobody', async () => {
    const a = (await leadAssignedRows(ids.agentA)).length;
    const b = (await leadAssignedRows(ids.agentB)).length;
    const r = await api('POST', '/v1/customers', {
      token: tokens.admin, body: { name: 'ZZ9 Nobody Lead', phone: '+919811100773' },
    });
    assert.equal(r.status, 201);
    await new Promise((res) => setTimeout(res, 300));
    assert.equal((await leadAssignedRows(ids.agentA)).length, a);
    assert.equal((await leadAssignedRows(ids.agentB)).length, b);
  });
});
