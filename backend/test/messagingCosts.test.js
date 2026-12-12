// ============================================================================
// Day 77 — messaging cost PURE unit tests (no DB; always runs). The DB-backed paths
// (getRate / isNewConversation / recordCost / runOverage) live in whatsapp-overage.test.js
// behind a migration self-skip.
// ============================================================================
const { describe, it, after } = require('node:test');
const assert = require('node:assert/strict');

const { computeOverage } = require('../src/services/messagingCosts');
const { pool, adminPool } = require('../src/db');

describe('Day77 — computeOverage (pure)', () => {
  it('returns billable minus included when over the allowance', () => {
    assert.equal(computeOverage(600, 500), 100);
    assert.equal(computeOverage(8001, 8000), 1);
  });

  it('returns 0 when within or exactly at the allowance', () => {
    assert.equal(computeOverage(450, 500), 0);
    assert.equal(computeOverage(500, 500), 0);
  });

  it('treats a null/undefined allowance as UNLIMITED (Free/Enterprise) → 0 overage', () => {
    assert.equal(computeOverage(9999, null), 0);
    assert.equal(computeOverage(9999, undefined), 0);
  });

  it('treats a non-finite allowance as unlimited (no NaN overage)', () => {
    assert.equal(computeOverage(9999, Number.NaN), 0);
  });

  it('never returns a negative overage', () => {
    assert.equal(computeOverage(0, 500), 0);
  });
});

// The cost service imports the db module (which constructs the pools). Drain them so the
// test process exits cleanly, matching the other suites' teardown.
after(async () => {
  await Promise.allSettled([pool.end(), adminPool.end()]);
});
