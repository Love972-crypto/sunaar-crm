// ============================================================================
// Day 141 — DPDP Data Subject Request (DSR) register (Sprint 29). Coverage for
// routes/dpdpRequests.js at /v1/dpdp/dsr: admin gating, create (with subject-required +
// customer ownership validation), list + filters, keyset pagination, detail, and the
// status/resolution PATCH (resolved_by/at stamping). Live Neon DB, ONLY `zz141dsr-` rows.
// SELF-SKIPS if anvatrix.dpdp_requests is not migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const app = require('../src/server');
const { config } = require('../src/config');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz141dsr-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.dpdp_requests not migrated';

let server; let BASE; let tableReady = false;
const ids = { tenant: null, admin: null, agent: null, cust: null };
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({ id: u.id, tenant_id: ids.tenant, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) await adminPool.query(`DELETE FROM anvatrix.dpdp_requests WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.dpdp_requests') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ141 DSR', `${SLUG}@zz141dsr.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz141dsr.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9741000001');
  ids.agent = await mkUser('user', 'agent', '9741000002');
  ids.cust = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage) VALUES ($1,$2,'lead') RETURNING id`,
    [ids.tenant, `${PREFIX}cust`]
  )).rows[0].id;
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'Admin', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'Agent', email: 'g@x' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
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

describe('dpdp-dsr', () => {
  it('agent (non-admin) is 403 on create and list', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const c = await api('POST', '/v1/dpdp/dsr', { token: tokens.agent, body: { request_type: 'access', subject_email: 'p@x.com' } });
    assert.equal(c.status, 403);
    const l = await api('GET', '/v1/dpdp/dsr', { token: tokens.agent });
    assert.equal(l.status, 403);
  });

  it('rejects an unidentifiable request (no subject + no customer)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/dpdp/dsr', { token: tokens.admin, body: { request_type: 'access' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });

  it('rejects a customer_id from another tenant / unknown', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/dpdp/dsr', {
      token: tokens.admin,
      body: { request_type: 'erasure', customer_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_customer_id');
  });

  it('creates an access DSR by email (201)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/dpdp/dsr', {
      token: tokens.admin,
      body: { request_type: 'access', subject_name: 'Asha', subject_email: 'asha@example.com', details: 'send my data' },
    });
    assert.equal(r.status, 201);
    assert.equal(r.json.request.request_type, 'access');
    assert.equal(r.json.request.status, 'pending');
    assert.equal(r.json.request.subject_email, 'asha@example.com');
    assert.equal(r.json.request.requested_by, ids.admin);
  });

  // ── D-339 · the DSR response window ────────────────────────────────────────────────
  // These two cases are a PAIR and only mean something together. The first asserts the
  // REFUSAL: the window ships unset, so a recorded request carries no deadline and the
  // product asserts none — the same claim audit class 290, D-304 and D-307 each deleted
  // from the UI for want of anything tracking it. The second proves the column is genuinely
  // operable the moment the owner picks a number. If anyone ever gives responseDays a
  // numeric fallback, the first test fails — which is the point of it.
  it('records NO deadline while the response window is unset (due_at stays NULL)', async (t) => {
    if (!tableReady) return t.skip(SKIP);

    // Assert the SOURCE, not the resolved value. config.dpdp.responseDays reads process.env by
    // design — DPDP_RESPONSE_DAYS is an operator knob and setting it is the whole point of the
    // change. An assertion on the resolved value would turn red for the one legitimate reason it
    // must not (the business finally choosing a number), and at that moment deleting this test
    // looks like the cheapest fix — taking the only guard on the refusal with it.
    const configSrc = fs.readFileSync(path.join(__dirname, '..', 'src', 'config.js'), 'utf8');
    assert.match(
      configSrc, /DPDP_RESPONSE_DAYS,\s*null\b/,
      'the DSR response window must ship with NO default number (D-339) — null, never a fallback'
    );

    // ...and the behaviour under an unset window, forced rather than assumed, so this holds on an
    // operator machine that has already set the knob.
    const prev = config.dpdp.responseDays;
    config.dpdp.responseDays = null;
    t.after(() => { config.dpdp.responseDays = prev; });
    const r = await api('POST', '/v1/dpdp/dsr', {
      token: tokens.admin,
      body: { request_type: 'access', subject_email: 'no-window@example.com' },
    });
    assert.equal(r.status, 201);
    assert.equal(r.json.request.due_at, null, 'no window configured → the API promises no deadline');
    const row = (await adminPool.query(
      'SELECT due_at FROM anvatrix.dpdp_requests WHERE id = $1',
      [r.json.request.id]
    )).rows[0];
    assert.equal(row.due_at, null, 'and the stored row carries no deadline either');
  });

  it('populates due_at as created_at + the configured window, satisfying the CHECK', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const WINDOW_DAYS = 7; // an arbitrary TEST value — deliberately not a product default
    const prev = config.dpdp.responseDays;
    config.dpdp.responseDays = WINDOW_DAYS;
    t.after(() => { config.dpdp.responseDays = prev; });

    const r = await api('POST', '/v1/dpdp/dsr', {
      token: tokens.admin,
      body: { request_type: 'correction', subject_email: 'windowed@example.com' },
    });
    assert.equal(r.status, 201);
    assert.ok(r.json.request.due_at, 'a configured window produces a deadline');

    // Compared IN SQL so the assertion is exact under any session timezone: N days is
    // calendar arithmetic on timestamptz, not N×24h. check_ok re-states the table CHECK
    // (a violated one would already have failed the INSERT with 23514, not returned 201).
    const row = (await adminPool.query(
      `SELECT created_at, due_at,
              (due_at IS NULL OR due_at >= created_at)               AS check_ok,
              (due_at = created_at + make_interval(days => $2::int)) AS exact_window
         FROM anvatrix.dpdp_requests WHERE id = $1`,
      [r.json.request.id, WINDOW_DAYS]
    )).rows[0];
    assert.equal(row.check_ok, true, 'dpdp_requests_due_after_created_chk holds');
    assert.equal(row.exact_window, true, 'due_at is created_at plus exactly the configured window');
    assert.equal(
      new Date(r.json.request.due_at).getTime(), new Date(row.due_at).getTime(),
      'the API returns the stored deadline'
    );
  });

  it('creates an erasure DSR linked to a customer, then the PATCH lifecycle stamps resolution', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/dpdp/dsr', {
      token: tokens.admin,
      body: { request_type: 'erasure', customer_id: ids.cust, subject_name: 'Linked Lead' },
    });
    assert.equal(created.status, 201);
    const id = created.json.request.id;
    assert.equal(created.json.request.customer_id, ids.cust);

    // approve for the Day-147 sweeper
    const approved = await api('PATCH', `/v1/dpdp/dsr/${id}`, { token: tokens.admin, body: { status: 'in_progress' } });
    assert.equal(approved.status, 200);
    assert.equal(approved.json.request.status, 'in_progress');
    assert.equal(approved.json.request.resolved_at, null, 'non-terminal status clears closure stamp');

    // close it
    const done = await api('PATCH', `/v1/dpdp/dsr/${id}`, { token: tokens.admin, body: { status: 'completed', resolution_note: 'erased' } });
    assert.equal(done.status, 200);
    assert.equal(done.json.request.status, 'completed');
    assert.equal(done.json.request.resolved_by, ids.admin);
    assert.ok(done.json.request.resolved_at, 'terminal status stamps resolved_at');
    assert.equal(done.json.request.resolution_note, 'erased');
  });

  it('detail 404s on an unknown id and 400s on a malformed id', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const bad = await api('GET', '/v1/dpdp/dsr/not-a-uuid', { token: tokens.admin });
    assert.equal(bad.status, 400);
    const missing = await api('GET', '/v1/dpdp/dsr/00000000-0000-0000-0000-000000000000', { token: tokens.admin });
    assert.equal(missing.status, 404);
  });

  it('lists newest-first and filters by request_type + status', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const all = await api('GET', '/v1/dpdp/dsr', { token: tokens.admin });
    assert.equal(all.status, 200);
    assert.ok(all.json.data.length >= 2, 'has the access + erasure rows');

    const erasures = await api('GET', '/v1/dpdp/dsr?request_type=erasure', { token: tokens.admin });
    assert.ok(erasures.json.data.every((r) => r.request_type === 'erasure'));

    const completed = await api('GET', '/v1/dpdp/dsr?status=completed', { token: tokens.admin });
    assert.ok(completed.json.data.every((r) => r.status === 'completed'));
    assert.ok(completed.json.data.length >= 1);
  });

  it('paginates with a keyset cursor (no overlap)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    // ensure at least 3 rows
    await api('POST', '/v1/dpdp/dsr', { token: tokens.admin, body: { request_type: 'correction', subject_phone: '+919999000011' } });
    const p1 = await api('GET', '/v1/dpdp/dsr?limit=2', { token: tokens.admin });
    assert.equal(p1.json.data.length, 2);
    assert.ok(p1.json.next_cursor);
    const p2 = await api('GET', `/v1/dpdp/dsr?limit=2&cursor=${encodeURIComponent(p1.json.next_cursor)}`, { token: tokens.admin });
    const seen = new Set([...p1.json.data, ...p2.json.data].map((r) => r.id));
    assert.equal(seen.size, p1.json.data.length + p2.json.data.length, 'pages do not overlap');
  });

  it('returns exact totals for offset pages and keeps count filters aligned', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const expected = Number((await adminPool.query(
      'SELECT count(*)::int AS total FROM anvatrix.dpdp_requests WHERE tenant_id = $1',
      [ids.tenant]
    )).rows[0].total);
    const p1 = await api('GET', '/v1/dpdp/dsr?page=1&limit=2', { token: tokens.admin });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 2);
    assert.equal(p1.json.total, expected);
    assert.equal(p1.json.data.length, Math.min(2, expected));

    const p2 = await api('GET', '/v1/dpdp/dsr?page=2&limit=2', { token: tokens.admin });
    assert.equal(p2.json.total, expected);
    assert.equal(
      new Set([...p1.json.data, ...p2.json.data].map((r) => r.id)).size,
      p1.json.data.length + p2.json.data.length,
      'offset pages do not overlap'
    );

    const expectedCompleted = Number((await adminPool.query(
      `SELECT count(*)::int AS total FROM anvatrix.dpdp_requests
        WHERE tenant_id = $1 AND status = 'completed'`,
      [ids.tenant]
    )).rows[0].total);
    const completed = await api('GET', '/v1/dpdp/dsr?page=1&limit=2&status=completed', { token: tokens.admin });
    assert.equal(completed.json.total, expectedCompleted);
    assert.ok(completed.json.data.every((r) => r.status === 'completed'));

    const searched = await api(
      'GET',
      `/v1/dpdp/dsr?page=1&limit=50&q=Asha&from=${encodeURIComponent('2000-01-01T00:00:00.000Z')}&to=${encodeURIComponent('2100-01-01T00:00:00.000Z')}`,
      { token: tokens.admin }
    );
    assert.equal(searched.status, 200);
    assert.equal(searched.json.total, 1);
    assert.equal(searched.json.data[0].subject_name, 'Asha');

    const outsideWindow = await api(
      'GET',
      `/v1/dpdp/dsr?page=1&limit=50&to=${encodeURIComponent('2000-01-01T00:00:00.000Z')}`,
      { token: tokens.admin }
    );
    assert.equal(outsideWindow.status, 200);
    assert.equal(outsideWindow.json.total, 0);
    assert.deepEqual(outsideWindow.json.data, []);
  });

  it('rejects an empty PATCH', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/dpdp/dsr', { token: tokens.admin, body: { request_type: 'access', subject_email: 'x@y.com' } });
    const r = await api('PATCH', `/v1/dpdp/dsr/${created.json.request.id}`, { token: tokens.admin, body: {} });
    assert.equal(r.status, 400);
  });

  it('refuses to re-open a closed DSR (preserves the closure audit) → 409', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/dpdp/dsr', { token: tokens.admin, body: { request_type: 'access', subject_email: 'closed@x.com' } });
    const id = created.json.request.id;
    const done = await api('PATCH', `/v1/dpdp/dsr/${id}`, { token: tokens.admin, body: { status: 'rejected', resolution_note: 'not a valid request' } });
    assert.equal(done.status, 200);
    assert.ok(done.json.request.resolved_at);
    // re-open attempt is refused; the closure stamp survives
    const reopen = await api('PATCH', `/v1/dpdp/dsr/${id}`, { token: tokens.admin, body: { status: 'in_progress' } });
    assert.equal(reopen.status, 409);
    assert.equal(reopen.json.error, 'already_resolved');
    const still = await api('GET', `/v1/dpdp/dsr/${id}`, { token: tokens.admin });
    assert.equal(still.json.request.status, 'rejected');
    assert.ok(still.json.request.resolved_at, 'closure timestamp preserved');
  });
});

describe('DSR response window — bounded at both ends', () => {
  // Pure: no database, no fixtures. Re-derives intEnv from the source so the assertion is about
  // the helper the config actually uses, not a copy that can drift.
  const src = fs.readFileSync(path.join(__dirname, '..', 'src', 'config.js'), 'utf8');
  const body = src.slice(src.indexOf('function intEnv('), src.indexOf('\n}', src.indexOf('function intEnv(')) + 2);
  const intEnv = new Function(body + '; return intEnv;')();
  const window = (v) => intEnv(v, null, 1, 365);

  it('reads every out-of-range value as NO WINDOW rather than as a promise', () => {
    // The fail-safe direction: a value the operator fat-fingered must promise nothing, never a
    // number nobody agreed. 366 and the timestamptz-overflow value both land on null, which is
    // why an over-large window can no longer surface as a bare 500 from make_interval().
    for (const bad of [undefined, '', '0', '-5', '30d', '30.5', '366', '100000000']) {
      assert.equal(window(bad), null, `${bad} must read as no window`);
    }
  });

  it('binds that ceiling in config, not only in this test', () => {
    // The bounds test above calls intEnv with 365 itself, so it passes whether or not config uses
    // a ceiling at all — proved by removing the cap and watching nothing fail. Assert the SOURCE.
    // Plain substring, no regex: this exact check has already been broken twice by an escaping
    // layer eating a backslash.
    assert.ok(
      src.includes('intEnv(env.DPDP_RESPONSE_DAYS, null, 1, 365)'),
      'config must bound DPDP_RESPONSE_DAYS at 1..365 — an unbounded window surfaced as a bare 500'
    );
  });

  it('accepts the range the business can actually choose', () => {
    assert.equal(window('1'), 1);
    assert.equal(window('30'), 30);
    assert.equal(window('365'), 365, '365 is the ceiling, inclusive');
  });

  it('leaves every other intEnv caller unbounded', () => {
    // max is optional and defaults to Infinity, so the 125 three-argument call sites behave
    // exactly as they did. A ceiling applied to all of them would be a silent breaking change.
    assert.equal(intEnv('5000', 1000, 1), 5000, 'a 3-arg caller still accepts a large value');
    assert.equal(intEnv('0', 1000, 1), 1000, 'and still falls back below min');
  });
});
