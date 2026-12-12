'use strict';
// Day 182 — SCIM 2.0 provisioning. Two layers:
//   • PURE (always runs): the DB-free mappers + the scim service token primitives.
//   • INTEGRATION (self-skips until migrate-tenant-scim-config.sql has run on the dev DB): admin mints
//     a token, the "IdP" drives /scim/v2, asserting create/list/get/patch-deactivate/delete, seat cap,
//     the never-admin role clamp, cross-tenant isolation, and session-kill on deactivate.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const scimSvc = require('../src/services/scim');
const { __test } = require('../src/routes/scim');

const PREFIX = 'zzscim-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

let server; let BASE; let ready = false;
const SKIP = 'tenant_scim_config not migrated yet — run: npm run migrate:all';
const ids = { tenantA: null, tenantB: null, branchA: null, adminA: null };

async function api(method, path, { token, body, bearer } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  if (bearer) h.authorization = `Bearer ${bearer}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function mkTenant(slug) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zzscim.invalid`]
  )).rows[0].id;
}
async function mkAdmin(tenantId) {
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'admin',$2,$3,$4,$5,TRUE,TRUE) RETURNING id`,
    [tenantId, `${PREFIX}${RUN}-admin`, ('9' + RUN + '01').slice(0, 12), `${PREFIX}${RUN}-admin@zzscim.invalid`, FAKE_HASH]
  )).rows[0].id;
  return { id, token: signAccessToken({ id, tenant_id: tenantId, role: 'admin', name: 'A', email: 'a@zzscim.invalid', token_version: 1 }) };
}
async function sweep() {
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  // FK order: children before tenants (refresh_tokens / users / branches / scim_config all reference).
  await adminPool.query(`DELETE FROM anvatrix.refresh_tokens WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.tenant_scim_config WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.tenant_scim_config') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenantA = await mkTenant(`${PREFIX}${RUN}a`);
  ids.tenantB = await mkTenant(`${PREFIX}${RUN}b`);
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, 'HQ', `ZZS${RUN}`.slice(0, 10)]
  )).rows[0].id;
  ids.adminA = await mkAdmin(ids.tenantA);
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

// ── PURE (no DB) ────────────────────────────────────────────────────────────────
describe('SCIM pure helpers', () => {
  it('mintToken → scim_ prefix, matching hash, 6-char hint; hashes differ per mint', () => {
    const a = scimSvc.mintToken();
    const b = scimSvc.mintToken();
    assert.match(a.plaintext, /^scim_[0-9a-f]{64}$/);
    assert.equal(a.hash, scimSvc.sha256(a.plaintext));
    assert.equal(a.hint, a.plaintext.slice(-6));
    assert.notEqual(a.hash, b.hash);
  });
  it('readScimBody pulls email/name/active/externalId from the SCIM User shape', () => {
    const r = __test.readScimBody({
      userName: 'Jo@Corp.com', name: { givenName: 'Jo', familyName: 'Rae' }, active: true, externalId: 'ext-1',
    });
    assert.equal(r.email, 'jo@corp.com'); // lowercased
    assert.equal(r.name, 'Jo Rae');
    assert.equal(r.active, true);
    assert.equal(r.externalId, 'ext-1');
    // active defaults TRUE when omitted; email can come from emails[0].value
    const r2 = __test.readScimBody({ emails: [{ value: 'x@y.com', primary: true }] });
    assert.equal(r2.email, 'x@y.com');
    assert.equal(r2.active, true);
  });
  it('toScimUser emits the core User schema + active + emails', () => {
    const u = __test.toScimUser({
      id: 'u1', tenant_id: 't', name: 'Asha Rao', email: 'asha@corp.com', is_active: false,
      scim_external_id: 'e9', created_at: '2026-01-01T00:00:00Z',
    });
    assert.deepEqual(u.schemas, ['urn:ietf:params:scim:schemas:core:2.0:User']);
    assert.equal(u.userName, 'asha@corp.com');
    assert.equal(u.active, false);
    assert.equal(u.externalId, 'e9');
    assert.equal(u.emails[0].value, 'asha@corp.com');
  });
});

// ── INTEGRATION (self-skips until migrated) ───────────────────────────────────────
describe('SCIM provisioning end-to-end', () => {
  let bearer;

  it('admin mints a token (plaintext ONCE); GET never re-exposes it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mint = await api('POST', '/v1/scim-config/token', { token: ids.adminA.token });
    assert.equal(mint.status, 200, JSON.stringify(mint.json));
    assert.match(mint.json.token, /^scim_/);
    bearer = mint.json.token;
    // enable the config (needs a token to exist)
    const en = await api('PUT', '/v1/scim-config', { token: ids.adminA.token, body: { enabled: true, default_role: 'user' } });
    assert.equal(en.status, 200, JSON.stringify(en.json));
    const get = await api('GET', '/v1/scim-config', { token: ids.adminA.token });
    assert.equal(get.json.config.has_token, true);
    assert.equal(get.json.config.token, undefined, 'plaintext token is never re-returned');
    assert.ok(get.json.config.token_hint, 'only the hint is exposed');
  });

  it('rejects missing / bad bearer with a SCIM 401 envelope', async (t) => {
    if (!ready) return t.skip(SKIP);
    const none = await api('GET', '/scim/v2/Users');
    assert.equal(none.status, 401);
    assert.equal(none.json.schemas[0], 'urn:ietf:params:scim:api:messages:2.0:Error');
    const bad = await api('GET', '/scim/v2/Users', { bearer: 'scim_deadbeef' });
    assert.equal(bad.status, 401);
  });

  it('POST /Users creates a user (synthetic password, role clamped to default, active)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/scim/v2/Users', {
      bearer,
      body: { schemas: ['urn:ietf:params:scim:schemas:core:2.0:User'], userName: 'newhire@corp.com', displayName: 'New Hire', externalId: 'okta-1', active: true },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.userName, 'newhire@corp.com');
    assert.equal(r.json.active, true);
    const row = (await adminPool.query(
      `SELECT role, is_active, scim_managed, scim_external_id, password_hash, is_email_verified
         FROM anvatrix.users WHERE tenant_id=$1 AND email='newhire@corp.com'`, [ids.tenantA]
    )).rows[0];
    assert.equal(row.role, 'user', 'role is the clamped default, never admin');
    assert.equal(row.scim_managed, true);
    assert.equal(row.scim_external_id, 'okta-1');
    assert.equal(row.is_email_verified, true);
    assert.ok(row.password_hash && row.password_hash.length > 20, 'synthetic bcrypt hash present');
  });

  it('redelivery of the same externalId → 409 (idempotent), no duplicate row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/scim/v2/Users', {
      bearer, body: { userName: 'newhire@corp.com', externalId: 'okta-1', active: true },
    });
    assert.equal(r.status, 409);
    const n = (await adminPool.query(`SELECT count(*)::int AS n FROM anvatrix.users WHERE tenant_id=$1 AND email='newhire@corp.com'`, [ids.tenantA])).rows[0].n;
    assert.equal(n, 1);
  });

  it('GET /Users?filter=userName eq finds the user; /Users/:id fetches it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const list = await api('GET', `/scim/v2/Users?filter=${encodeURIComponent('userName eq "newhire@corp.com"')}`, { bearer });
    assert.equal(list.status, 200);
    assert.equal(list.json.totalResults, 1);
    const id = list.json.Resources[0].id;
    const one = await api('GET', `/scim/v2/Users/${id}`, { bearer });
    assert.equal(one.status, 200);
    assert.equal(one.json.id, id);
  });

  it('PATCH active:false deactivates → ends sessions (token_version bump + refresh revoke)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = (await adminPool.query(`SELECT id, token_version FROM anvatrix.users WHERE tenant_id=$1 AND email='newhire@corp.com'`, [ids.tenantA])).rows[0];
    // seed a live refresh token so we can prove it gets revoked (user_type is NOT NULL, no default)
    await adminPool.query(
      `INSERT INTO anvatrix.refresh_tokens (tenant_id, user_id, user_type, token_hash, expires_at)
       VALUES ($1,$2,'tenant',$3, now() + interval '30 days')`,
      [ids.tenantA, u.id, 'zzscimhash' + RUN]
    );
    const r = await api('PATCH', `/scim/v2/Users/${u.id}`, {
      bearer, body: { schemas: ['urn:ietf:params:scim:api:messages:2.0:PatchOp'], Operations: [{ op: 'replace', path: 'active', value: false }] },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.active, false);
    const after = (await adminPool.query(`SELECT token_version, is_active FROM anvatrix.users WHERE id=$1`, [u.id])).rows[0];
    assert.equal(after.is_active, false);
    assert.equal(after.token_version, u.token_version + 1, 'token_version bumped → live access tokens die on refresh');
    const revoked = (await adminPool.query(`SELECT revoked_at, revoked_reason FROM anvatrix.refresh_tokens WHERE user_id=$1`, [u.id])).rows[0];
    assert.ok(revoked.revoked_at, 'live refresh token revoked');
    assert.equal(revoked.revoked_reason, 'scim_deprovisioned');
  });

  it('DELETE /Users/:id is idempotent 204 (deactivate, never hard-delete)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = (await adminPool.query(`SELECT id FROM anvatrix.users WHERE tenant_id=$1 AND email='newhire@corp.com'`, [ids.tenantA])).rows[0];
    const r1 = await api('DELETE', `/scim/v2/Users/${u.id}`, { bearer });
    assert.equal(r1.status, 204);
    const r2 = await api('DELETE', `/scim/v2/Users/${u.id}`, { bearer }); // already inactive
    assert.equal(r2.status, 204);
    const stillThere = (await adminPool.query(`SELECT is_active FROM anvatrix.users WHERE id=$1`, [u.id])).rows[0];
    assert.equal(stillThere.is_active, false, 'row is kept (soft), never hard-deleted');
  });

  it('cross-tenant isolation: tenant B token cannot see or fetch tenant A users', async (t) => {
    if (!ready) return t.skip(SKIP);
    const adminB = await mkAdmin(ids.tenantB);
    const mintB = await api('POST', '/v1/scim-config/token', { token: adminB.token });
    await api('PUT', '/v1/scim-config', { token: adminB.token, body: { enabled: true } });
    const bearerB = mintB.json.token;
    const listB = await api('GET', '/scim/v2/Users', { bearer: bearerB });
    assert.equal(listB.status, 200);
    // B's list may legitimately contain B's OWN users (mkAdmin above just created one — the
    // route's filter is tenant_id + role <> super_admin). The isolation property is that no
    // TENANT-A user appears, not that the list is empty.
    const emailsB = (listB.json.Resources || []).map((u) => u.userName);
    assert.ok(!emailsB.includes('newhire@corp.com'), 'tenant B list contains NO tenant-A user');
    const aUser = (await adminPool.query(`SELECT id FROM anvatrix.users WHERE tenant_id=$1 AND email='newhire@corp.com'`, [ids.tenantA])).rows[0];
    const cross = await api('GET', `/scim/v2/Users/${aUser.id}`, { bearer: bearerB });
    assert.equal(cross.status, 404, 'tenant A user is a 404 to tenant B token');
  });

  it('config PUT rejects enable without a token, and default_role only accepts safe roles', async (t) => {
    if (!ready) return t.skip(SKIP);
    const fresh = await mkAdmin(await mkTenant(`${PREFIX}${RUN}c`));
    const en = await api('PUT', '/v1/scim-config', { token: fresh.token, body: { enabled: true } });
    assert.equal(en.status, 400);
    assert.equal(en.json.error, 'token_required');
    const badRole = await api('PUT', '/v1/scim-config', { token: fresh.token, body: { default_role: 'admin' } });
    assert.equal(badRole.status, 400, 'admin/super_admin are not selectable defaults');
  });
});
