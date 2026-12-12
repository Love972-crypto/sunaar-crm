// ============================================================================
// Day 40 T4 — card-free trial expiry → Free (DB integration vs live Neon).
// Throwaway `zztplexp` tenants; provisions via provisionTenant() directly (no HTTP),
// fast-forwards trial_ends_at, runs the dunning sweeper's trial branch, and asserts the
// observable transition: status='expired' on BOTH tables + planFor drops Starter→Free.
// Decision D1 (DAY40-PLAN.md): trial → 'expired' → Free, NOT 'suspended' (read-only).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool, pool } = require('../src/db');
const { provisionTenant } = require('../src/services/provisionTenant');
const { planFor } = require('../src/services/planLimits');
const dunning = require('../src/services/dunning');
const { REAL_ESTATE_CONFIG } = require('../src/services/templates');

const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const MARK = `zztplexp${RUN}`;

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
}

// Card-free trial = Starter on signup (provisionTenant.js: isTrial = planKey==='starter').
async function provisionTrial(suffix) {
  const { tenantId } = await provisionTenant(adminPool, {
    company: `${MARK} ${suffix} co`,
    billingEmail: `${MARK}-${suffix}@x.invalid`,
    industryKey: 'real_estate',
    planKey: 'starter',
    branchCity: 'Bengaluru',
    branchState: '29',
    admin: { name: 'Owner', mobile: '9876500000', email: `${MARK}-${suffix}@x.invalid`, passwordHash: 'x' },
  });
  return tenantId;
}

const subStatus = async (tid) =>
  (await adminPool.query('SELECT status FROM anvatrix.tenant_subscriptions WHERE tenant_id=$1', [tid])).rows[0].status;
const tenantStatus = async (tid) =>
  (await adminPool.query('SELECT status FROM anvatrix.tenants WHERE id=$1', [tid])).rows[0].status;

// Fast-forward both copies of trial_ends_at into the past (two statements — the extended
// protocol used for $1 params forbids multi-statement queries).
async function lapseTrial(tid) {
  // Backdate WELL into the past (not a thin 1-second margin) so a clock skew between
  // the test machine and Neon (Singapore) can never leave trial_ends_at >= the JS `now`
  // the sweep compares against (it filters `trial_ends_at < $1`).
  await adminPool.query(
    `UPDATE anvatrix.tenant_subscriptions SET trial_ends_at = now() - interval '1 day' WHERE tenant_id=$1`, [tid]);
  await adminPool.query(
    `UPDATE anvatrix.tenants SET trial_ends_at = now() - interval '1 day' WHERE id=$1`, [tid]);
}

before(async () => {
  await sweep();
  await adminPool.query(
    `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
          VALUES ('real_estate', 'Real Estate', 1, $1, TRUE)
     ON CONFLICT (key) DO UPDATE SET config = EXCLUDED.config, is_active = TRUE`,
    [JSON.stringify(REAL_ESTATE_CONFIG)]
  );
});

after(async () => {
  try {
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Day 40 — trial expiry → Free', () => {
  it('lapsed trial → status=expired on BOTH tables, planFor drops Starter→Free', async () => {
    const tid = await provisionTrial('a');
    assert.equal(await subStatus(tid), 'trial');
    assert.equal(await tenantStatus(tid), 'trial');
    assert.equal((await planFor(adminPool, tid)).code, 'starter'); // trial maps to its paid plan

    await lapseTrial(tid);
    const r = await dunning.sweepDunning(adminPool, { tenantId: tid, now: new Date() });

    assert.equal(r.trialExpired, 1);
    assert.equal(await subStatus(tid), 'expired');
    assert.equal(await tenantStatus(tid), 'expired'); // dual-table sync (no split-brain)
    assert.equal((await planFor(adminPool, tid)).code, 'free'); // the entitlement teeth
  });

  it('a tenant who paid in the trial window (sub already active) is NOT swept', async () => {
    const tid = await provisionTrial('b');
    await lapseTrial(tid);
    // Simulate the upgrade webhook having flipped the subscription to active.
    await adminPool.query(`UPDATE anvatrix.tenant_subscriptions SET status='active' WHERE tenant_id=$1`, [tid]);

    const r = await dunning.sweepDunning(adminPool, { tenantId: tid, now: new Date() });

    assert.equal(r.trialExpired, 0);
    assert.equal(await subStatus(tid), 'active'); // not clobbered to expired
  });

  it('a trial still within its window is left alone', async () => {
    const tid = await provisionTrial('c');
    const r = await dunning.sweepDunning(adminPool, { tenantId: tid, now: new Date() });
    assert.equal(r.trialExpired, 0);
    assert.equal(await subStatus(tid), 'trial');
  });
});
