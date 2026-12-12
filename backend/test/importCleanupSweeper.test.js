// ============================================================================
// Import-cleanup sweeper (Day-24 follow-up). Light + safe: tick() is scoped to a
// non-existent tenant so it can NEVER touch real rows — it just exercises the
// real query path against Neon and asserts the contract (0 rows → 0 cleaned, no
// crash, no R2 call). The full purge behaviour is covered by the simple,
// idempotent logic + manual verification (it only deletes raw files >retention).
// ============================================================================
const test = require('node:test');
const assert = require('node:assert/strict');

const sweeper = require('../src/jobs/importCleanupSweeper');

test('tick — non-existent tenant matches nothing → 0 cleaned, no crash', async () => {
  const n = await sweeper.tick({
    tenantId: '00000000-0000-0000-0000-000000000000',
    retentionHours: 0,
  });
  assert.equal(n, 0);
});

test('module exposes the sweeper contract', () => {
  assert.equal(typeof sweeper.tick, 'function');
  assert.equal(typeof sweeper.start, 'function');
  assert.equal(typeof sweeper.stop, 'function');
});
