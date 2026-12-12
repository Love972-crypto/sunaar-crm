// ============================================================================
// Failed-payment state machine + dunning schedule (Day 35 T3/T4) — pure-function
// unit tests + a full-lifecycle E2E (T5) at the logic level (no DB, never flakes).
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const {
  transition,
  sweepAction,
  sweepTrialExpiry,
  sweepManualTermExpiry,
  sweepTrialExpiring,
  sweepDunning,
  MAX_STRIKES,
  EXPIRE_DAYS,
} = require('../src/services/dunning');
const mail = require('../src/mail');
const planCache = require('../src/services/planCache');
const planRateCache = require('../src/services/planRateCache');

const T0 = new Date('2026-01-01T00:00:00Z');
const plusDays = (d) => new Date(T0.getTime() + d * 24 * 60 * 60 * 1000);

// ── transition() — webhook status changes ─────────────────────────────────────

test('first payment failure → past_due, T+0 "failed" email, clock starts', () => {
  const r = transition({ status: 'active', retry_count: 0, past_due_since: null, dunning_stage: 0 }, 'past_due', T0);
  assert.equal(r.email, 'failed');
  assert.equal(r.retry_count, 1);
  assert.equal(r.dunning_stage, 1);
  assert.deepEqual(r.past_due_since, T0);
});

test('repeat failure while already past_due → strike++, no duplicate email', () => {
  const r = transition({ status: 'past_due', retry_count: 1, past_due_since: T0, dunning_stage: 1 }, 'past_due', plusDays(1));
  assert.equal(r.email, null);
  assert.equal(r.retry_count, 2);
  assert.deepEqual(r.past_due_since, T0); // clock unchanged
});

test('suspended → stage 4, "suspended" email, strikes maxed', () => {
  const r = transition({ status: 'past_due', retry_count: 2, past_due_since: T0, dunning_stage: 2 }, 'suspended', plusDays(5));
  assert.equal(r.email, 'suspended');
  assert.equal(r.dunning_stage, 4);
  assert.ok(r.retry_count >= MAX_STRIKES);
});

test('successful charge → full reset to a clean slate', () => {
  const r = transition({ status: 'suspended', retry_count: 3, past_due_since: T0, dunning_stage: 4 }, 'active');
  assert.deepEqual(r, { retry_count: 0, past_due_since: null, dunning_stage: 0, email: null });
});

// ── sweepAction() — time-based dunning ────────────────────────────────────────

test('T+3 past_due (only T+0 sent) → "warning" email, advance to stage 2', () => {
  const a = sweepAction({ status: 'past_due', past_due_since: T0, dunning_stage: 1 }, plusDays(3));
  assert.equal(a.action, 'email');
  assert.equal(a.email, 'warning');
  assert.equal(a.stage, 2);
});

test('T+7 → "final" email (stage 3); missed days still send only the latest', () => {
  const a = sweepAction({ status: 'past_due', past_due_since: T0, dunning_stage: 1 }, plusDays(8));
  assert.equal(a.email, 'final');
  assert.equal(a.stage, 3);
});

test('already-sent stage → no resend', () => {
  const a = sweepAction({ status: 'past_due', past_due_since: T0, dunning_stage: 2 }, plusDays(3));
  assert.equal(a.action, 'none');
});

test('T+14 → expire (grace over)', () => {
  const a = sweepAction({ status: 'suspended', past_due_since: T0, dunning_stage: 4 }, plusDays(EXPIRE_DAYS));
  assert.equal(a.action, 'expire');
});

test('not past-due → nothing to do', () => {
  assert.equal(sweepAction({ status: 'active', past_due_since: null, dunning_stage: 0 }, plusDays(30)).action, 'none');
});

// ── sweepTrialExpiry() — card-free trial → Free (Day 40) ──────────────────────

test('lapsed trial → expire + trial_expired email (NOT a "payment failed" kind)', () => {
  const a = sweepTrialExpiry({ status: 'trial', trial_ends_at: T0 }, plusDays(1));
  assert.equal(a.action, 'expire');
  assert.equal(a.email, 'trial_expired');
});

test('trial still within window → none', () => {
  assert.equal(sweepTrialExpiry({ status: 'trial', trial_ends_at: plusDays(7) }, T0).action, 'none');
});

test('boundary: now == trial_ends_at → none (strict >, the full 7th day still counts)', () => {
  assert.equal(sweepTrialExpiry({ status: 'trial', trial_ends_at: T0 }, T0).action, 'none');
});

test('boundary: now 1ms past trial_ends_at → expire', () => {
  assert.equal(sweepTrialExpiry({ status: 'trial', trial_ends_at: T0 }, new Date(T0.getTime() + 1)).action, 'expire');
});

test('non-trial status is never trial-expired (dunning owns those)', () => {
  assert.equal(sweepTrialExpiry({ status: 'active', trial_ends_at: T0 }, plusDays(30)).action, 'none');
  assert.equal(sweepTrialExpiry({ status: 'suspended', trial_ends_at: T0 }, plusDays(30)).action, 'none');
  assert.equal(sweepTrialExpiry({ status: 'expired', trial_ends_at: T0 }, plusDays(30)).action, 'none');
});

test('trial with no trial_ends_at → none (defensive)', () => {
  assert.equal(sweepTrialExpiry({ status: 'trial', trial_ends_at: null }, plusDays(30)).action, 'none');
});

// ── sweepManualTermExpiry() — finite manual grant → Free ─────────────────────

const manualTerm = (overrides = {}) => ({
  status: 'active',
  razorpay_subscription_id: null,
  cancel_at_period_end: true,
  current_period_end: T0,
  ...overrides,
});

test('lapsed finite manual grant is eligible for expiry', () => {
  assert.equal(sweepManualTermExpiry(manualTerm(), plusDays(1)).action, 'expire');
});

test('provider-backed active subscription is never expired by the manual-term clock', () => {
  assert.equal(
    sweepManualTermExpiry(manualTerm({ razorpay_subscription_id: 'sub_paid_123' }), plusDays(30)).action,
    'none'
  );
});

test('permanent active grant is untouched (no cancellation flag / no period end)', () => {
  assert.equal(
    sweepManualTermExpiry(manualTerm({ cancel_at_period_end: false }), plusDays(365)).action,
    'none'
  );
  assert.equal(
    sweepManualTermExpiry(manualTerm({ current_period_end: null }), plusDays(365)).action,
    'none'
  );
});

test('manual term remains active at the exact boundary and before its period end', () => {
  assert.equal(sweepManualTermExpiry(manualTerm(), T0).action, 'none');
  assert.equal(sweepManualTermExpiry(manualTerm({ current_period_end: plusDays(2) }), plusDays(1)).action, 'none');
});

test('manual-term DB expiry is atomic, preserves tenant account status, and invalidates caches after commit', async () => {
  const sub = {
    id: 'sub-manual',
    tenant_id: 'tenant-manual',
    status: 'active',
    razorpay_subscription_id: null,
    cancel_at_period_end: true,
    current_period_end: T0,
    plan_code: 'enterprise',
  };
  const events = [];
  const client = {
    query: async (q, params) => {
      events.push({ kind: 'sql', q, params });
      if (/UPDATE anvatrix\.tenant_subscriptions/.test(q)) return { rowCount: 1 };
      if (/UPDATE anvatrix\.tenants/.test(q)) return { rowCount: 1 };
      return { rowCount: 0 };
    },
    release: () => events.push({ kind: 'release' }),
  };
  let manualSelect;
  const pool = {
    query: async (q, params) => {
      if (/s\.cancel_at_period_end = TRUE/.test(q)) {
        manualSelect = { q, params };
        return { rows: [sub] };
      }
      return { rows: [] };
    },
    connect: async () => client,
  };
  const originalPlanInvalidate = planCache.invalidate;
  const originalRateInvalidate = planRateCache.invalidate;
  planCache.invalidate = (tenantId) => events.push({ kind: 'plan-invalidate', tenantId });
  planRateCache.invalidate = (tenantId) => events.push({ kind: 'rate-invalidate', tenantId });
  try {
    const r = await sweepDunning(pool, { now: plusDays(1) });
    assert.equal(r.manualTermSwept, 1);
    assert.equal(r.manualTermExpired, 1);
  } finally {
    planCache.invalidate = originalPlanInvalidate;
    planRateCache.invalidate = originalRateInvalidate;
  }

  assert.deepEqual(manualSelect.params, [plusDays(1)]);
  assert.match(manualSelect.q, /s\.status = 'active'/);
  assert.match(manualSelect.q, /s\.razorpay_subscription_id IS NULL/);
  assert.match(manualSelect.q, /s\.cancel_at_period_end = TRUE/);
  assert.match(manualSelect.q, /s\.current_period_end IS NOT NULL/);
  assert.match(manualSelect.q, /s\.current_period_end < \$1/);

  const subUpdate = events.find((e) => e.kind === 'sql' && /UPDATE anvatrix\.tenant_subscriptions/.test(e.q));
  assert.ok(subUpdate, 'subscription expiry UPDATE must run');
  assert.match(subUpdate.q, /razorpay_subscription_id IS NULL/);
  assert.match(subUpdate.q, /cancel_at_period_end = TRUE/);
  assert.match(subUpdate.q, /current_period_end < \$2/);

  const tenantUpdate = events.find((e) => e.kind === 'sql' && /UPDATE anvatrix\.tenants/.test(e.q));
  assert.ok(tenantUpdate, 'legacy tenants.plan mirror must be updated');
  assert.match(tenantUpdate.q, /SET plan = 'free'/);
  assert.doesNotMatch(tenantUpdate.q, /SET\s+status\s*=/, 'tenant account status must not be changed');
  assert.deepEqual(tenantUpdate.params, ['tenant-manual', 'enterprise']);

  const commitAt = events.findIndex((e) => e.kind === 'sql' && e.q === 'COMMIT');
  const planInvalidateAt = events.findIndex((e) => e.kind === 'plan-invalidate');
  const rateInvalidateAt = events.findIndex((e) => e.kind === 'rate-invalidate');
  assert.ok(commitAt >= 0 && planInvalidateAt > commitAt && rateInvalidateAt > commitAt,
    'both caches must invalidate only after COMMIT');
  assert.deepEqual(events[planInvalidateAt], { kind: 'plan-invalidate', tenantId: 'tenant-manual' });
  assert.deepEqual(events[rateInvalidateAt], { kind: 'rate-invalidate', tenantId: 'tenant-manual' });
});

test('manual-term CAS losing to a provider attachment touches no tenant mirror or cache', async () => {
  const sub = {
    id: 'sub-raced', tenant_id: 'tenant-raced', status: 'active',
    razorpay_subscription_id: null, cancel_at_period_end: true,
    current_period_end: T0, plan_code: 'enterprise',
  };
  const events = [];
  const client = {
    query: async (q) => {
      events.push(q);
      if (/UPDATE anvatrix\.tenant_subscriptions/.test(q)) return { rowCount: 0 };
      return { rowCount: 0 };
    },
    release: () => {},
  };
  const pool = {
    query: async (q) => ({ rows: /s\.cancel_at_period_end = TRUE/.test(q) ? [sub] : [] }),
    connect: async () => client,
  };
  const originalPlanInvalidate = planCache.invalidate;
  const originalRateInvalidate = planRateCache.invalidate;
  let invalidations = 0;
  planCache.invalidate = () => { invalidations += 1; };
  planRateCache.invalidate = () => { invalidations += 1; };
  try {
    const r = await sweepDunning(pool, { now: plusDays(1) });
    assert.equal(r.manualTermExpired, 0);
  } finally {
    planCache.invalidate = originalPlanInvalidate;
    planRateCache.invalidate = originalRateInvalidate;
  }
  assert.ok(!events.some((q) => /UPDATE anvatrix\.tenants/.test(q)), 'tenant mirror must be untouched');
  assert.equal(invalidations, 0, 'no cache invalidation for a lost CAS');
});

// ── sweepTrialExpiring() — pre-lapse reminders T-2/T-1/T-0 (Day 42) ────────────
const END = plusDays(7); // a trial that ends on day 7

test('>2 days left → no reminder yet', () => {
  assert.equal(sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: null }, plusDays(3.5)).action, 'none');
});

test('~2 days left, none sent → t-2 (daysLeft 2)', () => {
  const a = sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: null }, plusDays(4.5));
  assert.deepEqual(a, { action: 'remind', stage: 't-2', daysLeft: 2 });
});

test('~1 day left, t-2 already sent → t-1', () => {
  const a = sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: 't-2' }, plusDays(5.5));
  assert.deepEqual(a, { action: 'remind', stage: 't-1', daysLeft: 1 });
});

test('last day, t-1 already sent → t-0', () => {
  const a = sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: 't-1' }, plusDays(6.5));
  assert.deepEqual(a, { action: 'remind', stage: 't-0', daysLeft: 0 });
});

test('idempotent: t-0 already sent → none (each milestone fires once)', () => {
  assert.equal(sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: 't-0' }, plusDays(6.5)).action, 'none');
});

test('missed sweeps: last day, NOTHING sent → catch up to t-0 (not a stale t-2)', () => {
  assert.equal(sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: null }, plusDays(6.5)).stage, 't-0');
});

test('already lapsed → none (sweepTrialExpiry owns the expiry, no late reminder)', () => {
  assert.equal(sweepTrialExpiring({ status: 'trial', trial_ends_at: END, trial_reminder_stage: null }, plusDays(8)).action, 'none');
});

test('non-trial / no trial_ends_at → none (defensive)', () => {
  assert.equal(sweepTrialExpiring({ status: 'active', trial_ends_at: END, trial_reminder_stage: null }, plusDays(5)).action, 'none');
  assert.equal(sweepTrialExpiring({ status: 'trial', trial_ends_at: null, trial_reminder_stage: null }, plusDays(5)).action, 'none');
});

// trial_expired email copy MUST exist — else sendDunningEmail silently falls back to the
// 'failed' ("Payment failed") copy, alarming a card-free trial user who never paid.
test('DUNNING_COPY.trial_expired is defined and is NOT a "payment failed" message', () => {
  assert.ok(mail.DUNNING_COPY.trial_expired, 'trial_expired copy must exist');
  assert.doesNotMatch(mail.DUNNING_COPY.trial_expired.subject, /payment failed/i);
  assert.doesNotMatch(mail.DUNNING_COPY.trial_expired.body, /payment failed/i);
});

// Optimistic no-clobber (TOCTOU): the trial row is SELECTed, but its subscription UPDATE
// matches 0 rows (a webhook flipped it to 'active' between SELECT and UPDATE). The sweeper
// must then touch `tenants` 0 times, count 0 expiries, and send no email. Exercised with a
// fake pool (no DB) so it lands the in-transaction guard that the live-DB test can't race.
test('trial UPDATE matching 0 rows (paid mid-sweep) → no tenants write, no expiry counted', async () => {
  const trialRow = { id: 'sub-x', tenant_id: 'ten-x', status: 'trial', trial_ends_at: T0 };
  const sql = [];
  const client = {
    query: async (q) => {
      sql.push(q);
      if (/UPDATE anvatrix\.tenant_subscriptions/.test(q)) return { rowCount: 0 }; // raced → no match
      return { rowCount: 0 };
    },
    release: () => {},
  };
  const pool = {
    // 1st SELECT = dunning (past_due/suspended) → empty; 2nd = trial branch → our row.
    query: async (q) => ({ rows: /status = 'trial'/.test(q) ? [trialRow] : [] }),
    connect: async () => client,
  };
  const r = await sweepDunning(pool, { now: plusDays(1) });
  assert.equal(r.trialExpired, 0);
  assert.ok(!sql.some((q) => /UPDATE anvatrix\.tenants/.test(q)), 'tenants must NOT be written');
});

// ── T5 — full lifecycle (logic-level E2E) ─────────────────────────────────────
// signup→trial → active → payment fails → past_due → T+3 → T+7 → suspended →
// T+14 expire → re-pay → reactivated.
test('E2E: trial → active → fail → dun → suspend → expire → re-pay → active', () => {
  let sub = { status: 'trial', retry_count: 0, past_due_since: null, dunning_stage: 0 };
  const emails = [];

  // charged → active
  let r = transition(sub, 'active', T0);
  sub = { status: 'active', ...r };
  assert.equal(r.email, null);

  // payment fails → past_due + T+0
  r = transition(sub, 'past_due', plusDays(30));
  if (r.email) emails.push(r.email);
  sub = { status: 'past_due', ...r };
  assert.equal(sub.dunning_stage, 1);

  // sweeper T+33 (T+3) → warning
  let a = sweepAction(sub, plusDays(33));
  emails.push(a.email);
  sub.dunning_stage = a.stage;

  // sweeper T+37 (T+7) → final
  a = sweepAction(sub, plusDays(37));
  emails.push(a.email);
  sub.dunning_stage = a.stage;

  // Razorpay halts → suspended
  r = transition(sub, 'suspended', plusDays(38));
  if (r.email) emails.push(r.email);
  sub = { status: 'suspended', ...r };
  assert.ok(sub.retry_count >= MAX_STRIKES);

  // sweeper at T+44 (>=14 days since past_due_since @ day30) → expire
  a = sweepAction(sub, plusDays(44));
  assert.equal(a.action, 'expire');
  sub.status = 'expired';

  // customer re-pays → reactivated
  r = transition(sub, 'active', plusDays(45));
  sub = { status: 'active', ...r };
  assert.deepEqual(
    { status: sub.status, retry_count: sub.retry_count, past_due_since: sub.past_due_since, dunning_stage: sub.dunning_stage },
    { status: 'active', retry_count: 0, past_due_since: null, dunning_stage: 0 }
  );

  // The customer received: T+0 failed, T+3 warning, T+7 final, suspended.
  assert.deepEqual(emails, ['failed', 'warning', 'final', 'suspended']);
});
