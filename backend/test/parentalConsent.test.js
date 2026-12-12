// ============================================================================
// Day 143 — Children's consent / parental verification (Sprint 29 · DPDP §9). Coverage for
// routes/parentalConsent.js (/v1/dpdp/parental-consent) + the messages.js enforcement gate:
//   • GET status: edu-tech lead required=true; non-edu-tech required=false
//   • POST send: records guardian + stores a hashed OTP (customer-bound key)
//   • POST verify: wrong code → 400; correct code → stamps parental_consent_verified_at
//   • enforcement: WhatsApp send to an UNVERIFIED edu-tech lead → 422 parental_consent_required;
//     after verify the parental gate no longer fires
// Live Neon DB, ONLY `zz143pc-` rows. SELF-SKIPS if the columns aren't migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { sha256 } = require('../src/services/tokens');
const { otpKey } = require('../src/services/parentalConsent');

const PREFIX = 'zz143pc-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.customers.parental_consent_verified_at not migrated';

let server; let BASE; let ready = false;
const ids = { eduTenant: null, normalTenant: null, eduAgent: null, eduCust: null, normalCust: null };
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

function mint(tenantId, u) {
  return signAccessToken({ id: u.id, tenant_id: tenantId, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

async function seedCode(customerId, code) {
  await adminPool.query(
    `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at)
     VALUES ($1, $2, now() + interval '10 minutes')`,
    [otpKey(customerId), sha256(code)]
  );
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.otp_verifications WHERE email LIKE 'pcons:%' AND email IN (
    SELECT 'pcons:' || id FROM anvatrix.customers WHERE ${inZz})`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.customer_communications WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  ready = !!(await adminPool.query(
    `SELECT EXISTS(SELECT 1 FROM information_schema.columns
       WHERE table_schema='anvatrix' AND table_name='customers' AND column_name='parental_consent_verified_at') AS r`
  )).rows[0].r;
  if (!ready) return;
  await sweep();
  const mkTenant = async (slug, industry) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [slug, slug, `${slug}@zz143pc.invalid`, industry]
  )).rows[0].id;
  ids.eduTenant = await mkTenant(`${PREFIX}${RUN}-edu`, 'edutech');
  ids.normalTenant = await mkTenant(`${PREFIX}${RUN}-norm`, 'real_estate');

  const mkUser = async (tenantId, role, label) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [tenantId, role, label, `97${Math.floor(Math.random() * 100000000)}`, `${PREFIX}${RUN}-${label}@zz143pc.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.eduAdmin = await mkUser(ids.eduTenant, 'admin', 'eduadmin');
  ids.normalAdmin = await mkUser(ids.normalTenant, 'admin', 'normadmin');
  tokens.eduAdmin = mint(ids.eduTenant, { id: ids.eduAdmin, role: 'admin', name: 'EduAdmin', email: 'e@x' });
  tokens.normalAdmin = mint(ids.normalTenant, { id: ids.normalAdmin, role: 'admin', name: 'NormAdmin', email: 'n@x' });

  const mkCust = async (tenantId, name, phone) => (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, phone_e164) VALUES ($1,$2,'lead',$3) RETURNING id`,
    [tenantId, `${PREFIX}${name}`, phone]
  )).rows[0].id;
  ids.eduCust = await mkCust(ids.eduTenant, 'student-lead', '+919810000111');
  ids.normalCust = await mkCust(ids.normalTenant, 'normal-lead', '+919810000222');

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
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

describe('parental-consent', () => {
  it('status: edu-tech lead is required+unverified; non-edu-tech is not required', async (t) => {
    if (!ready) return t.skip(SKIP);
    const edu = await api('GET', `/v1/dpdp/parental-consent/${ids.eduCust}`, { token: tokens.eduAdmin });
    assert.equal(edu.status, 200);
    assert.equal(edu.json.parental_consent.required, true);
    assert.equal(edu.json.parental_consent.verified, false);

    const norm = await api('GET', `/v1/dpdp/parental-consent/${ids.normalCust}`, { token: tokens.normalAdmin });
    assert.equal(norm.status, 200);
    assert.equal(norm.json.parental_consent.required, false);
  });

  it('send records the guardian + stores a hashed OTP under the customer-bound key', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/dpdp/parental-consent/${ids.eduCust}/send`, {
      token: tokens.eduAdmin, body: { guardian_name: 'Parent One', guardian_email: 'Parent.One@Example.com' },
    });
    assert.equal(r.status, 200);
    // guardian persisted (lowercased email), and a hashed code stored under pcons:<id>
    const cust = (await adminPool.query(
      `SELECT guardian_name, guardian_email FROM anvatrix.customers WHERE id = $1`, [ids.eduCust])).rows[0];
    assert.equal(cust.guardian_name, 'Parent One');
    assert.equal(cust.guardian_email, 'parent.one@example.com');
    const otp = await adminPool.query(
      `SELECT code_hash FROM anvatrix.otp_verifications WHERE email = $1`, [otpKey(ids.eduCust)]);
    assert.equal(otp.rows.length, 1);
    assert.notEqual(otp.rows[0].code_hash, '');
  });

  it('rejects a guardian_email that belongs to a workspace user (anti self-attestation)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // The agent tries to route the OTP to their OWN inbox to forge parental consent.
    const ownEmail = `${PREFIX}${RUN}-eduadmin@zz143pc.invalid`;
    const r = await api('POST', `/v1/dpdp/parental-consent/${ids.eduCust}/send`, {
      token: tokens.eduAdmin, body: { guardian_name: 'Sneaky Agent', guardian_email: ownEmail },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'guardian_email_internal');
  });

  it('verify: wrong code → 400; correct code → stamps consent; status flips to verified', async (t) => {
    if (!ready) return t.skip(SKIP);
    // make sure a guardian is set (previous test) then seed a known code
    await adminPool.query(`DELETE FROM anvatrix.otp_verifications WHERE email = $1`, [otpKey(ids.eduCust)]);
    await seedCode(ids.eduCust, '424242');

    const wrong = await api('POST', `/v1/dpdp/parental-consent/${ids.eduCust}/verify`, { token: tokens.eduAdmin, body: { code: '000000' } });
    assert.equal(wrong.status, 400);
    assert.equal(wrong.json.error, 'otp_invalid');

    const ok = await api('POST', `/v1/dpdp/parental-consent/${ids.eduCust}/verify`, { token: tokens.eduAdmin, body: { code: '424242' } });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.verified, true);
    assert.ok(ok.json.parental_consent_verified_at);

    const status = await api('GET', `/v1/dpdp/parental-consent/${ids.eduCust}`, { token: tokens.eduAdmin });
    assert.equal(status.json.parental_consent.verified, true);

    // Accountability — a 'customer.parental_consent_verified' audit event records WHO approved.
    const ev = await adminPool.query(
      `SELECT actor_user_id, payload FROM anvatrix.domain_events
        WHERE tenant_id = $1 AND event_type = 'customer.parental_consent_verified' AND entity_id = $2`,
      [ids.eduTenant, ids.eduCust]);
    assert.equal(ev.rows.length, 1, 'exactly one parental-consent audit event');
    assert.equal(ev.rows[0].actor_user_id, ids.eduAdmin, 'audit records the verifying user');
  });

  it('verify fails with guardian_not_set when no guardian email is on file', async (t) => {
    if (!ready) return t.skip(SKIP);
    const noGuardian = await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage) VALUES ($1,$2,'lead') RETURNING id`,
      [ids.eduTenant, `${PREFIX}noguardian`])
      .then((r) => r.rows[0].id);
    const r = await api('POST', `/v1/dpdp/parental-consent/${noGuardian}/verify`, { token: tokens.eduAdmin, body: { code: '123456' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'guardian_not_set');
  });

  it('ENFORCEMENT: WhatsApp send to an unverified edu-tech lead is blocked; an unrelated tenant is not', async (t) => {
    if (!ready) return t.skip(SKIP);
    // fresh unverified edu-tech lead
    const lead = await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, phone_e164) VALUES ($1,$2,'lead',$3) RETURNING id`,
      [ids.eduTenant, `${PREFIX}block-lead`, '+919810000333'])
      .then((r) => r.rows[0].id);

    const blocked = await api('POST', `/v1/customers/${lead}/messages`, {
      token: tokens.eduAdmin, body: { messageType: 'transactional', text: 'hello' },
    });
    assert.equal(blocked.status, 422);
    assert.equal(blocked.json.error, 'send_blocked');
    assert.equal(blocked.json.reason, 'parental_consent_required');

    // a non-edu-tech tenant's lead is NOT blocked by the parental gate (it proceeds to the WA gate,
    // which fails for an unrelated reason — anything but parental_consent_required is fine here).
    const other = await api('POST', `/v1/customers/${ids.normalCust}/messages`, {
      token: tokens.normalAdmin, body: { messageType: 'transactional', text: 'hello' },
    });
    assert.notEqual(other.json?.reason, 'parental_consent_required');
  });

  it('after verifying, the WhatsApp send is no longer blocked by the parental gate', async (t) => {
    if (!ready) return t.skip(SKIP);
    // eduCust was verified in an earlier test; the parental gate must not fire for it now.
    const r = await api('POST', `/v1/customers/${ids.eduCust}/messages`, {
      token: tokens.eduAdmin, body: { messageType: 'transactional', text: 'hello' },
    });
    assert.notEqual(r.json?.reason, 'parental_consent_required',
      'a verified edu-tech lead passes the parental gate (may still block for WA-config reasons)');
  });
});
