'use strict';

// D166 + D167 — pure unit tests for the rule + behavioral lead scoring engine (MODEL v2).
// NO database: computeScore() is deterministic given (signals, now), so this runs fast and
// never touches Neon.
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeScore, MODEL_VERSION } = require('../src/services/leadScoring');

const NOW = new Date('2026-06-28T12:00:00Z');
const daysAgo = (n) => new Date(NOW.getTime() - n * 86400000);

test('model version is v2', () => {
  assert.equal(MODEL_VERSION, 'v2');
  assert.equal(computeScore({ lifecycleStage: 'lead' }, NOW).version, 'v2');
});

test('a lost lead always scores 0, regardless of other signals', () => {
  const r = computeScore(
    { source: 'referral', lifecycleStage: 'lost', callCount: 10, waInboundCount: 9, lastContactedAt: NOW },
    NOW
  );
  assert.equal(r.score, 0);
  assert.equal(r.breakdown.components.stage.value, 'lost');
});

test('a cold unscored lead (no signals) scores low', () => {
  // source default 8 + stage 'lead' 5 = 13
  const r = computeScore({ lifecycleStage: 'lead' }, NOW);
  assert.equal(r.score, 13);
});

test('a hot, engaged referral opportunity scores high', () => {
  const r = computeScore(
    {
      source: 'referral', // 20
      lifecycleStage: 'opportunity', // 10
      callCount: 4, // cap 3 → 12 + recent 3 = 15
      lastCallAt: daysAgo(1),
      totalCallSeconds: 12 * 60, // 12 min → 10
      lastContactedAt: daysAgo(1), // <=3d → 20
      waInboundCount: 5, // 5 → 20
    },
    NOW
  );
  assert.equal(r.score, 95); // 20+20+15+10+20+10
});

test('the score is always an integer clamped to 0..100', () => {
  const r = computeScore(
    {
      source: 'referral', lifecycleStage: 'won', callCount: 99, lastCallAt: NOW,
      totalCallSeconds: 99999, lastContactedAt: NOW, lastEngagedAt: NOW, waInboundCount: 99,
    },
    NOW
  );
  assert.ok(r.score >= 0 && r.score <= 100, `score ${r.score} out of range`);
  assert.equal(Number.isInteger(r.score), true);
});

test('demographics are NOT a scoring signal (DPDP §5) — they cannot move the score', () => {
  const base = computeScore({ source: 'whatsapp', lifecycleStage: 'lead' }, NOW);
  const withDemographics = computeScore(
    { source: 'whatsapp', lifecycleStage: 'lead', gender: 'male', dob: '1990-01-01', marital_status: 'married', city: 'Mumbai' },
    NOW
  );
  assert.equal(base.score, withDemographics.score);
});

test('D167 — call talk-time ("conversation length") adds 1 point per minute, capped at 10', () => {
  const pts = (sec) =>
    computeScore({ lifecycleStage: 'lead', totalCallSeconds: sec }, NOW).breakdown.components.callDepth.points;
  assert.equal(pts(0), 0);
  assert.equal(pts(5 * 60), 5);
  assert.equal(pts(10 * 60), 10);
  assert.equal(pts(60 * 60), 10); // capped
});

test('D167 — WhatsApp inbound replies ("responsiveness") add 4 each, capped at 5 replies', () => {
  const pts = (n) =>
    computeScore({ lifecycleStage: 'lead', waInboundCount: n }, NOW).breakdown.components.waReplies.points;
  assert.equal(pts(0), 0);
  assert.equal(pts(2), 8);
  assert.equal(pts(5), 20);
  assert.equal(pts(20), 20); // capped
});

test('D167 — intent is a reserved presence-gated slot worth 0 (transcripts parked)', () => {
  const r = computeScore({ source: 'referral', lifecycleStage: 'opportunity', waInboundCount: 5 }, NOW);
  assert.equal(r.breakdown.components.intent.points, 0);
  assert.equal(r.breakdown.components.intent.value, null);
});

test('breakdown carries the model version and per-component points (explainability)', () => {
  const r = computeScore({ source: 'website_form', lifecycleStage: 'lead' }, NOW);
  assert.equal(r.version, MODEL_VERSION);
  assert.equal(r.breakdown.version, MODEL_VERSION);
  assert.equal(r.breakdown.total, r.score);
  assert.equal(r.breakdown.components.source.points, 17); // website_form
});

test('recency points are monotonic — closer contact never scores lower', () => {
  const pts = (d) =>
    computeScore({ lifecycleStage: 'lead', lastContactedAt: daysAgo(d) }, NOW)
      .breakdown.components.recency.points;
  assert.ok(pts(1) >= pts(5));
  assert.ok(pts(5) >= pts(10));
  assert.ok(pts(10) >= pts(20));
  assert.ok(pts(20) >= pts(40));
  assert.equal(pts(40), 0); // contact older than 30 days → no recency credit
});

test('an unknown source falls back to the default weight (not a crash)', () => {
  const r = computeScore({ source: 'some_new_channel', lifecycleStage: 'lead' }, NOW);
  assert.equal(r.breakdown.components.source.points, 8); // SOURCE_DEFAULT
});

test('recency uses the MOST RECENT of last_contacted / last_engaged', () => {
  const r = computeScore(
    { lifecycleStage: 'lead', lastContactedAt: daysAgo(20), lastEngagedAt: daysAgo(2) },
    NOW
  );
  assert.equal(r.breakdown.components.recency.points, 20); // driven by the 2-day engagement
  assert.equal(r.breakdown.components.recency.days_since_contact, 2);
});
