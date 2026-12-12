// ============================================================================
// Day 149 — DPA v2 acceptance / re-sign (Sprint 30). Coverage for routes/dpa.js
// (/v1/dpdp/dpa): status (needs_resign), admin-only accept, stale-version rejection, and that
// GET /v1/settings reflects the signing status. Live Neon DB, ONLY `zz149dpa-` rows.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { DPA_VERSION } = require('../src/services/compliance');

const PREFIX = 'zz149dpa-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';

let server; let BASE;
const ids = { tenant: null, admin: null, agent: null };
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
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ149 DPA', `${SLUG}@zz149dpa.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz149dpa.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9749000001');
  ids.agent = await mkUser('user', 'agent', '9749000002');
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'Admin', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'Agent', email: 'g@x' });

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

describe('dpa-resign', () => {
  it('a fresh tenant needs to re-sign the current DPA', async () => {
    const r = await api('GET', '/v1/dpdp/dpa', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.dpa.current_version, DPA_VERSION);
    assert.equal(r.json.dpa.signed_version, null);
    assert.equal(r.json.dpa.needs_resign, true);
  });

  it('rejects accepting a stale/mismatched version (409)', async () => {
    const r = await api('POST', '/v1/dpdp/dpa/accept', { token: tokens.admin, body: { version: 'v1.0' } });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'version_mismatch');
    assert.equal(r.json.current_version, DPA_VERSION);
  });

  it('a plain member cannot accept → 403', async () => {
    const r = await api('POST', '/v1/dpdp/dpa/accept', { token: tokens.agent, body: { version: DPA_VERSION } });
    assert.equal(r.status, 403);
  });

  it('admin accepts the current version → recorded, needs_resign flips false', async () => {
    const acc = await api('POST', '/v1/dpdp/dpa/accept', { token: tokens.admin, body: { version: DPA_VERSION } });
    assert.equal(acc.status, 200);
    assert.equal(acc.json.dpa.signed_version, DPA_VERSION);
    assert.equal(acc.json.dpa.needs_resign, false);
    assert.ok(acc.json.dpa.signed_at, 'signed_at stamped');

    const status = await api('GET', '/v1/dpdp/dpa', { token: tokens.admin });
    assert.equal(status.json.dpa.needs_resign, false);

    // persisted into tenants.settings with the signer
    const row = (await adminPool.query(`SELECT settings FROM anvatrix.tenants WHERE id = $1`, [ids.tenant])).rows[0];
    assert.equal(row.settings.dpa_signed_version, DPA_VERSION);
    assert.equal(row.settings.dpa_signed_by, ids.admin);
  });

  it('GET /v1/settings reflects the DPA signing status', async () => {
    const r = await api('GET', '/v1/settings', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.tenant.dpa_current_version, DPA_VERSION);
    assert.equal(r.json.tenant.dpa_signed_version, DPA_VERSION);
    assert.equal(r.json.tenant.dpa_needs_resign, false);
  });
});
