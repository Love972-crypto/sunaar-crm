'use strict';
// ============================================================================
// Emails are stored lowercase everywhere and login is case-insensitive (owner order 22-Aug-2026).
// Live Neon, zz-email- prefix. Self-skips until migrate-email-lowercase.sql has installed the
// per-column triggers (probed on pg_trigger) so a pre-migration DB never reports a false failure.
// ============================================================================
process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const bcrypt = require('bcryptjs');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');

const PREFIX = 'zz-email-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const PASSWORD = 'Zz-email-pass-123';
const SKIP = 'email-lowercase triggers not migrated — run migrate-email-lowercase.sql';

const ids = { tenant: null, user: null };
let server;
let BASE;
let ready = false;

async function api(method, path, body) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: { 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const tbl of ['refresh_tokens', 'customers', 'users']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  ready = (await adminPool.query(
    "SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_lc_users_email') AS r",
  )).rows[0].r === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id',
    [SLUG, 'ZZ Email Case', `Billing.${RUN}@ZZ-Email.Invalid`],
  )).rows[0].id;
  const hash = await bcrypt.hash(PASSWORD, 4);
  ids.user = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1, 'admin', 'ZZ Email Admin', $2, $3, $4, TRUE, TRUE) RETURNING id`,
    [ids.tenant, `9540${Math.floor(Math.random() * 1e6)}`, `Mixed.Case.${RUN}@ZZ-Email.Invalid`, hash],
  )).rows[0].id;
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('emails are stored lowercase and login is case-insensitive', () => {
  it('users.email and tenants.billing_email land lowercase however they were written', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = (await adminPool.query('SELECT email::text AS email FROM anvatrix.users WHERE id = $1', [ids.user])).rows[0];
    assert.equal(u.email, `mixed.case.${RUN}@zz-email.invalid`);
    const tn = (await adminPool.query('SELECT billing_email::text AS e FROM anvatrix.tenants WHERE id = $1', [ids.tenant])).rows[0];
    assert.equal(tn.e, `billing.${RUN}@zz-email.invalid`);
    // An UPDATE written in caps is normalised too (and trimmed).
    await adminPool.query('UPDATE anvatrix.users SET email = $2 WHERE id = $1', [ids.user, `  MIXED.case.${RUN}@ZZ-EMAIL.invalid `]);
    const again = (await adminPool.query('SELECT email::text AS email FROM anvatrix.users WHERE id = $1', [ids.user])).rows[0];
    assert.equal(again.email, `mixed.case.${RUN}@zz-email.invalid`);
  });

  it('login succeeds with the email typed in caps, lowercase, or mixed case', async (t) => {
    if (!ready) return t.skip(SKIP);
    for (const typed of [
      `MIXED.CASE.${RUN}@ZZ-EMAIL.INVALID`,
      `mixed.case.${RUN}@zz-email.invalid`,
      `Mixed.Case.${RUN}@Zz-Email.Invalid`,
    ]) {
      // eslint-disable-next-line no-await-in-loop
      const res = await api('POST', '/auth/login', { email: typed, password: PASSWORD });
      assert.equal(res.status, 200, `${typed}: ${JSON.stringify(res.json)}`);
      assert.equal(res.json.user.email, `mixed.case.${RUN}@zz-email.invalid`);
    }
  });

  it('a customer email written in caps is stored lowercase (email + email_normalized)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const row = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, email)
       VALUES ($1, 'ZZ Email Lead', $2, $3) RETURNING email::text AS email`,
      [ids.tenant, `+9198${Math.floor(Math.random() * 1e8)}`, `Lead.${RUN}@Example.COM`],
    )).rows[0];
    assert.equal(row.email, `lead.${RUN}@example.com`);
  });
});
