'use strict';

// ============================================================================
// Per-tenant automation EXECUTION rate gate — Day 128 (§7.12.2: "100 automation
// executions/min/tenant, configurable").
//
// UNIT = per EVENT (charge 1 per event whose matched actions are about to run), NOT per
// matched-rule and NOT per action. The dispatcher calls checkRate(tenantId) ONCE per event
// in consume() AFTER ruleEngine.matchRules and ONLY when matched.length > 0 (an event that
// matches no rule costs zero budget). Per-event is chosen deliberately:
//   • Zero call-site/signature churn — the seam already calls checkRate(tenantId) once per event.
//   • An event that matches MANY rules (a tenant may have up to maxEnabledPerTenant=200 enabled
//     rules, and a common trigger like customer.created can match >100) can NEVER self-exceed the
//     window on its own — so a legitimate event can never be permanently stalled by the gate.
//   • A transient executeMatched retry re-charges only 1 unit (bounded), not matched.length.
// Day-129's automation_runs records one run per processed event, so its count maps 1:1 to this unit.
//
// STORAGE = in-memory, single-process SLIDING window (2-bucket weighted approximation: current +
// previous minute, the previous weighted by the fraction of the rolling 60s it still overlaps). This
// is O(1) state per tenant, needs no Redis and no DB (no migration, no rls.sql change), and avoids the
// fixed-window 2× boundary burst — appropriate for the runaway-cascade guard this limit exists to be.
//   ASSUMPTION: the dispatcher runs as ONE in-process sweeper (jobs/automationDispatcher.start() is
//   called only from server.start()). With K app instances the effective cap is K×100 and the counter
//   is per-process — acceptable for V1 (same call the HTTP middleware/tenantRateLimit.js made). If the
//   deploy ever scales the dispatcher horizontally, move this to a DB minute-bucket UPSERT.
//
// On deny we return { allowed:false, retryAfterMs } so the dispatcher DEFERS the event (leaves it
// pending, retried in a later window) — it never drops or errors a rate-limited event.
//
// ACCEPTED V1 PROPERTIES (documented, not bugs): (a) the counter is charged on the gate check, so a
// transient executeMatched failure that retries the whole event re-charges 1 unit per retry — counter
// inflation only; the automation_action_log fence still prevents double side-effects. (b) Counts reset
// on process restart. (c) Not shared across instances (see ASSUMPTION).
// ============================================================================

const { config } = require('../config');

const WINDOW_MS = 60000;
const PRUNE_AT = 5000; // opportunistically evict stale tenants once the Map grows past this

// tenantId -> { minute, cur, prev }  (minute = floor(now/WINDOW_MS))
const buckets = new Map();

// Synchronous read-modify-write — single-threaded JS makes the check+increment atomic (no await
// between reading `effective` and writing `cur`), so the in-memory counter is race-free per process.
function gate(tenantId, limit, now) {
  const minute = Math.floor(now / WINDOW_MS);
  let b = buckets.get(tenantId);
  if (!b) {
    b = { minute, cur: 0, prev: 0 };
    buckets.set(tenantId, b);
  } else if (b.minute !== minute) {
    // Roll the window: a brand-new minute carries the immediately-previous minute's count (for the
    // sliding weight); a gap of 2+ minutes means the old traffic is fully outside the window → 0.
    b.prev = minute === b.minute + 1 ? b.cur : 0;
    b.cur = 0;
    b.minute = minute;
  }
  const elapsedFrac = (now % WINDOW_MS) / WINDOW_MS; // 0..1 through the current minute
  const effective = b.cur + b.prev * (1 - elapsedFrac);
  if (effective + 1 > limit) {
    // Re-check when the window has slid to the next minute boundary (cheap, self-corrects if still over).
    return { allowed: false, retryAfterMs: WINDOW_MS - (now % WINDOW_MS) };
  }
  b.cur += 1;
  return { allowed: true };
}

function prune(now) {
  const minute = Math.floor(now / WINDOW_MS);
  for (const [tid, b] of buckets) {
    // More than a full window old → no live-window weight left (the next gate() call would zero it via
    // the roll-forward anyway). Evict regardless of cur, else a burst-then-silent tenant leaks its slot
    // forever (cur>0 from a past minute is never re-zeroed unless that tenant calls gate() again).
    if (b.minute < minute - 1) buckets.delete(tid);
  }
}

// Public gate. `opts.limit` / `opts.now` are test seams (explicit limit + injected clock). The isTest
// bypass is conditional on NO explicit limit: the full `node --test` suite drives the real dispatcher
// (which calls checkRate(tenantId) with no opts) and must NOT self-throttle — but a unit test that
// passes opts.limit exercises the REAL counting path even under isTest.
async function checkRate(tenantId, opts = {}) {
  if (config.isTest && opts.limit === undefined) return { allowed: true };
  if (!tenantId) return { allowed: true }; // never block an event that somehow lacks a tenant
  const limit = opts.limit !== undefined ? opts.limit : config.automation.maxExecutionsPerMinPerTenant;
  const now = opts.now !== undefined ? opts.now : Date.now();
  if (buckets.size > PRUNE_AT) prune(now);
  return gate(tenantId, limit, now);
}

// Test-only: clear all per-tenant state so cases don't leak counts into each other.
function _resetForTest() {
  buckets.clear();
}

module.exports = { checkRate, _resetForTest };
