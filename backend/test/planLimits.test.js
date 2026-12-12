// ============================================================================
// Plan-limit enforcement (§7.15 · Day 33) — pure unit tests of the gate logic.
// No live DB: a tiny fake `db` returns canned rows, so these never flake.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const {
  assertUserCapacity,
  assertLeadCapacity,
  planFor,
  featureEnabled,
  PlanLimitError,
} = require('../src/services/planLimits');

function fakeDb({ limits = {}, features = {}, userCount = 0, leadCount = 0, hasSub = true }) {
  return {
    // eslint-disable-next-line require-await
    async query(sql) {
      if (sql.includes('pg_advisory_xact_lock')) return { rows: [{}] };
      if (sql.includes('tenant_subscriptions')) {
        return hasSub ? { rows: [{ code: 'starter', limits, features }] } : { rows: [] };
      }
      if (sql.includes("code = 'free'")) return { rows: [{ code: 'free', limits, features }] };
      if (sql.includes('FROM anvatrix.users')) return { rows: [{ n: userCount }] };
      if (sql.includes('FROM anvatrix.customers')) return { rows: [{ n: leadCount }] };
      return { rows: [] };
    },
  };
}

test('assertUserCapacity → 402 PlanLimitError AT the limit', async () => {
  const db = fakeDb({ limits: { max_users: 3 }, userCount: 3 });
  await assert.rejects(
    () => assertUserCapacity(db, 't1'),
    (e) =>
      e instanceof PlanLimitError &&
      e.status === 402 &&
      e.resource === 'users' &&
      e.limit === 3 &&
      e.current === 3
  );
});

test('assertUserCapacity passes BELOW the limit', async () => {
  const db = fakeDb({ limits: { max_users: 10 }, userCount: 4 });
  await assert.doesNotReject(() => assertUserCapacity(db, 't1'));
});

test('null limit (Enterprise unlimited) never throws', async () => {
  const db = fakeDb({ limits: { max_users: null }, userCount: 99999 });
  await assert.doesNotReject(() => assertUserCapacity(db, 't1'));
});

test('assertLeadCapacity → 402 at the lead cap', async () => {
  const db = fakeDb({ limits: { max_leads: 500 }, leadCount: 500 });
  await assert.rejects(
    () => assertLeadCapacity(db, 't1'),
    (e) => e instanceof PlanLimitError && e.resource === 'leads' && e.limit === 500
  );
});

test('assertLeadCapacity passes below the cap', async () => {
  const db = fakeDb({ limits: { max_leads: 2000 }, leadCount: 1999 });
  await assert.doesNotReject(() => assertLeadCapacity(db, 't1'));
});

test('planFor falls back to Free when the tenant has no subscription', async () => {
  const db = fakeDb({ limits: { max_users: 3 }, hasSub: false });
  const p = await planFor(db, 't1');
  assert.equal(p.code, 'free');
});

test('featureEnabled reads the plan feature flags', () => {
  assert.equal(featureEnabled({ features: { whatsapp: true } }, 'whatsapp'), true);
  assert.equal(featureEnabled({ features: { whatsapp: false } }, 'whatsapp'), false);
  assert.equal(featureEnabled({ features: {} }, 'erp'), false);
  assert.equal(featureEnabled(null, 'erp'), false);
});
