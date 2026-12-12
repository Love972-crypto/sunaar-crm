// ============================================================================
// Day-30 — image uploads (presign) + the own-bucket URL guard.  (§7.8)
// ============================================================================
// REAL Express over HTTP. Safe against live Neon — only `zz12test-` rows. The presign
// happy-path needs R2_* env (else 503), so we assert status ∈ {200,503}; the RBAC + the
// "logo/avatar URL must be our bucket" guards are tested fully (they run before R2).

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz12test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenant: null, admin: null, agent: null };
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

const mint = (u) => signAccessToken({
  id: u.id, tenant_id: u.tenantId, branch_id: null,
  role: u.role, name: u.name, email: u.email, token_version: 1,
});

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}). Needs the Day-4 cutover env.`);
  }
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ12 Tenant', `${SLUG}@zz12test.invalid`]
  )).rows[0].id;
  const mk = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,$6,TRUE) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz12test.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mk('admin', 'adminA', '9610000001');
  ids.agent = await mk('user', 'agentA', '9610000002');
  tokens.admin = mint({ id: ids.admin, tenantId: ids.tenant, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, tenantId: ids.tenant, role: 'user', name: 'agentA', email: 'ag@x' });
  await new Promise((r) => { server = app.listen(0, r); });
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

// ── presign RBAC + validation (run BEFORE the R2 check) ────────────────────────
describe('POST /v1/uploads/presign', () => {
  it('no token → 401', async () => {
    assert.equal((await api('POST', '/v1/uploads/presign')).status, 401);
  });
  it('bad purpose → 400', async () => {
    const r = await api('POST', '/v1/uploads/presign', {
      token: tokens.agent, body: { purpose: 'banner', content_type: 'image/png' },
    });
    assert.equal(r.status, 400);
  });
  it('non-image content_type → 400', async () => {
    const r = await api('POST', '/v1/uploads/presign', {
      token: tokens.agent, body: { purpose: 'avatar', content_type: 'application/pdf' },
    });
    assert.equal(r.status, 400);
  });
  it('SVG is rejected (script risk) → 400', async () => {
    const r = await api('POST', '/v1/uploads/presign', {
      token: tokens.admin, body: { purpose: 'logo', content_type: 'image/svg+xml' },
    });
    assert.equal(r.status, 400);
  });
  it('a plain member CANNOT presign a workspace LOGO → 403', async () => {
    const r = await api('POST', '/v1/uploads/presign', {
      token: tokens.agent, body: { purpose: 'logo', content_type: 'image/png' },
    });
    assert.equal(r.status, 403);
  });
  it('a member CAN request an AVATAR presign (200 with R2, else 503 unconfigured)', async () => {
    const r = await api('POST', '/v1/uploads/presign', {
      token: tokens.agent, body: { purpose: 'avatar', content_type: 'image/jpeg' },
    });
    assert.ok([200, 503].includes(r.status), JSON.stringify(r.json));
    if (r.status === 200) {
      assert.match(r.json.upload_url, /^https?:\/\//);
      assert.ok(typeof r.json.public_url === 'string' && r.json.public_url.length > 0);
      assert.match(r.json.key, new RegExp(`tenant/${ids.tenant}/avatar/${ids.agent}/`));
    } else {
      assert.equal(r.json.error, 'storage_unconfigured');
    }
  });
});

// ── the own-bucket URL guard (no R2 needed) ────────────────────────────────────
describe('image URL guard on save', () => {
  it('settings logo_url to an EXTERNAL url → 400 (admin)', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.admin, body: { logo_url: 'https://evil.example.com/x.png' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('settings logo_url = null clears it → 200 (admin)', async () => {
    const r = await api('PATCH', '/v1/settings', { token: tokens.admin, body: { logo_url: null } });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.tenant.logo_url, null);
  });
  it('a plain member cannot set the workspace logo → 403', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.agent, body: { logo_url: null },
    });
    assert.equal(r.status, 403);
  });
  it('profile avatar_url to an EXTERNAL url → 400', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agent, body: { avatar_url: 'https://evil.example.com/face.png' },
    });
    assert.equal(r.status, 400);
  });
  it('profile avatar_url = null clears it → 200', async () => {
    const r = await api('PATCH', '/auth/me', { token: tokens.agent, body: { avatar_url: null } });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.avatar_url, null);
  });
});
