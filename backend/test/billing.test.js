// ============================================================================
// Sprint 7 / Day 31 — billing DB foundation (§7.15). Plan catalog + RLS isolation.
// ============================================================================
// REQUIRES `npm run migrate` (subscription_plans seed + tenant_subscriptions) AND
// `npm run migrate:rls` (the tenant policy). Safe against live Neon — only `zz13test-`
// tenants + their subscriptions. No HTTP routes yet (those are Day 32, after Razorpay keys).

const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz13test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;

const ids = { tenantA: null, tenantB: null, freePlan: null, starterPlan: null, adminA: null, memberA: null };
const tokens = {};
let server;
let BASE;
// GST-invoice issuance regression (Day-34 path). `gstReady` gates on the GST tables existing on
// the test DB (migrate-gst-invoice-tables.sql); `seededPlatformGst` tracks whether THIS run had
// to insert the single platform (seller) gst_settings row, so after() only deletes its own.
let gstReady = false;
let seededPlatformGst = false;

async function api(method, path, { token, body, headers } = {}) {
  const h = { ...(headers || {}) };
  if (token) h.authorization = `Bearer ${token}`;
  if (body !== undefined) h['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

// The tenant-scoped req.db COMMITs on the response 'finish' event — a hair AFTER the client
// has the reply. A cross-tenant adminPool read fired immediately can race that commit, so poll.
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

const mint = (u) => signAccessToken({
  id: u.id, tenant_id: u.tenantId, branch_id: null,
  role: u.role, name: u.name, email: u.email, token_version: 1,
});

// Run fn as anvatrix_app with a tenant context set (txn-local), then rollback — so the
// RLS policy on tenant_subscriptions actually engages for the probe.
async function withTenantContext(tenantId, fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    return await fn(client);
  } finally {
    try { await client.query('ROLLBACK'); } catch { /* ignore */ }
    client.release();
  }
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // GST invoices first (children of the zz tenants). Wrapped: the GST tables may not exist on a
  // test DB that hasn't run migrate-gst-invoice-tables.sql — their absence must not abort teardown.
  try {
    await adminPool.query(`DELETE FROM anvatrix.invoice_line_items WHERE ${inZz}`, like);
    await adminPool.query(`DELETE FROM anvatrix.billing_invoices WHERE ${inZz}`, like);
  } catch { /* GST tables absent on this DB */ }
  await adminPool.query(`DELETE FROM anvatrix.tenant_subscriptions WHERE ${inZz}`, like);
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

  ids.freePlan = (await adminPool.query(
    `SELECT id FROM anvatrix.subscription_plans WHERE code = 'free'`
  )).rows[0]?.id;
  assert.ok(ids.freePlan, 'the free plan must be seeded (run npm run migrate)');

  const mkTenant = async (slug, name) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zz13test.invalid`]
  )).rows[0].id;
  ids.tenantA = await mkTenant(SLUG_A, 'ZZ13 A');
  ids.tenantB = await mkTenant(SLUG_B, 'ZZ13 B');

  const mkSub = (t) => adminPool.query(
    `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status) VALUES ($1,$2,'trial')`,
    [t, ids.freePlan]
  );
  await mkSub(ids.tenantA);
  await mkSub(ids.tenantB);

  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,'x_not_a_real_hash',TRUE) RETURNING id`,
    [ids.tenantA, role, label, mobile, `${PREFIX}${RUN}-${label}@zz13test.invalid`]
  )).rows[0].id;
  ids.adminA = await mkUser('admin', 'adminA', '9510000001');
  ids.memberA = await mkUser('user', 'memberA', '9510000002');
  tokens.adminA = mint({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.memberA = mint({ id: ids.memberA, tenantId: ids.tenantA, role: 'user', name: 'memberA', email: 'm@x' });

  // A paid plan id (the GST-invoice charge path joins plan_id → subscription_plans.code) + a probe
  // for the GST tables; the charged-invoice test self-skips when they aren't migrated on this DB.
  ids.starterPlan = (await adminPool.query(
    `SELECT id FROM anvatrix.subscription_plans WHERE code = 'starter'`
  )).rows[0]?.id;
  const reg = (await adminPool.query(
    `SELECT to_regclass('anvatrix.billing_invoices') AS inv, to_regclass('anvatrix.gst_settings') AS gst`
  )).rows[0];
  gstReady = !!(reg.inv && reg.gst);
  if (gstReady) {
    // createInvoice() loud-fails without the single platform (seller) gst_settings row. Seed a
    // throwaway one ONLY if the DB has none — never clobber a real seeded seller profile.
    const has = await adminPool.query(`SELECT 1 FROM anvatrix.gst_settings WHERE scope = 'platform' LIMIT 1`);
    if (!has.rows.length) {
      await adminPool.query(
        `INSERT INTO anvatrix.gst_settings (scope, legal_name, trade_name, gstin, state_code, email)
         VALUES ('platform', 'ZZ13 Test Seller', 'Anvatrix', '29ABCDE1234F1Z5', '29', 'billing@zz13test.invalid')`
      );
      seededPlatformGst = true;
    }
  }

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    await sweep();
    // Remove the throwaway platform seller row ONLY if THIS run created it (never a real one).
    if (seededPlatformGst) {
      await adminPool.query(
        `DELETE FROM anvatrix.gst_settings WHERE scope = 'platform' AND legal_name = 'ZZ13 Test Seller'`
      );
    }
  } finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('subscription_plans catalog (seeded)', () => {
  it('seeds the 4 plans in order with limits', async () => {
    const { rows } = await adminPool.query(
      `SELECT code, price_monthly::float8 AS pm, limits, is_public FROM anvatrix.subscription_plans ORDER BY sort_order`
    );
    assert.deepEqual(rows.map((r) => r.code), ['free', 'starter', 'growth', 'enterprise']);
    const by = Object.fromEntries(rows.map((r) => [r.code, r]));
    assert.equal(by.free.limits.max_users, 3);
    assert.equal(by.free.limits.max_leads, 500);
    assert.equal(by.free.pm, 0);
    assert.equal(by.starter.pm, 799);
    assert.equal(by.growth.pm, 999);
    assert.equal(by.growth.limits.max_users, 50);
    assert.equal(by.enterprise.limits.max_users, null, 'enterprise = unlimited');
    // Enterprise is a transparently-priced, self-serve plan (NO "custom"/"contact sales").
    assert.equal(by.enterprise.pm, 1499, 'enterprise has a real, transparent price');
  });
});

describe('tenant_subscriptions RLS isolation', () => {
  it('a tenant sees ONLY its own subscription under the app role', async () => {
    const a = await withTenantContext(ids.tenantA, (c) =>
      c.query(`SELECT tenant_id FROM anvatrix.tenant_subscriptions`));
    assert.equal(a.rows.length, 1, 'exactly one row visible (RLS scoped)');
    assert.equal(a.rows[0].tenant_id, ids.tenantA, 'and it is THIS tenant');
  });
  it('UNIQUE(tenant_id) blocks a 2nd subscription for the same tenant', async () => {
    await assert.rejects(
      adminPool.query(
        `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status) VALUES ($1,$2,'active')`,
        [ids.tenantA, ids.freePlan]
      ),
      (e) => e.code === '23505'
    );
  });
});

describe('GET /v1/billing/plans', () => {
  it('any member sees the catalog (4 plans, ordered, prices as numbers)', async () => {
    const r = await api('GET', '/v1/billing/plans', { token: tokens.memberA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.plans.map((p) => p.code), ['free', 'starter', 'growth', 'enterprise']);
    const starter = r.json.plans.find((p) => p.code === 'starter');
    assert.equal(starter.price_monthly, 799);
    assert.equal(typeof starter.price_monthly, 'number', 'NUMERIC cast to number');
    assert.equal(starter.features.whatsapp, true);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/billing/plans')).status, 401);
  });
});

describe('GET /v1/billing/subscription', () => {
  it('admin sees THIS tenant current subscription (free, trial)', async () => {
    const r = await api('GET', '/v1/billing/subscription', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(r.json.subscription, 'subscription present');
    assert.equal(r.json.subscription.plan_code, 'free');
    assert.equal(r.json.subscription.status, 'trial');
  });
  it('a plain member CANNOT read billing → 403', async () => {
    assert.equal((await api('GET', '/v1/billing/subscription', { token: tokens.memberA })).status, 403);
  });
});

describe('POST /v1/billing/subscription (Razorpay mocked)', () => {
  it('a plain member CANNOT subscribe → 403', async () => {
    const r = await api('POST', '/v1/billing/subscription', {
      token: tokens.memberA, body: { plan_code: 'starter', billing_cycle: 'monthly' },
    });
    assert.equal(r.status, 403);
  });
  it('a non-paid plan_code (free) → 400', async () => {
    const r = await api('POST', '/v1/billing/subscription', {
      token: tokens.adminA, body: { plan_code: 'free', billing_cycle: 'monthly' },
    });
    assert.equal(r.status, 400);
  });
  it('admin subscribes to Starter → 201, Razorpay ids stored, status maps to trial', async () => {
    const rzp = require('../src/services/razorpay');
    const orig = (await adminPool.query(
      `SELECT razorpay_plan_id_monthly AS v FROM anvatrix.subscription_plans WHERE code = 'starter'`)).rows[0].v;
    await adminPool.query(
      `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = 'plan_zz13test' WHERE code = 'starter'`);
    mock.method(rzp, 'createCustomer', async () => ({ id: 'cust_zz13test' }));
    mock.method(rzp, 'createSubscription', async () => ({ id: 'sub_zz13test', status: 'created', short_url: 'https://rzp.io/i/test' }));
    try {
      const r = await api('POST', '/v1/billing/subscription', {
        token: tokens.adminA, body: { plan_code: 'starter', billing_cycle: 'monthly', seats: 5 },
      });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      assert.equal(r.json.subscription_id, 'sub_zz13test');
      assert.ok(typeof r.json.key_id === 'string' && r.json.key_id.length > 0, 'public key_id returned');
      const rows = await eventually(async () => {
        const { rows: r } = await adminPool.query(
          `SELECT status, seats, razorpay_subscription_id, razorpay_customer_id
             FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`, [ids.tenantA]);
        return r[0] && r[0].razorpay_subscription_id === 'sub_zz13test' ? r : null;
      });
      assert.ok(rows, 'subscription row committed');
      assert.equal(rows[0].razorpay_subscription_id, 'sub_zz13test');
      assert.equal(rows[0].razorpay_customer_id, 'cust_zz13test');
      assert.equal(rows[0].seats, 5);
      assert.equal(rows[0].status, 'trial', "'created' → 'trial' (pending mandate)");
    } finally {
      mock.restoreAll();
      await adminPool.query(
        `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = $1 WHERE code = 'starter'`, [orig]);
    }
  });
  it('admin subscribes to Enterprise → 201 (transparent self-serve tier, no "contact sales")', async () => {
    const rzp = require('../src/services/razorpay');
    const orig = (await adminPool.query(
      `SELECT razorpay_plan_id_monthly AS v FROM anvatrix.subscription_plans WHERE code = 'enterprise'`)).rows[0].v;
    await adminPool.query(
      `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = 'plan_zz13ent' WHERE code = 'enterprise'`);
    mock.method(rzp, 'createCustomer', async () => ({ id: 'cust_zz13ent' }));
    mock.method(rzp, 'createSubscription', async () => ({ id: 'sub_zz13ent', status: 'created' }));
    try {
      const r = await api('POST', '/v1/billing/subscription', {
        token: tokens.adminA, body: { plan_code: 'enterprise', billing_cycle: 'monthly' },
      });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      assert.equal(r.json.subscription_id, 'sub_zz13ent');
      const rows = await eventually(async () => {
        const { rows: r } = await adminPool.query(
          `SELECT s.razorpay_subscription_id, p.code AS plan_code
             FROM anvatrix.tenant_subscriptions s JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
            WHERE s.tenant_id = $1`, [ids.tenantA]);
        return r[0] && r[0].razorpay_subscription_id === 'sub_zz13ent' ? r : null;
      });
      assert.ok(rows, 'enterprise subscription row committed');
      assert.equal(rows[0].plan_code, 'enterprise');
    } finally {
      mock.restoreAll();
      await adminPool.query(
        `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = $1 WHERE code = 'enterprise'`, [orig]);
    }
  });
  it('a paid plan with no Razorpay plan_id → 400 plan_not_configured (graceful, no crash)', async () => {
    const orig = (await adminPool.query(
      `SELECT razorpay_plan_id_monthly AS v FROM anvatrix.subscription_plans WHERE code = 'enterprise'`)).rows[0].v;
    await adminPool.query(
      `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = NULL WHERE code = 'enterprise'`);
    try {
      const r = await api('POST', '/v1/billing/subscription', {
        token: tokens.adminA, body: { plan_code: 'enterprise', billing_cycle: 'monthly' },
      });
      assert.equal(r.status, 400);
      assert.equal(r.json.error, 'plan_not_configured');
    } finally {
      await adminPool.query(
        `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = $1 WHERE code = 'enterprise'`, [orig]);
    }
  });
});

describe('POST /v1/billing/webhook', () => {
  it('a bad / missing signature → 400', async () => {
    const r = await api('POST', '/v1/billing/webhook', {
      headers: { 'x-razorpay-signature': 'deadbeef' },
      body: { event: 'subscription.activated', payload: { subscription: { entity: { id: 'x', status: 'active' } } } },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_signature');
  });
  it('a valid signature flips the subscription to active', async () => {
    const rzp = require('../src/services/razorpay');
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions SET razorpay_subscription_id = 'sub_zz13hook', status = 'trial' WHERE tenant_id = $1`,
      [ids.tenantA]);
    mock.method(rzp, 'verifyWebhookSignature', () => true);
    try {
      const r = await api('POST', '/v1/billing/webhook', {
        headers: { 'x-razorpay-signature': 'ok' },
        body: { event: 'subscription.activated', payload: { subscription: { entity: { id: 'sub_zz13hook', status: 'active' } } } },
      });
      assert.equal(r.status, 200, JSON.stringify(r.json));
      const { rows } = await adminPool.query(
        `SELECT status FROM anvatrix.tenant_subscriptions WHERE razorpay_subscription_id = 'sub_zz13hook'`);
      assert.equal(rows[0].status, 'active', 'webhook activated the subscription');
    } finally {
      mock.restoreAll();
    }
  });
});

// ── bug-hunt regressions (payment correctness) ─────────────────────────────────
describe('billing — bug-hunt regressions', () => {
  it('subscription.authenticated maps to trial, NOT active (no charge yet)', async () => {
    const rzp = require('../src/services/razorpay');
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions SET razorpay_subscription_id = 'sub_zz13auth', status = 'trial' WHERE tenant_id = $1`,
      [ids.tenantA]);
    mock.method(rzp, 'verifyWebhookSignature', () => true);
    try {
      const r = await api('POST', '/v1/billing/webhook', {
        headers: { 'x-razorpay-signature': 'ok' },
        body: { event: 'subscription.authenticated', payload: { subscription: { entity: { id: 'sub_zz13auth', status: 'authenticated' } } } },
      });
      assert.equal(r.status, 200);
      const { rows } = await adminPool.query(
        `SELECT status FROM anvatrix.tenant_subscriptions WHERE razorpay_subscription_id = 'sub_zz13auth'`);
      assert.equal(rows[0].status, 'trial', 'mandate-authorized is not yet paid');
    } finally {
      mock.restoreAll();
    }
  });

  it('a stale active event does NOT resurrect a cancelled subscription', async () => {
    const rzp = require('../src/services/razorpay');
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions SET razorpay_subscription_id = 'sub_zz13ord', status = 'cancelled' WHERE tenant_id = $1`,
      [ids.tenantA]);
    mock.method(rzp, 'verifyWebhookSignature', () => true);
    try {
      const r = await api('POST', '/v1/billing/webhook', {
        headers: { 'x-razorpay-signature': 'ok' },
        body: { event: 'subscription.charged', payload: { subscription: { entity: { id: 'sub_zz13ord', status: 'active' } } } },
      });
      assert.equal(r.status, 200);
      const { rows } = await adminPool.query(
        `SELECT status FROM anvatrix.tenant_subscriptions WHERE razorpay_subscription_id = 'sub_zz13ord'`);
      assert.equal(rows[0].status, 'cancelled', 'terminal state preserved');
    } finally {
      mock.restoreAll();
    }
  });

  it('a stale NON-active event (halted) does NOT resurrect an expired subscription', async () => {
    const rzp = require('../src/services/razorpay');
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions SET razorpay_subscription_id = 'sub_zz13hlt', status = 'expired' WHERE tenant_id = $1`,
      [ids.tenantA]);
    mock.method(rzp, 'verifyWebhookSignature', () => true);
    try {
      // 'halted' maps to 'suspended' (recoverable). The broadened guard must block ANY
      // transition out of a terminal row, not just incoming 'active'.
      const r = await api('POST', '/v1/billing/webhook', {
        headers: { 'x-razorpay-signature': 'ok' },
        body: { event: 'subscription.halted', payload: { subscription: { entity: { id: 'sub_zz13hlt', status: 'halted' } } } },
      });
      assert.equal(r.status, 200);
      const { rows } = await adminPool.query(
        `SELECT status FROM anvatrix.tenant_subscriptions WHERE razorpay_subscription_id = 'sub_zz13hlt'`);
      assert.equal(rows[0].status, 'expired', 'terminal preserved against a stale non-active event');
    } finally {
      mock.restoreAll();
    }
  });

  it('re-subscribe (plan change) CANCELS the previous Razorpay subscription', async () => {
    const rzp = require('../src/services/razorpay');
    const orig = (await adminPool.query(
      `SELECT razorpay_plan_id_monthly AS v FROM anvatrix.subscription_plans WHERE code = 'growth'`)).rows[0].v;
    await adminPool.query(
      `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = 'plan_growth_test' WHERE code = 'growth'`);
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions
          SET razorpay_customer_id = 'cust_old', razorpay_subscription_id = 'sub_old', status = 'active'
        WHERE tenant_id = $1`, [ids.tenantA]);
    let cancelled = null;
    mock.method(rzp, 'createSubscription', async () => ({ id: 'sub_new', status: 'created' }));
    mock.method(rzp, 'cancelSubscription', async (id) => { cancelled = id; return { id, status: 'cancelled' }; });
    try {
      const r = await api('POST', '/v1/billing/subscription', {
        token: tokens.adminA, body: { plan_code: 'growth', billing_cycle: 'monthly' },
      });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      assert.equal(cancelled, 'sub_old', 'the previous subscription was cancelled (no double-billing)');
      const rows = await eventually(async () => {
        const { rows: r } = await adminPool.query(
          `SELECT razorpay_subscription_id FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`, [ids.tenantA]);
        return r[0] && r[0].razorpay_subscription_id === 'sub_new' ? r : null;
      });
      assert.ok(rows, 'new subscription id committed');
      assert.equal(rows[0].razorpay_subscription_id, 'sub_new');
    } finally {
      mock.restoreAll();
      await adminPool.query(
        `UPDATE anvatrix.subscription_plans SET razorpay_plan_id_monthly = $1 WHERE code = 'growth'`, [orig]);
    }
  });
});

// ── Day-34 GST-invoice issuance (regression for the plan_code SELECT bug) ───────────
// issueInvoiceForCharge once ran `SELECT id, tenant_id, plan_code FROM tenant_subscriptions`,
// but that table has plan_id (UUID), NOT plan_code — so the query threw 42703 (undefined column)
// on EVERY subscription.charged event. routes/billing.js swallows the throw and still returns 200,
// so Razorpay never retried: every first/renewal charge silently produced NO invoice (the customer
// was charged but got no GST invoice/PDF/email). The fix joins subscription_plans to derive the
// code. The existing 'stale active event' charged test sends NO payment entity, so it short-circuits
// at the issuer's `incomplete` guard BEFORE the buggy SELECT — which is exactly why the bug was
// never caught. This test fires a COMPLETE subscription.charged and asserts a row lands in
// billing_invoices for the payment. Self-skips if the GST tables aren't migrated on this DB.
describe('POST /v1/billing/webhook — subscription.charged issues a GST invoice', () => {
  it('creates exactly one billing_invoices row (plan_code derived via the plan_id join)', async (t) => {
    if (!gstReady) return t.skip('GST tables not migrated — run migrate-gst-invoice-tables.sql');
    assert.ok(ids.starterPlan, 'starter plan must be seeded (run npm run migrate)');
    const rzp = require('../src/services/razorpay');
    const SUB = `sub_${RUN}charge`;
    const PAY = `pay_${RUN}charge`; // unique per run → the idempotency dup-guard never masks a real failure
    // A PAID, non-terminal subscription on a real plan_id (so the join resolves the code to 'starter').
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions
          SET plan_id = $1, razorpay_subscription_id = $2, status = 'active'
        WHERE tenant_id = $3`,
      [ids.starterPlan, SUB, ids.tenantA]
    );
    // No leftover invoice for this payment id (belt-and-suspenders; sweep also clears zz invoices).
    await adminPool.query('DELETE FROM anvatrix.billing_invoices WHERE razorpay_payment_id = $1', [PAY]);
    mock.method(rzp, 'verifyWebhookSignature', () => true);
    try {
      const r = await api('POST', '/v1/billing/webhook', {
        headers: { 'x-razorpay-signature': 'ok' },
        body: {
          event: 'subscription.charged',
          payload: {
            subscription: { entity: { id: SUB, status: 'active' } },
            // COMPLETE payment entity (id + amount in paise). Without amount/id the issuer bails at
            // its `incomplete` guard before ever running the SELECT under test.
            payment: { entity: { id: PAY, amount: 94400, created_at: 1717977600 } },
          },
        },
      });
      // The webhook swallows invoice errors and still 200s, so 200 alone proves nothing — the proof
      // is the committed ROW (issueInvoiceForCharge COMMITs before the handler responds).
      assert.equal(r.status, 200, JSON.stringify(r.json));
      const inv = await eventually(async () => {
        const { rows } = await adminPool.query(
          `SELECT id, tenant_id, plan_code, total_paise FROM anvatrix.billing_invoices
            WHERE razorpay_payment_id = $1`, [PAY]);
        return rows.length ? rows : null;
      });
      assert.ok(inv, 'an invoice row was created for the charge (was 0 before the plan_code-join fix)');
      assert.equal(inv.length, 1, 'exactly one invoice for the payment (idempotent)');
      assert.equal(inv[0].tenant_id, ids.tenantA, 'invoice is scoped to the charged tenant');
      assert.equal(inv[0].plan_code, 'starter', 'plan_code derived from plan_id via subscription_plans');
      assert.equal(inv[0].total_paise, 94400, 'the gross charge is recorded (tax-inclusive)');
      // The line item is written in the same transaction as the invoice header.
      const li = await adminPool.query(
        'SELECT 1 FROM anvatrix.invoice_line_items WHERE invoice_id = $1', [inv[0].id]);
      assert.equal(li.rows.length, 1, 'one line item written alongside the invoice');
    } finally {
      mock.restoreAll();
    }
  });
});
