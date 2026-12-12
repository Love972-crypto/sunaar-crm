// Onboarding lifecycle-email DRIP sweeper (Sprint 13, Day 66 · §7.1.5 / §9).
//
// An in-process setInterval loop (mirrors dunningSweeper / leaveAccrualSweeper — NO
// node-cron/BullMQ, none exists). It advances a new tenant through a 3-step lifecycle
// drip and sends the matching marketing email at each step:
//
//   (provisionTenant) ── T+0 ──▶ stage='welcome'   (welcome email fired there, NOT here)
//   welcome           ── T+1 ──▶ stage='check_in'        (sendCheckInEmail)
//   check_in          ── T+3 ──▶ stage='feature_highlight' (sendFeatureHighlightEmail, terminal)
//
// The 'welcome' stage is stamped by provisionTenant after COMMIT; the sweeper ONLY ever
// advances welcome→check_in and check_in→feature_highlight. A NULL stage (legacy tenant
// provisioned before this migration) or the terminal 'feature_highlight' is never touched,
// so old tenants are never retroactively dripped.
//
// Cross-tenant by design → adminPool (which BYPASSES RLS) → EVERY statement carries an
// explicit tenant_id. Idempotent: the stage is advanced with a strict-ordinal CAS UPDATE
// (`WHERE onboarding_drip_stage = <current>`), mirroring dunning's trial_reminder_stage —
// so two ticks racing the same milestone advance exactly once (the loser gets rowCount=0
// and sends no mail). The age gate (asOf::date - created_at::date) means a tenant that
// missed a sweep simply advances on the next qualifying tick.
//
// The email senders (mail.sendCheckInEmail / sendFeatureHighlightEmail) are best-effort:
// they self-check the marketing gate and never throw. The stage advances FIRST and is
// independent of the send outcome, so a down SMTP can't strand a tenant on a stage or
// spam-retry the same milestone every tick.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const mail = require('../mail');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// PURE single-step transition. Given the tenant's current drip stage and its age in days,
// return the next action — or null when nothing is due yet (or the stage is NULL/terminal).
// Single-step by design: a tenant that skipped a sweep advances one step per qualifying tick.
//   welcome  && ageDays >= 1 → check_in
//   check_in && ageDays >= 3 → feature_highlight
//   anything else            → null
function dripAction(stage, ageDays) {
  if (stage === 'welcome' && ageDays >= 1) return { next: 'check_in' };
  if (stage === 'check_in' && ageDays >= 3) return { next: 'feature_highlight' };
  return null;
}

// Advance every tenant whose drip stage is due, sending the matching email. The TEST SEAM:
// asOfDate ('YYYY-MM-DD' or a Date) is injectable so a test drives the age gate without
// waiting real days; production defaults to the real clock. Returns the count advanced.
async function runDrip({ asOfDate } = {}) {
  // Normalise to a Date so a test may pass either a 'YYYY-MM-DD' string or a Date.
  const asOf = asOfDate ? new Date(asOfDate) : new Date();

  // Find every tenant still mid-drip, with its super_admin recipient + age in days. The age is
  // computed in SQL ((asOf::date - created_at::date)) so it matches the pure dripAction gate.
  // import_leads comes from the onboarding-progress row (LEFT JOIN → null/false when absent).
  const { rows } = await adminPool.query(
    `SELECT ts.tenant_id,
            ts.onboarding_drip_stage AS stage,
            ($1::date - t.created_at::date) AS age_days,
            u.email AS to_email,
            u.name  AS to_name,
            COALESCE(op.import_leads, FALSE) AS import_leads
       FROM anvatrix.tenant_subscriptions ts
       JOIN anvatrix.tenants t ON t.id = ts.tenant_id
       JOIN LATERAL (
         SELECT email, name FROM anvatrix.users
          WHERE tenant_id = ts.tenant_id AND role = 'super_admin' AND is_active = TRUE
          ORDER BY created_at
          LIMIT 1
       ) u ON true
       LEFT JOIN anvatrix.tenant_onboarding_progress op ON op.tenant_id = ts.tenant_id
      WHERE ts.onboarding_drip_stage IN ('welcome', 'check_in')`,
    [asOf]
  );

  let advanced = 0;
  for (const row of rows) {
    const action = dripAction(row.stage, Number(row.age_days));
    if (!action) continue;

    // Strict-ordinal CAS: the WHERE on the PRIOR stage guarantees exactly-once even if two
    // ticks race — the loser gets rowCount=0 and sends no mail. Explicit tenant_id always.
    let updated;
    try {
      // eslint-disable-next-line no-await-in-loop
      updated = await adminPool.query(
        `UPDATE anvatrix.tenant_subscriptions
            SET onboarding_drip_stage = $2, updated_at = now()
          WHERE tenant_id = $1 AND onboarding_drip_stage = $3`,
        [row.tenant_id, action.next, row.stage]
      );
    } catch (e) {
      logger.error({ err: e.message, tenantId: row.tenant_id }, '[onboarding-drip] stage advance failed');
      continue;
    }
    if (updated.rowCount !== 1) continue; // another tick advanced it under us → no email

    advanced += 1;
    // Best-effort send AFTER the committed advance — a send failure must not re-fire the stage.
    try {
      if (action.next === 'check_in') {
        // eslint-disable-next-line no-await-in-loop
        await mail.sendCheckInEmail(adminPool, {
          to: row.to_email,
          name: row.to_name,
          tenantId: row.tenant_id,
          importedLeads: row.import_leads,
        });
      } else if (action.next === 'feature_highlight') {
        // eslint-disable-next-line no-await-in-loop
        await mail.sendFeatureHighlightEmail(adminPool, {
          to: row.to_email,
          name: row.to_name,
          tenantId: row.tenant_id,
        });
      }
    } catch (e) {
      logger.error(
        { err: e.message, tenantId: row.tenant_id, stage: action.next },
        '[onboarding-drip] email failed'
      );
    }
  }
  return advanced;
}

// One sweep on the real clock. The in-process overlap guard mirrors the other sweepers.
async function tick() {
  if (running) return 0;
  running = true;
  try {
    return await runDrip();
  } finally {
    running = false;
  }
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.onboardingDrip.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return; // skip an overlapping tick without clobbering `active`
    active = tick().catch((e) => logger.error({ err: e.message }, '[onboarding-drip] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.onboardingDrip.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.onboardingDrip.sweepIntervalMs }, '[onboarding-drip] sweeper started');
}

// Stop the interval AND await any in-flight tick so shutdown never races pool.end().
async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try {
      await inFlight;
    } catch {
      /* already logged by the interval .catch */
    }
  }
  running = false;
}

module.exports = { dripAction, runDrip, tick, start, stop };
