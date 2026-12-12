// Quarterly state minimum-wage refresh sweeper (Sprint 31 · Day 154).
//
// In-process setInterval loop (mirrors leaveAccrualSweeper — NO node-cron/BullMQ). It self-gates:
// it only acts on the FIRST day of a quarter (Jan/Apr/Jul/Oct 1) at >= 02:00 IST, so a daily-ish
// tick is a cheap no-op on every other day. Idempotent: the quarter is CLAIMED via
// INSERT ... ON CONFLICT DO NOTHING on state_min_wage_refresh_runs(quarter_start), so re-ticking
// during the 02:00 window refreshes exactly once.
//
// Cross-tenant by design (the master is platform-global, RLS-free) → adminPool. The "refresh" here
// re-affirms the active dataset and stamps the run; it is the INTEGRATION POINT where a live
// state-gazette feed would upsert revised wages. runMinWageRefresh is date-INJECTABLE (no new Date())
// so tests drive a quarter boundary directly, bypassing the clock gate.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Refresh the minimum-wage dataset for the quarter containing asOfDate ('YYYY-MM-DD').
// Returns 'refreshed' | 'already-ran' | 'skipped' | 'error'.
async function runMinWageRefresh({ asOfDate } = {}) {
  if (!asOfDate) throw new Error('runMinWageRefresh: asOfDate is required (date-injectable, no new Date())');
  const client = await adminPool.connect();
  try {
    // Safe no-op until the migration has run (mirrors leaveDefaults' to_regclass guard).
    const ready = (await client.query("SELECT to_regclass('anvatrix.state_min_wage_refresh_runs') AS t")).rows[0].t != null;
    if (!ready) { client.release(); return 'skipped'; }

    await client.query('BEGIN');
    // Claim the quarter FIRST — 0 rows back means another tick already refreshed it.
    const claim = await client.query(
      `INSERT INTO anvatrix.state_min_wage_refresh_runs (quarter_start)
       VALUES (date_trunc('quarter', $1::date)::date)
       ON CONFLICT (quarter_start) DO NOTHING
       RETURNING id`,
      [asOfDate]
    );
    if (claim.rows.length === 0) {
      await client.query('COMMIT');
      return 'already-ran';
    }

    // TODO(live-feed): this re-affirms the currently-in-force dataset and stamps the count. The live
    // state-gazette integration belongs HERE — UPSERT revised wages (close prior rows' effective_to,
    // insert the new ones). Until that lands, this job only claims/stamps the quarter; the seeded
    // baseline is unchanged (do NOT mistake a successful run for refreshed government data).
    const cnt = await client.query(
      `SELECT count(*)::int AS n FROM anvatrix.state_minimum_wages WHERE effective_to IS NULL`
    );
    await client.query(
      `UPDATE anvatrix.state_min_wage_refresh_runs
          SET rows_upserted = $2
        WHERE quarter_start = date_trunc('quarter', $1::date)::date`,
      [asOfDate, cnt.rows[0].n]
    );
    await client.query('COMMIT');
    logger.info({ asOfDate, activeRows: cnt.rows[0].n }, '[min-wage] quarterly refresh done');
    return 'refreshed';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[min-wage] runMinWageRefresh failed');
    return 'error';
  } finally {
    client.release();
  }
}

// One sweep: act only when the IST clock reads "first day of a quarter, >= 02:00".
async function tick() {
  if (running) return 0;
  running = true;
  try {
    const g = await adminPool.query(
      `SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS as_of,
              ((now() AT TIME ZONE 'Asia/Kolkata')::date
                 = date_trunc('quarter', now() AT TIME ZONE 'Asia/Kolkata')::date
               AND (now() AT TIME ZONE 'Asia/Kolkata')::time >= TIME '02:00') AS due`
    );
    if (!g.rows[0].due) return 0;
    const out = await runMinWageRefresh({ asOfDate: g.rows[0].as_of });
    return out === 'refreshed' ? 1 : 0;
  } finally {
    running = false;
  }
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.minWage.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[min-wage] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.minWage.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.minWage.sweepIntervalMs }, '[min-wage] sweeper started');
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

module.exports = { runMinWageRefresh, tick, start, stop };
