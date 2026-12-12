'use strict';
// ============================================================================
// Failed-payment state machine + dunning schedule (apptask Day 35 · §7.15, §9).
//
// Razorpay already drives the STATUS (pending→past_due, halted→suspended). This
// layer adds the bits Razorpay doesn't: a strike counter, the "past-due since"
// clock, and the dunning email cadence — then expires a never-recovered sub.
//
//   trial/active ──payment fails──▶ past_due  (T+0 "failed" email, retry_count=1)
//   past_due ──more fails──▶ retry_count++ ; at 3 strikes ──▶ suspended
//   past_due/suspended ── T+3 "warning" · T+7 "final" (time-based sweeper)
//   past_due/suspended ── T+14 ──▶ expired  (grace over)
//   any state ──successful charge──▶ active  (reset: retry_count=0, clock cleared)
//
// SEPARATE path (Day 40 · card-free trial that never paid): a 'trial' row whose
// trial_ends_at has passed ──▶ 'expired' (drop to Free). This is NOT the dunning clock
// above (that is for FAILED payments); sweepTrialExpiry() holds the decision and
// sweepDunning() runs it as a second branch.
//
// SEPARATE path (manual fixed-term grants): an 'active' row deliberately marked
// cancel_at_period_end=TRUE, with NO Razorpay subscription id, expires after its
// current_period_end. The tenant ACCOUNT stays active; only its effective subscription
// ends and the legacy tenants.plan mirror falls back to Free.
//
// The PURE functions (transition / sweepAction / sweepTrialExpiry /
// sweepManualTermExpiry) hold all the logic and are unit-tested with no DB. The DB
// wrappers just apply their decisions + send the email.
// ============================================================================
const mail = require('../mail');
const planRateCache = require('./planRateCache');
const planCache = require('./planCache');

const MAX_STRIKES = 3;
const EXPIRE_DAYS = 14;
const DAY_MS = 24 * 60 * 60 * 1000;

// Time-based dunning milestones (days since the first failure). T+14 is handled
// by the expire branch, not here.
const SCHEDULE = [
  { day: 0, stage: 1, email: 'failed' }, // T+0  payment failed
  { day: 3, stage: 2, email: 'warning' }, // T+3  warning
  { day: 7, stage: 3, email: 'final' }, // T+7  final notice
];

const _isDue = (st) => st === 'past_due' || st === 'suspended';
const _terminal = (st) => st === 'cancelled' || st === 'expired';

/**
 * Compute the new dunning fields when Razorpay reports a status change.
 * @param prev {status, retry_count, past_due_since, dunning_stage}
 * @param newStatus mapped status ('active'|'past_due'|'suspended'|'trial'|...)
 * @returns {retry_count, past_due_since, dunning_stage, email|null}
 */
function transition(prev, newStatus, now = new Date()) {
  let retry = prev.retry_count || 0;
  let since = prev.past_due_since || null;
  let stage = prev.dunning_stage || 0;
  let email = null;

  if (newStatus === 'active' || newStatus === 'trial') {
    // Recovered (charged) or back on trial → clear the dunning clock.
    return { retry_count: 0, past_due_since: null, dunning_stage: 0, email: null };
  }

  if (newStatus === 'past_due') {
    if (!_isDue(prev.status)) {
      // First failure → start the clock + T+0 email.
      since = now;
      retry = 1;
      stage = 1;
      email = 'failed';
    } else {
      retry += 1; // another strike while already past-due
    }
  } else if (newStatus === 'suspended') {
    since = since || now;
    retry = Math.max(retry, MAX_STRIKES);
    if (stage < 4) {
      stage = 4;
      email = 'suspended';
    }
  }
  // cancelled / expired → leave fields as-is (terminal), no email.
  return { retry_count: retry, past_due_since: since, dunning_stage: stage, email };
}

/**
 * What the periodic sweeper should do for a still-unpaid sub.
 * @param sub {status, past_due_since, dunning_stage}
 * @returns {action:'none'} | {action:'email', stage, email} | {action:'expire', email|null}
 */
function sweepAction(sub, now = new Date()) {
  if (!_isDue(sub.status) || !sub.past_due_since) return { action: 'none' };
  const days = Math.floor((now.getTime() - new Date(sub.past_due_since).getTime()) / DAY_MS);
  const stage = sub.dunning_stage || 0;

  if (days >= EXPIRE_DAYS) {
    if (sub.status === 'expired') return { action: 'none' };
    return { action: 'expire', email: stage < 4 ? 'suspended' : null };
  }
  // Latest milestone reached but not yet sent (catch up after missed days; send once).
  let due = null;
  for (const m of SCHEDULE) if (days >= m.day && stage < m.stage) due = m;
  return due ? { action: 'email', stage: due.stage, email: due.email } : { action: 'none' };
}

/**
 * Card-free trial expiry (Day 40 · §7.15, Finalblueprint "trial → Free on day 8").
 * When a 7-day trial lapses with no upgrade, the tenant drops to the FREE plan — we write
 * status='expired' (NOT 'suspended') deliberately:
 *   • planLimits.planFor() excludes 'expired' from its active set → the tenant falls to
 *     Free with ZERO extra code;
 *   • billing.js's resurrection guard (status NOT IN ('cancelled','expired')) makes
 *     'expired' permanent against a stale / at-least-once Razorpay redelivery — 'suspended'
 *     is NOT guarded and would be revivable.
 * Trial rows have razorpay_subscription_id IS NULL, so this NEVER goes through
 * applyTransition() (which keys on razorpay_subscription_id and would silently no-op).
 * Pure (no DB) → unit-tested like sweepAction.
 * @param sub {status, trial_ends_at}
 * @returns {action:'none'} | {action:'expire', email:'trial_expired'}
 */
function sweepTrialExpiry(sub, now = new Date()) {
  if (sub.status !== 'trial' || !sub.trial_ends_at) return { action: 'none' };
  // Strict '>' so the full 7th day still counts as trial; boundary now == trial_ends_at → none.
  if (now.getTime() > new Date(sub.trial_ends_at).getTime()) {
    return { action: 'expire', email: 'trial_expired' };
  }
  return { action: 'none' };
}

/**
 * Fixed-term, manually granted subscription expiry.
 *
 * This is intentionally narrower than "active + period ended": Razorpay/provider-backed
 * rows own their lifecycle through signed webhooks, while permanent complimentary rows
 * have cancel_at_period_end=FALSE and/or no current_period_end. Only an explicitly finite,
 * provider-less grant may be expired by the local clock.
 * @param sub {status, razorpay_subscription_id, cancel_at_period_end, current_period_end}
 * @returns {action:'none'} | {action:'expire'}
 */
function sweepManualTermExpiry(sub, now = new Date()) {
  if (sub.status !== 'active') return { action: 'none' };
  if (sub.razorpay_subscription_id != null) return { action: 'none' };
  if (sub.cancel_at_period_end !== true || !sub.current_period_end) return { action: 'none' };
  // Strict '<': the grant remains active at the exact period-end boundary.
  if (new Date(sub.current_period_end).getTime() < now.getTime()) return { action: 'expire' };
  return { action: 'none' };
}

// Day 42 — trial-EXPIRING reminders (T-2 / T-1 / T-0), BEFORE the trial lapses. Simple UTC
// day-windows (V1). Idempotent via trial_reminder_stage (NULL → t-2 → t-1 → t-0) so each
// milestone emails exactly once; a missed sweep catches up to the latest applicable milestone.
// DISTINCT from sweepTrialExpiry (which fires AFTER lapse). Pure (no DB) → unit-tested.
const TRIAL_REMINDERS = [
  { maxDaysLeft: 2, stage: 't-2', order: 1, daysLeft: 2 },
  { maxDaysLeft: 1, stage: 't-1', order: 2, daysLeft: 1 },
  { maxDaysLeft: 0, stage: 't-0', order: 3, daysLeft: 0 },
];
const _remOrder = (s) => (TRIAL_REMINDERS.find((m) => m.stage === s) || { order: 0 }).order;

function sweepTrialExpiring(sub, now = new Date()) {
  if (sub.status !== 'trial' || !sub.trial_ends_at) return { action: 'none' };
  const ms = new Date(sub.trial_ends_at).getTime() - now.getTime();
  if (ms <= 0) return { action: 'none' }; // already lapsed → sweepTrialExpiry handles it
  const daysLeft = Math.floor(ms / DAY_MS);
  const cur = _remOrder(sub.trial_reminder_stage);
  // Send the most-advanced milestone whose window is reached but not yet sent (catch-up, once).
  let due = null;
  for (const m of TRIAL_REMINDERS) if (daysLeft <= m.maxDaysLeft && m.order > cur) due = m;
  return due ? { action: 'remind', stage: due.stage, daysLeft: due.daysLeft } : { action: 'none' };
}

// ── DB wrappers (run post-migration; columns added by migrate-dunning-state.sql) ──

async function _superAdminEmail(pool, tenantId) {
  const { rows } = await pool.query(
    `SELECT email, name FROM anvatrix.users
      WHERE tenant_id = $1 AND role = 'super_admin' AND is_active = TRUE
      ORDER BY created_at LIMIT 1`,
    [tenantId]
  );
  return rows[0] || null;
}

/** Apply a webhook status change's dunning side-effects (best-effort; never throws to caller). */
async function applyTransition(pool, sub /* razorpay subscription entity */, newStatus, log) {
  const { rows } = await pool.query(
    `SELECT tenant_id, status, retry_count, past_due_since, dunning_stage
       FROM anvatrix.tenant_subscriptions WHERE razorpay_subscription_id = $1 LIMIT 1`,
    [sub.id]
  );
  if (!rows.length) return;
  const prev = rows[0];
  const next = transition(prev, newStatus);
  await pool.query(
    `UPDATE anvatrix.tenant_subscriptions
        SET retry_count = $1, past_due_since = $2, dunning_stage = $3, updated_at = now()
      WHERE razorpay_subscription_id = $4`,
    [next.retry_count, next.past_due_since, next.dunning_stage, sub.id]
  );
  // Day 67 — a downgrade/suspend (past_due / suspended / cancelled / expired) LOWERS or removes
  // the tenant's rate cap. Drop the cached cap so it takes effect on the next /v1 request rather
  // than lingering for up to the 120s TTL. (active/trial recovery is left to the webhook activation
  // hook + TTL.) Pure in-memory delete — never throws, but guarded so it can't break the txn.
  try {
    if (['past_due', 'suspended', 'cancelled', 'expired'].includes(newStatus)) {
      planRateCache.invalidate(prev.tenant_id);
      planCache.invalidate(prev.tenant_id); // Day 204 — downgrade/suspend takes effect NOW
    }
  } catch { /* cache invalidate is best-effort */ }
  if (next.email && mail.isEnabled()) {
    const u = await _superAdminEmail(pool, prev.tenant_id);
    if (u && u.email) await mail.sendDunningEmail(u.email, u.name, next.email);
  }
}

/** Periodic sweep: send T+3/T+7 emails + expire subs past the 14-day grace.
 *  Cross-tenant (adminPool); a TEST may pass { tenantId } to scope to its fixtures. */
async function sweepDunning(pool, { log, now = new Date(), tenantId } = {}) {
  const params = [];
  let tenantClause = '';
  if (tenantId) {
    params.push(tenantId);
    tenantClause = ` AND tenant_id = $${params.length}`;
  }
  const { rows } = await pool.query(
    `SELECT id, tenant_id, status, past_due_since, dunning_stage
       FROM anvatrix.tenant_subscriptions
      WHERE status IN ('past_due','suspended') AND past_due_since IS NOT NULL${tenantClause}`,
    params
  );
  let acted = 0;
  for (const sub of rows) {
    const a = sweepAction(sub, now);
    if (a.action === 'none') continue;
    try {
      if (a.action === 'expire') {
        await pool.query(
          `UPDATE anvatrix.tenant_subscriptions
              SET status = 'expired', dunning_stage = 4, updated_at = now() WHERE id = $1`,
          [sub.id]
        );
      } else {
        await pool.query(
          `UPDATE anvatrix.tenant_subscriptions
              SET dunning_stage = $1, updated_at = now() WHERE id = $2`,
          [a.stage, sub.id]
        );
      }
      if (a.email && mail.isEnabled()) {
        const u = await _superAdminEmail(pool, sub.tenant_id);
        if (u && u.email) await mail.sendDunningEmail(u.email, u.name, a.email);
      }
      acted += 1;
    } catch (e) {
      (log && log.error ? log.error : console.error)(
        { err: e.message, sub: sub.id },
        '[dunning] sweep step failed'
      );
    }
  }

  // ── Manual fixed-term branch: finite complimentary grant → Free after its term.
  // Razorpay-backed subscriptions are excluded because their signed provider webhooks own
  // cancellation/expiry. Permanent complimentary rows are excluded by the explicit
  // cancel_at_period_end + current_period_end predicates. The same injected clock ($1)
  // drives both the SQL candidate set and the pure-function decision.
  const manualTermParams = [now];
  let manualTermTenantClause = '';
  if (tenantId) {
    manualTermParams.push(tenantId);
    manualTermTenantClause = ` AND s.tenant_id = $${manualTermParams.length}`;
  }
  const manualTermRows = (
    await pool.query(
      `SELECT s.id, s.tenant_id, s.status, s.razorpay_subscription_id,
              s.cancel_at_period_end, s.current_period_end, p.code AS plan_code
         FROM anvatrix.tenant_subscriptions s
         JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
        WHERE s.status = 'active'
          AND s.razorpay_subscription_id IS NULL
          AND s.cancel_at_period_end = TRUE
          AND s.current_period_end IS NOT NULL
          AND s.current_period_end < $1${manualTermTenantClause}`,
      manualTermParams
    )
  ).rows;
  let manualTermExpired = 0;
  for (const sub of manualTermRows) {
    if (sweepManualTermExpiry(sub, now).action !== 'expire') continue;
    const client = await pool.connect();
    let expired = false;
    try {
      await client.query('BEGIN');
      // Repeat every eligibility predicate in the write (optimistic CAS). If a concurrent
      // checkout/provider attachment or grant extension won the race after the SELECT,
      // rowCount=0 and neither the tenant mirror nor either cache is touched.
      const r = await client.query(
        `UPDATE anvatrix.tenant_subscriptions
            SET status = 'expired', updated_at = now()
          WHERE id = $1
            AND status = 'active'
            AND razorpay_subscription_id IS NULL
            AND cancel_at_period_end = TRUE
            AND current_period_end IS NOT NULL
            AND current_period_end < $2`,
        [sub.id, now]
      );
      if (r.rowCount === 1) {
        // tenants.status is deliberately untouched: expiry downgrades entitlements, not the
        // customer's account/login. Only replace a still-matching legacy plan mirror so a
        // concurrent owner/platform plan change cannot be clobbered.
        await client.query(
          `UPDATE anvatrix.tenants
              SET plan = 'free'
            WHERE id = $1
              AND status = 'active'
              AND deleted_at IS NULL
              AND plan = $2::anvatrix.tenant_plan`,
          [sub.tenant_id, sub.plan_code]
        );
      }
      await client.query('COMMIT');
      expired = r.rowCount === 1;
    } catch (e) {
      await client.query('ROLLBACK').catch(() => {});
      (log && log.error ? log.error : console.error)(
        { err: e.message, sub: sub.id },
        '[dunning] manual-term expiry step failed'
      );
      continue;
    } finally {
      client.release();
    }
    if (expired) {
      manualTermExpired += 1;
      // Post-COMMIT only: an invalidation before commit could let a concurrent read refill
      // either cache with the old paid plan. Each cache is independent/best-effort.
      try { planRateCache.invalidate(sub.tenant_id); } catch { /* best-effort */ }
      try { planCache.invalidate(sub.tenant_id); } catch { /* best-effort */ }
    }
  }

  // ── Trial-expiry branch (Day 40): card-free trial lapsed → drop to Free (status='expired').
  // SEPARATE query — trial rows have past_due_since = NULL and are invisible to the dunning
  // sweep above. The time predicate is PARAMETERIZED ($1 = now) so the test-injected clock
  // and the pure sweepTrialExpiry() decision share ONE time source.
  const trialParams = [now];
  let trialTenantClause = '';
  if (tenantId) {
    trialParams.push(tenantId);
    trialTenantClause = ` AND tenant_id = $${trialParams.length}`;
  }
  const trialRows = (
    await pool.query(
      `SELECT id, tenant_id, status, trial_ends_at
         FROM anvatrix.tenant_subscriptions
        WHERE status = 'trial' AND trial_ends_at IS NOT NULL AND trial_ends_at < $1${trialTenantClause}`,
      trialParams
    )
  ).rows;
  let trialExpired = 0;
  for (const sub of trialRows) {
    if (sweepTrialExpiry(sub, now).action !== 'expire') continue;
    const client = await pool.connect();
    let expired = false;
    try {
      await client.query('BEGIN');
      // Optimistic 'AND status = trial': if a webhook flipped this row to 'active' (the tenant
      // paid in the trial's final second), rowCount = 0 → we touch NOTHING (no tenants write,
      // no email), avoiding a wrong suspension and a tenants↔subscriptions split-brain.
      const r = await client.query(
        `UPDATE anvatrix.tenant_subscriptions SET status = 'expired', updated_at = now()
          WHERE id = $1 AND status = 'trial'`,
        [sub.id]
      );
      if (r.rowCount === 1) {
        await client.query(
          `UPDATE anvatrix.tenants SET status = 'expired' WHERE id = $1 AND status = 'trial'`,
          [sub.tenant_id]
        );
      }
      await client.query('COMMIT');
      expired = r.rowCount === 1;
    } catch (e) {
      await client.query('ROLLBACK').catch(() => {});
      (log && log.error ? log.error : console.error)(
        { err: e.message, sub: sub.id },
        '[dunning] trial-expiry step failed'
      );
      continue;
    } finally {
      client.release();
    }
    // Email AFTER the committed txn (best-effort): a send failure must NOT roll back the
    // expiry (it already committed) nor be mis-logged as a sweep failure.
    if (expired) {
      trialExpired += 1;
      if (mail.isEnabled()) {
        try {
          const u = await _superAdminEmail(pool, sub.tenant_id);
          if (u && u.email) await mail.sendDunningEmail(u.email, u.name, 'trial_expired');
        } catch (e) {
          (log && log.error ? log.error : console.error)(
            { err: e.message, sub: sub.id },
            '[dunning] trial-expiry email failed'
          );
        }
      }
    }
  }

  // ── Trial-EXPIRING reminders branch (Day 42): T-2/T-1/T-0 nudges BEFORE the trial lapses.
  // Scans only trials within the reminder window (≤3 days out) whose stage isn't yet 't-0'.
  const remindParams = [now];
  let remindTenantClause = '';
  if (tenantId) {
    remindParams.push(tenantId);
    remindTenantClause = ` AND tenant_id = $${remindParams.length}`;
  }
  const remindRows = (
    await pool.query(
      `SELECT id, tenant_id, status, trial_ends_at, trial_reminder_stage
         FROM anvatrix.tenant_subscriptions
        WHERE status = 'trial' AND trial_ends_at IS NOT NULL
          AND trial_ends_at > $1 AND trial_ends_at < $1 + interval '3 days'
          AND (trial_reminder_stage IS NULL OR trial_reminder_stage <> 't-0')${remindTenantClause}`,
      remindParams
    )
  ).rows;
  let reminded = 0;
  for (const sub of remindRows) {
    const a = sweepTrialExpiring(sub, now);
    if (a.action !== 'remind') continue;
    try {
      // Advance the dedup stage FIRST as a COMPARE-AND-SWAP: the extra `<> $1` makes a
      // concurrent sweep (a 2nd instance) at the same milestone get rowCount=0 → it won't
      // double-send. The 'AND status=trial' also skips a just-upgraded row. Stage advances
      // even when mail is OFF, so a down SMTP can't spam-retry every tick.
      const r = await pool.query(
        `UPDATE anvatrix.tenant_subscriptions SET trial_reminder_stage = $1, updated_at = now()
          WHERE id = $2 AND status = 'trial'
            AND (trial_reminder_stage IS NULL OR trial_reminder_stage <> $1)`,
        [a.stage, sub.id]
      );
      if (r.rowCount !== 1) continue; // upgraded under us → no email
      reminded += 1;
      if (mail.isEnabled()) {
        const u = await _superAdminEmail(pool, sub.tenant_id);
        if (u && u.email) await mail.sendTrialExpiringEmail(u.email, u.name, a.daysLeft);
      }
    } catch (e) {
      (log && log.error ? log.error : console.error)(
        { err: e.message, sub: sub.id },
        '[dunning] trial-reminder step failed'
      );
    }
  }

  return {
    swept: rows.length, acted,
    manualTermSwept: manualTermRows.length, manualTermExpired,
    trialSwept: trialRows.length, trialExpired,
    remindSwept: remindRows.length, reminded,
  };
}

module.exports = {
  MAX_STRIKES,
  EXPIRE_DAYS,
  SCHEDULE,
  transition,
  sweepAction,
  sweepTrialExpiry,
  sweepManualTermExpiry,
  sweepTrialExpiring,
  applyTransition,
  sweepDunning,
};
