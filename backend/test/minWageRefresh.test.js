// ============================================================================
// Sprint 31 / Day 154 — Quarterly min-wage refresh sweeper integration tests.
// ============================================================================
// Live Neon. The state_min_wage_refresh_runs ledger is PLATFORM-GLOBAL (no tenant), so the test
// uses FAR-FUTURE quarters (2099) that can never collide with a real quarterly run, and cleans them
// up. Self-skips until migrate-state-minimum-wages.sql has run. Tests call runMinWageRefresh()
// directly (date-injectable), bypassing the clock gate.
//   node --test test/minWageRefresh.test.js

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const { runMinWageRefresh } = require('../src/jobs/minWageRefreshSweeper');

let ready = false;
const SKIP = 'state_minimum_wages tables not migrated yet';
const TEST_QUARTERS = ['2099-01-01', '2099-04-01'];

async function sweep() {
  await adminPool.query(
    `DELETE FROM anvatrix.state_min_wage_refresh_runs WHERE quarter_start = ANY($1::date[])`,
    [TEST_QUARTERS]
  );
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.state_min_wage_refresh_runs') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
});

after(async () => {
  try { if (ready) await sweep(); } finally { await adminPool.end(); }
});

describe('minWageRefreshSweeper', () => {
  it('refreshes once for a quarter', async (t) => {
    if (!ready) return t.skip(SKIP);
    const out = await runMinWageRefresh({ asOfDate: '2099-01-15' }); // Q1 2099 → quarter_start 2099-01-01
    assert.equal(out, 'refreshed');
  });

  it('is idempotent — a second run in the SAME quarter is a no-op', async (t) => {
    if (!ready) return t.skip(SKIP);
    const out = await runMinWageRefresh({ asOfDate: '2099-02-20' }); // still Q1 2099
    assert.equal(out, 'already-ran');
  });

  it('refreshes again for a DIFFERENT quarter', async (t) => {
    if (!ready) return t.skip(SKIP);
    const out = await runMinWageRefresh({ asOfDate: '2099-04-10' }); // Q2 2099 → quarter_start 2099-04-01
    assert.equal(out, 'refreshed');
  });

  it('stamps the run ledger with the active-row count', async (t) => {
    if (!ready) return t.skip(SKIP);
    const run = await adminPool.query(
      `SELECT rows_upserted FROM anvatrix.state_min_wage_refresh_runs WHERE quarter_start = '2099-01-01'`
    );
    assert.equal(run.rows.length, 1);
    assert.ok(run.rows[0].rows_upserted >= 0);
  });

  it('the seed baseline is queryable (active rows exist)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const n = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.state_minimum_wages WHERE effective_to IS NULL`
    );
    assert.ok(n.rows[0].n > 0, 'expected seeded baseline minimum-wage rows');
  });

  it('requires asOfDate (no hidden new Date())', async (t) => {
    if (!ready) return t.skip(SKIP);
    await assert.rejects(() => runMinWageRefresh({}), /asOfDate is required/);
  });
});
