// ERP link sweeper — 23-Dec-2026, owner request.
//
// Every ten minutes (the ERP's own rhythm) for the ONE company the link is set up for:
//
//   1. read the recent bills from the ERP and copy them into erp_bills;
//   2. once a day, from 06:30 in the company's own timezone: the whole customer master, the
//      running kitty accounts, a wider re-read of bills (late returns), and the day's CRM-Lite
//      calling list (thank you / birthday-anniversary / kitty instalment);
//   3. decide every unlocked bill — put it on the CRM person who earned it, or record why not.
//
// An in-process setInterval loop like the other sweepers (NO Redis/BullMQ). adminPool, never a
// request's req.db. The ERP is only ever READ (services/erpSource.js). Does nothing at all unless
// ERP_DATABASE_URL and ERP_TENANT_ID are set — so every other install and every test is untouched.
//
// runOnce({ masters: true }) is the admin's "Sync now" button and the local demo's entry point.

const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');
const erpSource = require('../services/erpSource');
const erpLink = require('../services/erpLink');
const callingTasks = require('../services/callingTasks');

const EVENT_TYPE = 'incentive.bill_credited';

let timer = null;
let running = false; // in-process overlap guard
let active = null; // the in-flight run (so stop() can await it)

// Minutes after local midnight for 'YYYY-MM-DD HH24:MI' style clocks are not needed here: the
// database already knows the company's day; only "is it past 06:30 there" is worked out in SQL.
async function localMinutes(tenantId) {
  const { rows } = await adminPool.query(
    `SELECT (EXTRACT(HOUR FROM lt.t) * 60 + EXTRACT(MINUTE FROM lt.t))::int AS minutes
       FROM anvatrix.tenants t
      CROSS JOIN LATERAL (SELECT now() AT TIME ZONE COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata') AS t) lt
      WHERE t.id = $1`,
    [tenantId]
  );
  return rows[0] ? rows[0].minutes : null;
}

async function withTransaction(fn) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    await client.query('SET LOCAL search_path = anvatrix, public');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

// Post-commit, best-effort: the in-app notification row is already saved.
async function sendPushes(tenantId, pushes) {
  for (const p of pushes) {
    try {
      // eslint-disable-next-line no-await-in-loop
      if (!(await pushAllowed(adminPool, tenantId, p.userId, EVENT_TYPE))) continue;
      // eslint-disable-next-line no-await-in-loop
      const tk = await adminPool.query(
        `SELECT fcm_token FROM anvatrix.device_tokens
          WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
        [tenantId, p.userId]
      );
      const tokens = tk.rows.map((x) => x.fcm_token);
      if (tokens.length === 0) continue;
      // eslint-disable-next-line no-await-in-loop
      const result = await sendToTokens({
        tokens,
        title: p.title,
        body: p.body,
        data: { type: EVENT_TYPE, deep_link: `anvatrix://lead/${p.leadId}` },
      });
      if (result.dead && result.dead.length > 0) {
        // eslint-disable-next-line no-await-in-loop
        await adminPool.query(
          `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
          [result.dead]
        );
      }
    } catch (e) {
      logger.warn({ err: e.message }, '[erp-sync] push failed (the in-app notification is saved)');
    }
  }
}

// One full pass for the configured company. `source` can be swapped by a test; `billsSince`
// ('YYYY-MM-DD') re-reads and re-decides bills from an older day than the usual window.
async function runOnce({
  masters = false, source = erpSource, tenantId = config.erp.tenantId, push = true, billsSince = null,
} = {}) {
  const info = await erpLink.tenantInfo(adminPool, tenantId);
  if (!info) throw new Error('erp_tenant_not_found');
  const state = await erpLink.getState(adminPool, tenantId);
  const counts = {};
  try {
    const minutes = await localMinutes(tenantId);
    const dueToday = state.tasks_built_for !== info.today && minutes != null && minutes >= config.erp.mastersAtMinutes;
    const doMasters = masters || !state.masters_synced_at || dueToday;

    if (doMasters) {
      counts.customers = await erpLink.syncCustomers(adminPool, tenantId, await source.fetchCustomers());
      counts.kitty_accounts = await erpLink.syncKitty(adminPool, tenantId, await source.fetchKittyAccounts());
    }
    const win = erpLink.billWindow({ state, info, recentDays: config.erp.recentDays, full: doMasters });
    if (billsSince && billsSince >= win.from && billsSince < win.since) win.since = billsSince;
    counts.bills = await erpLink.syncBills(adminPool, tenantId, await source.fetchBills(win.since), { from: win.from });

    const matched = await erpLink.matchBills(adminPool, tenantId, { since: win.since, withTransaction });
    counts.bills_looked = matched.looked;
    counts.credited = matched.credited;
    counts.removed = matched.removed;

    if (doMasters) counts.calling = await callingTasks.buildDay(adminPool, tenantId, info.today);
    else counts.calling_assigned = await callingTasks.assignUnassigned(adminPool, tenantId);

    await erpLink.recordRun(adminPool, tenantId, { counts: { ...counts, at: new Date().toISOString() } });
    if (push && matched.pushes.length > 0) await sendPushes(tenantId, matched.pushes);
    return counts;
  } catch (e) {
    await erpLink.recordRun(adminPool, tenantId, { error: e.message }).catch(() => {});
    throw e;
  }
}

async function tick(opts = {}) {
  if (running || !erpSource.isConfigured()) return null;
  running = true;
  try {
    return await runOnce(opts);
  } finally {
    running = false;
  }
}

const isBusy = () => running;

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !config.erp.sweeperEnabled || !erpSource.isConfigured()) return;
  const fire = () => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[erp-sync] run failed'));
    active.finally(() => {
      active = null;
    });
  };
  timer = setInterval(fire, config.erp.sweepIntervalMs);
  timer.unref();
  // First pull shortly after boot, not ten minutes later.
  setTimeout(fire, 15000).unref();
  logger.info({ everyMs: config.erp.sweepIntervalMs }, '[erp-sync] sweeper started');
}

// Stop the interval AND await any in-flight run so shutdown never races pool.end().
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
      /* already logged */
    }
  }
  running = false;
  await erpSource.close().catch(() => {});
}

module.exports = { tick, runOnce, start, stop, isBusy, _test: { withTransaction } };
