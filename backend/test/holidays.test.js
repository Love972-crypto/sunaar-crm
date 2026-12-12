// ============================================================================
// Day 64 — holiday calendar CRUD. Live Neon, zz64test- prefix, FK-safe teardown.
// SELF-SKIPS until migrate-leave-tables.sql (holidays) has run. Drives via HTTP on /v1/holidays.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz64test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'holidays table not migrated — run migrate-leave-tables.sql';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, branch: null };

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

// FK-safe order: holidays + notifications first, then the tenant-owned tree, then tenants.
async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['notifications', 'holidays', 'users', 'shifts', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash,
       is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9640${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz64.invalid`, FAKE_HASH]
  )).rows[0].id;
}
function token(id, { role = 'user', branchId } = {}) {
  return signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: 'u', email: 'u@zz64.invalid', token_version: 1 });
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.holidays') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings) VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ64 Holidays', `${SLUG}@zz64.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ','Asia/Kolkata') RETURNING id`,
    [ids.tenant, `${SLUG}-hq`]
  )).rows[0].id;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (ready) await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('Day64 — holiday calendar CRUD', () => {
  it('admin POST company-wide (branch_id null) → 201; manager GET sees it (OR predicate); dup → 409; user POST → 403; DELETE → ok', async (t) => {
    if (!ready) return t.skip(SKIP);
    const adminTok = token(await mkUser({ role: 'admin' }), { role: 'admin' });
    const bmTok = token(await mkUser({ role: 'manager', branchId: ids.branch }),
      { role: 'manager', branchId: ids.branch });
    const userTok = token(await mkUser());

    // (a) admin creates a company-wide holiday (branch_id null) → 201.
    const created = await api('POST', '/v1/holidays',
      { token: adminTok, body: { date: '2026-10-20', name: 'Diwali', branch_id: null } });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    assert.equal(created.json.holiday.branch_id, null, 'stored company-wide');
    assert.equal(created.json.holiday.date, '2026-10-20');
    assert.equal(created.json.holiday.type, 'gazetted', 'default type');
    assert.equal(created.json.holiday.is_paid, true, 'default is_paid');
    const hid = created.json.holiday.id;

    // (b) a manager (scoped to their branch) STILL sees the company-wide row via the
    // `(branch_id IS NULL OR branch_id = $branch)` OR predicate — never `=` alone.
    const bmList = await api('GET', '/v1/holidays', { token: bmTok });
    assert.equal(bmList.status, 200, JSON.stringify(bmList.json));
    assert.ok(bmList.json.holidays.some((h) => h.id === hid), 'manager sees the company-wide Diwali');

    // (c) a duplicate POST for the same date + scope → 409 holiday_already_exists.
    const dup = await api('POST', '/v1/holidays',
      { token: adminTok, body: { date: '2026-10-20', name: 'Diwali again', branch_id: null } });
    assert.equal(dup.status, 409, JSON.stringify(dup.json));
    assert.equal(dup.json.error, 'holiday_already_exists');

    // (d) a plain 'user' cannot create a holiday → 403 (write RBAC).
    const forbidden = await api('POST', '/v1/holidays',
      { token: userTok, body: { date: '2026-12-25', name: 'Christmas' } });
    assert.equal(forbidden.status, 403, JSON.stringify(forbidden.json));

    // (e) DELETE the holiday → { ok: true }.
    const del = await api('DELETE', `/v1/holidays/${hid}`, { token: adminTok });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    assert.equal(del.json.ok, true);
    // gone now → 404 on a second delete.
    const del2 = await api('DELETE', `/v1/holidays/${hid}`, { token: adminTok });
    assert.equal(del2.status, 404);
  });
});
