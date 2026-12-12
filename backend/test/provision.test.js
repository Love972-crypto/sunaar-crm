// ============================================================================
// Day 39 — self-serve tenant provisioning (POST /auth/provision). Full flow against
// live Neon with throwaway `zztplprov` tenants/emails, cleaned up after.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { generateSlug } = require('../src/services/provisionTenant');
const { REAL_ESTATE_CONFIG } = require('../src/services/templates');

const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const MARK = `zztplprov${RUN}`;
let server;
let BASE;

async function api(method, path, body) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: body === undefined ? {} : { 'content-type': 'application/json' },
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

async function seedVerifiedOtp(email) {
  await adminPool.query(
    `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at, used_at)
          VALUES ($1, 'x', now() + interval '10 minutes', now())`,
    [email]
  );
}

function body(suffix, over) {
  return {
    company: `${MARK} ${suffix} co`,
    city: 'Bengaluru',
    state_code: '29',
    name: 'Owner',
    mobile: '9876500000',
    email: `${MARK}-${suffix}@x.invalid`,
    password: 'secret12',
    industry_key: 'real_estate',
    plan_key: 'free',
    grievance_officer_name: 'Grievance Officer',
    grievance_officer_email: `${MARK}-grievance@x.invalid`,
    terms_accepted: true,
    data_authority_confirmed: true,
    ...(over || {}),
  };
}

async function sweep() {
  const like = [`${MARK}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const tbl of [
    'refresh_tokens', 'customer_stage_transitions', 'customer_sources', 'customers',
    'pipeline_stages', 'pipelines', 'tenant_subscriptions', 'users', 'branches',
  ]) {
    await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
  await adminPool.query('DELETE FROM anvatrix.otp_verifications WHERE email LIKE $1', like);
}

before(async () => {
  await sweep();
  await adminPool.query(
    `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
          VALUES ('real_estate', 'Real Estate', 1, $1, TRUE)
     ON CONFLICT (key) DO UPDATE SET config = EXCLUDED.config, is_active = TRUE`,
    [JSON.stringify(REAL_ESTATE_CONFIG)]
  );
  await new Promise((resolve) => {
    server = app.listen(0, resolve);
  });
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

describe('generateSlug', () => {
  const ok = /^[a-z0-9][a-z0-9-]{2,62}$/;
  it('produces a CHECK-valid slug from a normal name', () => {
    assert.equal(generateSlug('Acme Realty'), 'acme-realty');
    assert.ok(ok.test(generateSlug('Café Münchën')));
  });
  it('falls back for too-short / all-non-ASCII names', () => {
    assert.ok(ok.test(generateSlug('AB')));
    assert.ok(ok.test(generateSlug('श्री राम')));
  });
});

describe('POST /auth/provision', () => {
  it('FREE: provisions tenant + branch + super_admin + active sub + template (auto-login)', async () => {
    const b = body('f');
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    assert.ok(res.json.access_token && res.json.refresh_token);
    assert.equal(res.json.user.role, 'super_admin');
    const tid = res.json.user.tenant_id;
    assert.ok(tid);

    const t = (await adminPool.query(
      `SELECT plan, status, trial_ends_at FROM anvatrix.tenants WHERE id = $1`, [tid])).rows[0];
    assert.equal(t.plan, 'free');
    assert.equal(t.status, 'active');
    assert.equal(t.trial_ends_at, null);

    const br = (await adminPool.query(
      `SELECT name, code, is_default FROM anvatrix.branches WHERE tenant_id = $1`, [tid])).rows[0];
    assert.equal(br.code, 'HQ');
    assert.equal(br.is_default, true, 'the signup branch is the tenant default (Day 92)');

    const u = (await adminPool.query(
      `SELECT role, is_email_verified FROM anvatrix.users WHERE tenant_id = $1`, [tid])).rows[0];
    assert.equal(u.is_email_verified, true);

    const sub = (await adminPool.query(
      `SELECT status FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`, [tid])).rows[0];
    assert.equal(sub.status, 'active');

    const n = async (tbl) => (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.${tbl} WHERE tenant_id = $1`, [tid])).rows[0].n;
    assert.equal(await n('pipelines'), 1);
    assert.equal(await n('pipeline_stages'), 9);
    // Clean start: provisionTenant applies the template with includeSampleData:false — the
    // pipeline + 9 stages seed but NO demo leads, so a real signup opens an empty workspace.
    assert.equal(await n('customers'), 0);

    const leavePolicyReady = (await adminPool.query(
      `SELECT to_regclass('anvatrix.leave_types') IS NOT NULL
              AND EXISTS (
                SELECT 1 FROM information_schema.columns
                 WHERE table_schema='anvatrix' AND table_name='leave_types'
                   AND column_name='is_active'
              ) AS ready`
    )).rows[0].ready === true;
    if (leavePolicyReady) {
      const leaveRows = (await adminPool.query(
        `SELECT count(*)::int AS total,
                count(*) FILTER (WHERE is_active)::int AS active,
                array_agg(key ORDER BY key) AS keys
           FROM anvatrix.leave_types WHERE tenant_id=$1`,
        [tid]
      )).rows[0];
      assert.equal(leaveRows.total, 1, 'only the reserved COMP_OFF identity is provisioned');
      assert.equal(leaveRows.active, 0, 'COMP_OFF starts archived until the company opts in');
      assert.deepEqual(leaveRows.keys, ['COMP_OFF']);
    }
  });

  it('STARTER: provisions a 7-day card-free TRIAL (status=trial, trial_ends_at set)', async () => {
    const b = body('s', { plan_key: 'starter' });
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    const tid = res.json.user.tenant_id;
    const t = (await adminPool.query(
      `SELECT plan, status, trial_ends_at FROM anvatrix.tenants WHERE id = $1`, [tid])).rows[0];
    assert.equal(t.plan, 'starter');
    assert.equal(t.status, 'trial');
    assert.notEqual(t.trial_ends_at, null);
    const sub = (await adminPool.query(
      `SELECT status FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`, [tid])).rows[0];
    assert.equal(sub.status, 'trial');
  });

  it('rejects a duplicate email with 409', async () => {
    const b = body('f'); // same email as the FREE test (already provisioned)
    await seedVerifiedOtp(b.email);
    assert.equal((await api('POST', '/auth/provision', b)).status, 409);
  });

  it('provisions industry_key=edutech (enabled 2026-06-16 per owner decision)', async () => {
    const b = body('e', { industry_key: 'edutech' });
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    assert.ok(res.json.access_token && res.json.refresh_token);
    assert.equal(res.json.user.role, 'super_admin');
  });

  it('rejects an un-verified email with 400 email_not_verified', async () => {
    const res = await api('POST', '/auth/provision', body('nv')); // no OTP seeded
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'email_not_verified');
  });

  it('persists the DPDP signup-consent record (timestamp + version + default-false marketing)', async () => {
    const b = body('consent');
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    const row = (await adminPool.query(
      `SELECT signup_consent_at, signup_terms_version, marketing_optin
         FROM anvatrix.tenants WHERE id = $1`, [res.json.user.tenant_id])).rows[0];
    assert.notEqual(row.signup_consent_at, null, 'consent timestamp recorded');
    assert.equal(row.signup_terms_version, 'v1.0');
    assert.equal(row.marketing_optin, false, 'marketing defaults FALSE when omitted');
  });

  it('records marketing_optin=true only when explicitly opted in', async () => {
    const b = body('mktg', { marketing_optin: true });
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    const row = (await adminPool.query(
      `SELECT marketing_optin FROM anvatrix.tenants WHERE id = $1`, [res.json.user.tenant_id])).rows[0];
    assert.equal(row.marketing_optin, true);
  });

  it('rejects provision with 400 when terms are not accepted (curl-proof gate)', async () => {
    const b = body('noterms', { terms_accepted: false });
    await seedVerifiedOtp(b.email);
    assert.equal((await api('POST', '/auth/provision', b)).status, 400);
  });

  it('rejects provision with 400 when data-authority is not confirmed', async () => {
    const b = body('noauth');
    delete b.data_authority_confirmed;
    await seedVerifiedOtp(b.email);
    assert.equal((await api('POST', '/auth/provision', b)).status, 400);
  });

  // Day 142 (DPDP §13.3) — the Grievance Officer is mandatory at signup and persisted.
  it('rejects provision with 400 when the grievance officer is missing', async () => {
    const b = body('nogrievance');
    delete b.grievance_officer_name;
    delete b.grievance_officer_email;
    await seedVerifiedOtp(b.email);
    assert.equal((await api('POST', '/auth/provision', b)).status, 400);
  });

  it('persists the grievance officer into tenants.settings (lowercased email)', async () => {
    const b = body('grievance', { grievance_officer_email: 'Officer.UP@Example.COM', grievance_officer_name: 'D. P. Officer' });
    await seedVerifiedOtp(b.email);
    const res = await api('POST', '/auth/provision', b);
    assert.equal(res.status, 200);
    const row = (await adminPool.query(
      `SELECT settings FROM anvatrix.tenants WHERE id = $1`, [res.json.user.tenant_id])).rows[0];
    assert.equal(row.settings.grievance_officer_name, 'D. P. Officer');
    assert.equal(row.settings.grievance_officer_email, 'officer.up@example.com');
  });
});
