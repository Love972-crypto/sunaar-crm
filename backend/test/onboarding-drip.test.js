// ============================================================================
// Day 66 — onboarding lifecycle DRIP + marketing unsubscribe. Live Neon,
// zz66drip- prefix, FK-safe teardown. SELF-SKIPS until migrate-onboarding-drip.sql
// has run (the new columns tenant_subscriptions.onboarding_drip_stage +
// tenants.marketing_email_unsubscribed_at). The server 500s on the drip/unsubscribe
// paths until then, so every `it` t.skip()s while `ready` is false — keeping
// `npm test` GREEN (skipped, not failed). Un-skips automatically once the owner runs
//   node db/run-sql.js migrate-onboarding-drip.sql
//
// Patterns mirrored: leave-accrual.test.js (to_regclass-style column probe + the
// clock-injected sweeper seam runDrip({asOfDate})) and holidays.test.js (the HTTP
// api() helper on app.listen(0), FK-safe sweep incl. notifications).
//
// dripAction is a PURE unit (no DB) — asserted even when the migration is absent is
// fine, but to keep ONE consistent skip story the integration/route/gate tests gate
// on `ready`; dripAction itself needs no table, yet we leave it ungated so the pure
// transition is always exercised.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const mail = require('../src/mail');
const { dripAction, runDrip } = require('../src/jobs/onboardingDripSweeper');

const PREFIX = 'zz66drip-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'onboarding-drip columns not migrated — run: node db/run-sql.js migrate-onboarding-drip.sql';

// A fixed past created_at so the age gate (asOf::date - created_at::date) is deterministic.
const CREATED = '2026-01-01';
const plusDays = (n) => {
  const d = new Date(`${CREATED}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10); // 'YYYY-MM-DD'
};

let ready = false;
let server;
let BASE;
let seq = 0;
let freePlan = null;

async function api(method, path, { body, form } = {}) {
  const h = {};
  let payload;
  if (form !== undefined) {
    h['content-type'] = 'application/x-www-form-urlencoded';
    payload = new URLSearchParams(form).toString();
  } else if (body !== undefined) {
    h['content-type'] = 'application/json';
    payload = JSON.stringify(body);
  }
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: payload });
  const text = await res.text();
  return { status: res.status, text };
}

// FK-safe order: notifications + the onboarding/subscription children first, then
// users, then tenants. Each wrapped so a pre-migration absence never aborts teardown.
async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['notifications', 'tenant_onboarding_progress', 'tenant_subscriptions', 'users']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

// A test tenant at the fixed CREATED date. marketing_optin is recorded but the onboarding-drip
// gate (emailMarketingAllowed) keys ONLY on marketing_email_unsubscribed_at — so `optin` here
// just exercises the column; it does not change the gate result.
async function mkTenant({ optin = true } = {}) {
  seq += 1;
  const slug = `${SLUG}-${seq}`;
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, marketing_optin, created_at, settings)
     VALUES ($1,$2,$3,$4,$5::date,'{}'::jsonb) RETURNING id`,
    [slug, 'ZZ66 Drip', `${slug}@zz66.invalid`, optin, CREATED]
  )).rows[0].id;
}

async function mkSub(tenantId, stage) {
  await adminPool.query(
    `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status, onboarding_drip_stage)
     VALUES ($1,$2,'trial',$3)`,
    [tenantId, freePlan, stage]
  );
}

// The drip's recipient JOIN requires a super_admin + is_active=TRUE user.
async function mkSuperAdmin(tenantId) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'super_admin',$2,$3,$4,$5,TRUE,TRUE) RETURNING id`,
    [tenantId, `${SLUG}-sa${seq}`, `9660${String(seq).padStart(6, '0')}`, `${SLUG}-sa${seq}@zz66.invalid`, FAKE_HASH]
  )).rows[0].id;
}

const stageOf = (tenantId) => adminPool.query(
  'SELECT onboarding_drip_stage AS s FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1',
  [tenantId]
).then((r) => r.rows[0]?.s);

const tenantRow = (tenantId) => adminPool.query(
  'SELECT marketing_optin, marketing_email_unsubscribed_at FROM anvatrix.tenants WHERE id = $1',
  [tenantId]
).then((r) => r.rows[0]);

before(async () => {
  ready = (await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'tenant_subscriptions'
        AND column_name = 'onboarding_drip_stage'`
  )).rows.length > 0;
  if (!ready) return;
  await sweep();
  freePlan = (await adminPool.query(
    `SELECT id FROM anvatrix.subscription_plans WHERE code = 'free'`
  )).rows[0]?.id;
  assert.ok(freePlan, 'the free plan must be seeded (run npm run migrate)');
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); } finally {
    if (server) await new Promise((r) => server.close(r));
    await adminPool.end();
  }
});

// ── 1. dripAction — PURE single-step transition (no DB, never gated) ─────────────
describe('Day66 — dripAction (pure)', () => {
  it('welcome advances to check_in only at age >= 1; check_in to feature_highlight only at >= 3', () => {
    assert.equal(dripAction('welcome', 0), null, 'welcome @ day0 — too early');
    assert.deepEqual(dripAction('welcome', 1), { next: 'check_in' }, 'welcome @ day1 → check_in');
    assert.equal(dripAction('check_in', 2), null, 'check_in @ day2 — too early');
    assert.deepEqual(dripAction('check_in', 3), { next: 'feature_highlight' }, 'check_in @ day3 → feature_highlight');
    assert.equal(dripAction('feature_highlight', 9), null, 'terminal stage is never advanced');
    assert.equal(dripAction(null, 9), null, 'a NULL/legacy stage is never touched');
  });
});

// ── 2. runDrip({asOfDate}) — clock-injected integration over a seeded tenant ──────
describe('Day66 — runDrip stage advance + CAS idempotency', () => {
  it('welcome→check_in @ T+1, check_in→feature_highlight @ T+3, and re-running the same date does NOT double-advance', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tid = await mkTenant();
    await mkSub(tid, 'welcome');
    await mkSuperAdmin(tid);

    // T+1: welcome → check_in. (Email is a no-op under isTest — send() returns {skipped:true} —
    // so we assert on the STAGE column, never on mail.)
    await runDrip({ asOfDate: plusDays(1) });
    assert.equal(await stageOf(tid), 'check_in', 'age 1 advances welcome → check_in');

    // T+3: check_in → feature_highlight (terminal).
    await runDrip({ asOfDate: plusDays(3) });
    assert.equal(await stageOf(tid), 'feature_highlight', 'age 3 advances check_in → feature_highlight');

    // Re-run the SAME asOfDate → terminal stage is never re-advanced (single-step + strict-ordinal CAS).
    await runDrip({ asOfDate: plusDays(3) });
    assert.equal(await stageOf(tid), 'feature_highlight', 'terminal stays put on a repeat sweep (no double-advance)');
  });

  it('single-step: a tenant that missed the T+1 sweep advances ONE step at T+5 (welcome→check_in), not straight to terminal', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tid = await mkTenant();
    await mkSub(tid, 'welcome');
    await mkSuperAdmin(tid);

    await runDrip({ asOfDate: plusDays(5) });
    assert.equal(await stageOf(tid), 'check_in', 'one qualifying tick advances exactly one step');
  });
});

// ── 3. emailMarketingAllowed — the send-side gate ────────────────────────────────
describe('Day66 — emailMarketingAllowed gate', () => {
  it('true for a subscribed tenant; false once unsubscribed_at is set; false for an unknown tenant', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tid = await mkTenant({ optin: true });
    assert.equal(await mail.emailMarketingAllowed(adminPool, tid), true, 'opted-in + not unsubscribed → allowed');

    await adminPool.query(
      'UPDATE anvatrix.tenants SET marketing_email_unsubscribed_at = now() WHERE id = $1',
      [tid]
    );
    assert.equal(await mail.emailMarketingAllowed(adminPool, tid), false, 'unsubscribed_at set → suppressed');

    // The onboarding drip is SERVICE email (gated ONLY by the explicit unsubscribe, NOT the signup
    // promo checkbox which DEFAULTs false) — a tenant with marketing_optin=false but who never
    // unsubscribed is STILL allowed, else the drip would suppress for nearly every new tenant.
    const tid2 = await mkTenant({ optin: false });
    assert.equal(await mail.emailMarketingAllowed(adminPool, tid2), true, 'optin=false alone (no unsubscribe) → still allowed');

    assert.equal(
      await mail.emailMarketingAllowed(adminPool, '00000000-0000-0000-0000-000000000000'),
      false,
      'unknown tenant id → false (no row)'
    );
  });
});

// ── 4. unsubscribe route — GET read-only, POST mutating, resubscribe, bad token ──
describe('Day66 — /v1/unsubscribe route', () => {
  it('GET renders without writing; POST unsubscribes; POST resubscribe clears; bad token → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tid = await mkTenant({ optin: true });
    const token = mail.unsubscribeToken(tid);

    // (a) GET with a VALID token → 200 HTML, and MUST NOT mutate (RFC-8058 prefetch safety).
    const g = await api('GET', `/v1/unsubscribe?tenant=${encodeURIComponent(tid)}&token=${token}`);
    assert.equal(g.status, 200, g.text);
    assert.match(g.text, /<form[^>]*method="POST"/i, 'GET renders the POST confirm form');
    let row = await tenantRow(tid);
    assert.equal(row.marketing_email_unsubscribed_at, null, 'GET did NOT write — still subscribed');

    // (b) POST with a valid token → 200 AND now unsubscribed (optin=false + timestamp set).
    const p = await api('POST', `/v1/unsubscribe?tenant=${encodeURIComponent(tid)}&token=${token}`, {
      form: { tenant: tid, token },
    });
    assert.equal(p.status, 200, p.text);
    row = await tenantRow(tid);
    assert.notEqual(row.marketing_email_unsubscribed_at, null, 'POST stamped marketing_email_unsubscribed_at');
    assert.equal(row.marketing_optin, false, 'POST set marketing_optin = false');
    // And the gate now suppresses sends for this tenant.
    assert.equal(await mail.emailMarketingAllowed(adminPool, tid), false, 'gate suppressed after unsubscribe');

    // (c) POST action=resubscribe → 200 AND cleared (optin=true + timestamp null).
    const re = await api('POST', `/v1/unsubscribe?tenant=${encodeURIComponent(tid)}&token=${token}`, {
      form: { tenant: tid, token, action: 'resubscribe' },
    });
    assert.equal(re.status, 200, re.text);
    row = await tenantRow(tid);
    assert.equal(row.marketing_email_unsubscribed_at, null, 'resubscribe cleared the timestamp');
    assert.equal(row.marketing_optin, true, 'resubscribe set marketing_optin = true');
    assert.equal(await mail.emailMarketingAllowed(adminPool, tid), true, 'gate allows again after resubscribe');

    // (d) BAD token → 400 on both GET and POST (the constant-time HMAC compare fails).
    const badGet = await api('GET', `/v1/unsubscribe?tenant=${encodeURIComponent(tid)}&token=deadbeef`);
    assert.equal(badGet.status, 400, badGet.text);
    const badPost = await api('POST', `/v1/unsubscribe?tenant=${encodeURIComponent(tid)}&token=deadbeef`, {
      form: { tenant: tid, token: 'deadbeef' },
    });
    assert.equal(badPost.status, 400, badPost.text);
    // The failed POST must not have mutated state (still subscribed from the resubscribe above).
    row = await tenantRow(tid);
    assert.equal(row.marketing_email_unsubscribed_at, null, 'a bad-token POST writes nothing');
  });
});
