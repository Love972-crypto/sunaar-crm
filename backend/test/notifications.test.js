// ============================================================================
// Notification Center route tests (in-app notifications · §7.8).
// ============================================================================
// Runs against the LIVE Neon DB, safe by construction: ONLY creates rows under
// the `zz5test-` prefix (disjoint from zztest-/zz2test-/zz3test-/zz4test- — files
// run in PARALLEL), FK-safe teardown. NO self-skip — the notifications table has
// always existed, so the suite must run (a copied skip-gate would be a false green).
//
// Covers: own-rows list + newest-first + unread filter; unread-count; mark-one-read
// (idempotent) + the BIGINT id guard (non-numeric → 400, not 500); read-all; and
// the two isolation gates — a same-tenant OTHER user's rows are invisible (the
// user_id route filter, NOT RLS), and another tenant's rows are invisible (RLS).
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → no auto-listen
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz5test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

let server;
let BASE;
const ids = {
  tenantA: null, tenantB: null,
  userA: null, userB: null, userC: null,
  // seeded notification ids
  aUnread1: null, aUnread2: null, aRead: null, bRow: null, cRow: null,
};
const tokens = {};

async function api(method, path, { token } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// Insert a notification via adminPool (cross-tenant), back-dated by `agoMin` min.
async function seed(tenantId, userId, { read = false, agoMin = 1, title = 'N' }) {
  const r = await adminPool.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, priority, read_at, created_at)
     VALUES ($1, $2, 'customer.sla_breach', $3, 'body', 'anvatrix://customers/x', 'HIGH',
             ${read ? 'now()' : 'NULL'}, now() - ($4 * interval '1 minute'))
     RETURNING id`,
    [tenantId, userId, title, agoMin]
  );
  return Number(r.rows[0].id);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }
  await sweep();

  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ5 A', `${SLUG_A}@zz5test.invalid`]
  )).rows[0].id;
  ids.tenantB = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_B, 'ZZ5 B', `${SLUG_B}@zz5test.invalid`]
  )).rows[0].id;

  const mkUser = async (tenantId, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1, 'user', $2, $3, $4, $5) RETURNING id`,
      [tenantId, label, mobile, `${PREFIX}${RUN}-${label}@zz5test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.userA = await mkUser(ids.tenantA, 'userA', '9500000001');
  ids.userB = await mkUser(ids.tenantA, 'userB', '9500000002'); // same tenant
  ids.userC = await mkUser(ids.tenantB, 'userC', '9500000003'); // other tenant

  tokens.userA = mint({ id: ids.userA, tenantId: ids.tenantA, role: 'user', name: 'userA', email: 'a@x' });

  // userA: 2 unread (newest first by created_at) + 1 already read.
  ids.aUnread1 = await seed(ids.tenantA, ids.userA, { agoMin: 1, title: 'A newest' });
  ids.aUnread2 = await seed(ids.tenantA, ids.userA, { agoMin: 2, title: 'A older' });
  ids.aRead = await seed(ids.tenantA, ids.userA, { agoMin: 3, read: true, title: 'A read' });
  // Same-tenant OTHER user + other-tenant user (isolation fixtures).
  ids.bRow = await seed(ids.tenantA, ids.userB, { agoMin: 1, title: 'B row' });
  ids.cRow = await seed(ids.tenantB, ids.userC, { agoMin: 1, title: 'C row' });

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

describe('GET /v1/notifications', () => {
  it('returns only the caller own rows, newest-first', async () => {
    const r = await api('GET', '/v1/notifications', { token: tokens.userA });
    assert.equal(r.status, 200);
    assert.equal(r.json.total, 3, 'userA has exactly 3 notifications');
    // newest-first by created_at
    assert.equal(r.json.data[0].title, 'A newest');
    assert.equal(r.json.data[1].title, 'A older');
    // userB / userC rows must NOT appear
    const titles = r.json.data.map((n) => n.title);
    assert.ok(!titles.includes('B row'), 'same-tenant other user leaked');
    assert.ok(!titles.includes('C row'), 'other tenant leaked');
    // id is a number, not a string
    assert.equal(typeof r.json.data[0].id, 'number');
  });

  it('?unread=true returns only unread', async () => {
    const r = await api('GET', '/v1/notifications?unread=true', { token: tokens.userA });
    assert.equal(r.status, 200);
    assert.equal(r.json.total, 2);
    assert.ok(r.json.data.every((n) => n.read_at == null));
  });
});

describe('GET /v1/notifications/unread-count', () => {
  it('counts only the caller unread rows', async () => {
    const r = await api('GET', '/v1/notifications/unread-count', { token: tokens.userA });
    assert.equal(r.status, 200);
    assert.equal(r.json.count, 2);
  });
});

describe('PATCH /v1/notifications/:id/read', () => {
  it('non-numeric id → 400 invalid_id (BIGINT guard, not a 500)', async () => {
    const r = await api('PATCH', '/v1/notifications/not-a-number/read', { token: tokens.userA });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });

  it('marks one read (idempotent) and the unread count drops', async () => {
    const r = await api('PATCH', `/v1/notifications/${ids.aUnread1}/read`, { token: tokens.userA });
    assert.equal(r.status, 200);
    assert.equal(r.json.ok, true);
    assert.ok(r.json.read_at, 'read_at stamped');

    const c = await api('GET', '/v1/notifications/unread-count', { token: tokens.userA });
    assert.equal(c.json.count, 1, 'unread dropped 2 → 1');

    // Re-mark is idempotent (read_at unchanged, still 200).
    const again = await api('PATCH', `/v1/notifications/${ids.aUnread1}/read`, { token: tokens.userA });
    assert.equal(again.status, 200);
    assert.equal(again.json.read_at, r.json.read_at, 'read_at not bumped on re-mark');
  });

  it("cannot mark another user's notification (404) — user_id gate, not RLS", async () => {
    const r = await api('PATCH', `/v1/notifications/${ids.bRow}/read`, { token: tokens.userA });
    assert.equal(r.status, 404, 'same-tenant other-user row must be 404 for userA');
    // And it is still unread for userB (untouched).
    const row = (await adminPool.query(
      `SELECT read_at FROM anvatrix.notifications WHERE id = $1`, [ids.bRow]
    )).rows[0];
    assert.equal(row.read_at, null);
  });
});

describe('POST /v1/notifications/read-all', () => {
  it('marks every remaining unread read → count 0', async () => {
    const r = await api('POST', '/v1/notifications/read-all', { token: tokens.userA });
    assert.equal(r.status, 200);
    assert.ok(r.json.updated >= 1);
    const c = await api('GET', '/v1/notifications/unread-count', { token: tokens.userA });
    assert.equal(c.json.count, 0);
  });
});
