'use strict';
// Day 177 — the scheduled-report cadence math (pure, DB-free).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { CADENCES, REPORT_KEYS, nextRunAt } = require('../src/services/reportScheduleTiming');

test('nextRunAt: daily +1 day, weekly +7 days, time-of-day preserved (UTC)', () => {
  const from = new Date('2026-06-29T08:30:00Z');
  assert.equal(nextRunAt('daily', from).toISOString(), '2026-06-30T08:30:00.000Z');
  assert.equal(nextRunAt('weekly', from).toISOString(), '2026-07-06T08:30:00.000Z');
  // does not mutate the input
  assert.equal(from.toISOString(), '2026-06-29T08:30:00.000Z');
});

test('nextRunAt: monthly +1 calendar month with end-of-month clamping', () => {
  assert.equal(nextRunAt('monthly', new Date('2026-01-15T09:00:00Z')).toISOString(), '2026-02-15T09:00:00.000Z');
  // Jan 31 -> Feb 28 (2026 is not a leap year), NOT Mar 3
  assert.equal(nextRunAt('monthly', new Date('2026-01-31T09:00:00Z')).toISOString(), '2026-02-28T09:00:00.000Z');
  // Dec -> Jan of the next year
  assert.equal(nextRunAt('monthly', new Date('2026-12-10T00:00:00Z')).toISOString(), '2027-01-10T00:00:00.000Z');
  // leap year: Jan 31 2028 -> Feb 29 2028
  assert.equal(nextRunAt('monthly', new Date('2028-01-31T00:00:00Z')).toISOString(), '2028-02-29T00:00:00.000Z');
});

test('nextRunAt: unknown cadence -> null; catalogs are the expected sets', () => {
  assert.equal(nextRunAt('hourly', new Date('2026-06-29T00:00:00Z')), null);
  assert.deepEqual(CADENCES, ['daily', 'weekly', 'monthly']);
  assert.deepEqual(REPORT_KEYS, ['funnel', 'agent_productivity', 'sla_breach', 'source_performance']);
});
