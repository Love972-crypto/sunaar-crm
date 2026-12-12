// Month-end WhatsApp overage sweeper (Day 77 · §7.6, §9.3).
//
// In-process setInterval (mirrors leaveAccrualSweeper — NO node-cron/BullMQ). On the 1st of each
// month at >= 02:00 IST it bills the PRIOR month: for every METERED tenant (a plan with
// wa_msgs_per_mo, status active/past_due) it calls runOverage() to compute overage and create a
// PENDING billing_invoices row. NO auto-charge — Razorpay collection is wired later.
//
// Billing TZ = IST (Asia/Kolkata) consistently — India-only V1 — and branch-INDEPENDENT, so a
// branchless tenant is still billed (the leave sweeper's branch-join would silently skip it).
// Idempotency lives in runOverage (pre-check + the partial unique index), so a tick that fires
// many times during the 02:00 window invoices each tenant-month exactly once.
//
// start() is called ONLY from server.start() so a test require never spins a timer; tests call
// services/messagingCosts.runOverage() directly (date-injectable), bypassing the clock gate.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const { runOverage } = require('../services/messagingCosts');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// One sweep: if it's the 1st of the month (>= 02:00 IST), bill every metered tenant's prior month.
// The optional tenantId lets a test scope to its own fixture.
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    // Clock gate + the month to bill (the prior IST month), in one query.
    const gate = await adminPool.query(
      `SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date
                = date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')::date
              AND (now() AT TIME ZONE 'Asia/Kolkata')::time >= TIME '02:00' AS due,
              (date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata') - INTERVAL '1 month')::date AS billing_month`
    );
    if (!gate.rows[0].due) return 0;
    const billingMonth = gate.rows[0].billing_month;

    const params = [];
    let tclause = '';
    if (tenantId) {
      params.push(tenantId);
      tclause = ` AND ts.tenant_id = $${params.length}`;
    }
    // Metered tenants only (a plan that defines wa_msgs_per_mo; active/past_due).
    const due = await adminPool.query(
      `SELECT ts.tenant_id
         FROM anvatrix.tenant_subscriptions ts
         JOIN anvatrix.subscription_plans sp ON sp.id = ts.plan_id
        WHERE ts.status IN ('active','past_due')
          AND (sp.limits->>'wa_msgs_per_mo') IS NOT NULL${tclause}`,
      params
    );
    for (const row of due.rows) {
      // eslint-disable-next-line no-await-in-loop
      const out = await runOverage({ tenantId: row.tenant_id, billingMonth });
      if (out === 'invoiced') processed += 1;
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.monthEndOverage.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[wa-overage] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.monthEndOverage.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.monthEndOverage.sweepIntervalMs }, '[wa-overage] sweeper started');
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

module.exports = { tick, start, stop };
