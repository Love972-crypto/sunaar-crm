'use strict';
// D206 — pagination-total regression: COUNT(*) OVER() returns NO row on an empty page,
// so paging one past the end used to report total 0 (Flutter's `hasMore => page*limit <
// total` then lies). The fixed routes fall back to a plain COUNT in exactly that case.
// Recipe per the D203 review: page 1 / one-past-last, asserted on the top-traffic route.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzpgt-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
let server;
let BASE;
const ids = {};

async function api(path, token) {
  const res = await fetch(`${BASE}${path}`, { headers: { authorization: `Bearer ${token}` } });
  return { status: res.status, json: await res.json() };
}

async function sweep() {
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  await sweep();
  const slug = `${PREFIX}${RUN}`;
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zzpgt.invalid`]
  )).rows[0].id;
  const adminId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'admin','A',$2,$3,$4,TRUE,TRUE) RETURNING id`,
    [ids.tenant, ('9' + RUN).slice(0, 10) + '77', `${slug}-a@zzpgt.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.token = signAccessToken({
    id: adminId, tenant_id: ids.tenant, branch_id: null, role: 'admin',
    name: 'A', email: 'a@x', token_version: 1,
  });
  for (let i = 0; i < 3; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage) VALUES ($1,$2,'lead')`,
      [ids.tenant, `${PREFIX}lead-${i}`]
    );
  }
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { await sweep(); }
  finally {
    if (server) await new Promise((r) => server.close(r));
    const { pool } = require('../src/db');
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('pagination total stays truthful past the last page (D206)', () => {
  it('page 1 reports the real total', async () => {
    const r = await api('/v1/customers?page=1&limit=2', ids.token);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.total, 3);
    assert.equal(r.json.data.length, 2);
  });

  it('one-past-last page still reports the real total (was 0 before the fix)', async () => {
    const r = await api('/v1/customers?page=99&limit=2', ids.token);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.data.length, 0);
    assert.equal(r.json.total, 3, 'empty page must NOT flip the total to 0');
  });
});
