// ============================================================================
// §7.23 — custom field DEFINITIONS admin CRUD + RLS (Approach B). Live Neon,
// zzcftest- prefix, FK-safe teardown. SELF-SKIPS until migrate-custom-field-defs.sql
// + migrate:rls have run. Drives via HTTP on /v1/custom-fields + /v1/customers/field-defs.
// (The pure validateCustomFields coercion is covered by customFields.test.js.)
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzcftest-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP =
  'custom_field_definitions not migrated — run migrate-custom-field-defs.sql + migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const A = { tenant: null }; // real_estate tenant (8 preset fields)
const B = { tenant: null }; // loan_dsa tenant (different presets)

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try {
      json = JSON.parse(text);
    } catch {
      json = text;
    }
  }
  return { status: res.status, json };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['custom_field_definitions', 'notifications', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try {
      await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like);
    } catch {
      /* table absent */
    }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant(slug, industry) {
  return (
    await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, industry, billing_email, settings)
       VALUES ($1, $2, $3, $4, '{}'::jsonb) RETURNING id`,
      [slug, slug, industry, `${slug}@zzcf.invalid`],
    )
  ).rows[0].id;
}

async function mkUser(tenantId, role) {
  seq += 1;
  return (
    await adminPool.query(
      `INSERT INTO anvatrix.users
         (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
       VALUES ($1, $2, $3, $4, $5, $6, TRUE, TRUE) RETURNING id`,
      [
        tenantId,
        role,
        `${PREFIX}u${seq}`,
        `9650${String(seq).padStart(6, '0')}`,
        `${PREFIX}u${seq}@zzcf.invalid`,
        FAKE_HASH,
      ],
    )
  ).rows[0].id;
}

function token(id, tenantId, role) {
  return signAccessToken({
    id,
    tenant_id: tenantId,
    branch_id: null,
    role,
    name: 'u',
    email: 'u@zzcf.invalid',
    token_version: 1,
  });
}

before(async () => {
  ready =
    (await adminPool.query("SELECT to_regclass('anvatrix.custom_field_definitions') AS t"))
      .rows[0].t != null;
  if (!ready) return;
  await sweep();
  A.tenant = await mkTenant(`${PREFIX}a-${RUN}`, 'real_estate');
  B.tenant = await mkTenant(`${PREFIX}b-${RUN}`, 'loan_dsa');
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (ready) await sweep();
  } finally {
    if (server) await new Promise((r) => server.close(r));
    await adminPool.end();
  }
});

describe('§7.23 — custom field definitions CRUD', () => {
  it('GET materialises presets; POST/PATCH/DELETE; non-admin 403; dup 409; field-defs reflects it',
    async (t) => {
      if (!ready) return t.skip(SKIP);
      const adminTok = token(await mkUser(A.tenant, 'admin'), A.tenant, 'admin');
      const userTok = token(await mkUser(A.tenant, 'user'), A.tenant, 'user');

      // (a) admin GET → materialises the real_estate presets as editable rows.
      const list1 = await api('GET', '/v1/custom-fields', { token: adminTok });
      assert.equal(list1.status, 200);
      assert.ok(list1.json.fields.length >= 8, 'real_estate has >= 8 preset fields');
      assert.ok(list1.json.fields.every((f) => f.is_preset === true));
      assert.ok(list1.json.fields.every((f) => f.id), 'materialised → real DB rows');

      // (b) a non-admin is blocked from the manager API.
      assert.equal((await api('GET', '/v1/custom-fields', { token: userTok })).status, 403);
      assert.equal(
        (await api('POST', '/v1/custom-fields', {
          token: userTok,
          body: { label: 'X', type: 'string' },
        })).status,
        403,
      );

      // (c) admin POST → 201, key slugged from the label, is_preset false.
      const created = await api('POST', '/v1/custom-fields', {
        token: adminTok,
        body: { label: 'Carpet area', type: 'number', required: true },
      });
      assert.equal(created.status, 201);
      assert.equal(created.json.key, 'carpet_area');
      assert.equal(created.json.is_preset, false);
      assert.equal(created.json.required, true);
      const newId = created.json.id;

      // (d) duplicate key → 409.
      assert.equal(
        (await api('POST', '/v1/custom-fields', {
          token: adminTok,
          body: { label: 'Carpet area', type: 'string' },
        })).status,
        409,
      );

      // (e) PATCH label + required; the type stays put (immutable server-side).
      const patched = await api('PATCH', `/v1/custom-fields/${newId}`, {
        token: adminTok,
        body: { label: 'Carpet area (sqft)', required: false, type: 'string' },
      });
      assert.equal(patched.status, 200);
      assert.equal(patched.json.label, 'Carpet area (sqft)');
      assert.equal(patched.json.required, false);
      assert.equal(patched.json.type, 'number', 'type is immutable');

      // (f) the lead-form schema endpoint now returns the new field too.
      const defs = await api('GET', '/v1/customers/field-defs', { token: adminTok });
      assert.equal(defs.status, 200);
      assert.ok(defs.json.fields.some((f) => f.key === 'carpet_area'));

      // (g) soft DELETE → 204; gone from both the manager list and the lead-form schema.
      assert.equal(
        (await api('DELETE', `/v1/custom-fields/${newId}`, { token: adminTok })).status,
        204,
      );
      const list2 = await api('GET', '/v1/custom-fields', { token: adminTok });
      assert.ok(!list2.json.fields.some((f) => f.id === newId));
      const defs2 = await api('GET', '/v1/customers/field-defs', { token: adminTok });
      assert.ok(!defs2.json.fields.some((f) => f.key === 'carpet_area'));
    });

  it('RLS — tenant A definitions are invisible + unreachable from tenant B', async (t) => {
    if (!ready) return t.skip(SKIP);
    const aTok = token(await mkUser(A.tenant, 'admin'), A.tenant, 'admin');
    const bTok = token(await mkUser(B.tenant, 'admin'), B.tenant, 'admin');

    const made = await api('POST', '/v1/custom-fields', {
      token: aTok,
      body: { label: 'Secret A field', type: 'string' },
    });
    assert.equal(made.status, 201);

    // B's list (its own loan_dsa presets) must not contain A's field.
    const bList = await api('GET', '/v1/custom-fields', { token: bTok });
    assert.equal(bList.status, 200);
    assert.ok(!bList.json.fields.some((f) => f.key === 'secret_a_field'));

    // B cannot PATCH/DELETE A's row by id — the queries are tenant-scoped → 404.
    assert.equal(
      (await api('PATCH', `/v1/custom-fields/${made.json.id}`, {
        token: bTok,
        body: { label: 'hijack' },
      })).status,
      404,
    );
    assert.equal(
      (await api('DELETE', `/v1/custom-fields/${made.json.id}`, { token: bTok })).status,
      404,
    );
  });
});
