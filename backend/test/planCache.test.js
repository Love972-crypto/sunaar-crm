'use strict';
// Day 204 — planCache unit tests (pure: injectable fetch, no DB, no server).
// The cache self-bypasses under the test suite UNLESS opts.ttlMs is explicit
// (automationRate.js seam) — asserted first, because that bypass is what keeps the
// ~100 live-DB suites (incl. planLimits.test.js's reused 't1' tenant id) bit-identical.
const test = require('node:test');
const assert = require('node:assert/strict');

const planCache = require('../src/services/planCache');
const { config } = require('../src/config');

const PLAN_A = { code: 'starter', limits: { max_users: 10 }, features: {} };
const PLAN_B = { code: 'growth', limits: { max_users: 50 }, features: {} };

test.beforeEach(() => planCache._resetForTest());

test('isTest seam: WITHOUT explicit ttlMs the cache is a pass-through under the suite', async () => {
  assert.equal(config.isTest, true, 'suite must run with isTest true');
  let calls = 0;
  const fetch = async () => { calls += 1; return PLAN_A; };
  await planCache.getPlan('t-seam', fetch);
  await planCache.getPlan('t-seam', fetch);
  assert.equal(calls, 2, 'every call hits the fetcher — zero caching under tests by default');
  assert.equal(planCache.healthStats().entries, 0);
});

test('explicit ttlMs forces the REAL path: second read is a hit', async () => {
  let calls = 0;
  const fetch = async () => { calls += 1; return PLAN_A; };
  const first = await planCache.getPlan('t-real', fetch, { ttlMs: 60000 });
  const second = await planCache.getPlan('t-real', fetch, { ttlMs: 60000 });
  assert.equal(calls, 1, 'one fetch, one hit');
  assert.deepEqual(second, first);
  const s = planCache.healthStats();
  assert.equal(s.hits, 1);
  assert.equal(s.misses, 1);
  assert.equal(s.entries, 1);
});

test('TTL expiry refetches', async () => {
  let calls = 0;
  const fetch = async () => { calls += 1; return PLAN_A; };
  await planCache.getPlan('t-ttl', fetch, { ttlMs: 1 });
  await new Promise((r) => setTimeout(r, 10));
  await planCache.getPlan('t-ttl', fetch, { ttlMs: 1 });
  assert.equal(calls, 2, 'expired entry is not served');
});

test('invalidate(tenantId) makes the next read fresh — a plan change is visible NOW', async () => {
  let plan = PLAN_A;
  const fetch = async () => plan;
  const before = await planCache.getPlan('t-inv', fetch, { ttlMs: 60000 });
  assert.equal(before.code, 'starter');
  plan = PLAN_B; // the subscription write happens...
  planCache.invalidate('t-inv'); // ...and its invalidate hook fires
  const after = await planCache.getPlan('t-inv', fetch, { ttlMs: 60000 });
  assert.equal(after.code, 'growth', 'post-invalidate read resolves the NEW plan');
});

test('tenant isolation: keys never collide across tenants', async () => {
  const a = await planCache.getPlan('t-A', async () => PLAN_A, { ttlMs: 60000 });
  const b = await planCache.getPlan('t-B', async () => PLAN_B, { ttlMs: 60000 });
  assert.equal(a.code, 'starter');
  assert.equal(b.code, 'growth');
  // and a hit for A still returns A
  const a2 = await planCache.getPlan('t-A', async () => PLAN_B, { ttlMs: 60000 });
  assert.equal(a2.code, 'starter');
});

test('degradation ladder: fetch error serves STALE when an (expired) entry exists, rethrows when not', async () => {
  let fail = false;
  const fetch = async () => {
    if (fail) throw new Error('neon blip');
    return PLAN_A;
  };
  await planCache.getPlan('t-stale', fetch, { ttlMs: 1 });
  await new Promise((r) => setTimeout(r, 10)); // entry now expired
  fail = true;
  const served = await planCache.getPlan('t-stale', fetch, { ttlMs: 1 });
  assert.equal(served.code, 'starter', 'stale entry served instead of a 500');
  assert.equal(planCache.healthStats().stale_serves, 1);
  // no entry at all → the error propagates (callers keep their existing 5xx semantics)
  await assert.rejects(
    () => planCache.getPlan('t-nothing', fetch, { ttlMs: 1 }),
    /neon blip/
  );
});

test('kill switch shape: empty tenantId is a pass-through', async () => {
  let calls = 0;
  const fetch = async () => { calls += 1; return PLAN_A; };
  await planCache.getPlan('', fetch, { ttlMs: 60000 });
  await planCache.getPlan(null, fetch, { ttlMs: 60000 });
  assert.equal(calls, 2);
  assert.equal(planCache.healthStats().entries, 0);
});
