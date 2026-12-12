'use strict';
// Day 188 — per-tenant rate-limit override math (pure, DB-free). resolveRpm({rpm, override, has_sub})
// must return max(plan cap, override), fail open to the HIGH_DEFAULT ceiling, and never let an
// override LOWER a paid tenant below its plan.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { resolveRpm, HIGH_DEFAULT } = require('../src/services/planRateCache');

test('override RAISES above the plan cap', () => {
  assert.equal(resolveRpm({ rpm: '1000', override: '4000', has_sub: true }), 4000);
});

test('override BELOW the plan cap is ignored (never lowers a paid tenant)', () => {
  assert.equal(resolveRpm({ rpm: '1000', override: '300', has_sub: true }), 1000);
});

test('no override → the plan cap', () => {
  assert.equal(resolveRpm({ rpm: '1000', override: null, has_sub: true }), 1000);
  assert.equal(resolveRpm({ rpm: '1000', override: '', has_sub: true }), 1000);
  assert.equal(resolveRpm({ rpm: '1000', override: '0', has_sub: true }), 1000);
});

test('no subscription → HIGH_DEFAULT ceiling, but an override above it still applies', () => {
  assert.equal(resolveRpm({ rpm: null, override: null, has_sub: false }), HIGH_DEFAULT);
  assert.equal(resolveRpm({ rpm: null, override: '20000', has_sub: false }), 20000);
  assert.equal(resolveRpm(undefined), HIGH_DEFAULT);
});

test('a null/garbage plan cap on an active sub falls to HIGH_DEFAULT, override still wins if higher', () => {
  assert.equal(resolveRpm({ rpm: null, override: null, has_sub: true }), HIGH_DEFAULT);
  assert.equal(resolveRpm({ rpm: 'nonsense', override: '7000', has_sub: true }), 7000);
});
