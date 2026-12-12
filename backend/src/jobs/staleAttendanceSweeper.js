// Date-rollover missing-punch-out sweeper — forgot-to-punch-out → HONEST missing_punch_out (no fake out).
//
// A punched-in employee who never punches out leaves an OPEN attendance row (punch_in set, punch_out
// NULL). At the DATE CHANGE (Vipin) — the branch-local midnight that FOLLOWS the shift-end day — this
// in-process sweep closes the row HONESTLY: it NEVER fabricates an out-time. punch_out_at STAYS NULL,
// status becomes 'missing_punch_out', worked/overtime = 0 (a forgotten punch-out is not a trusted day),
// and is_auto_closed=TRUE + auto_close_reason='forgot_punch_out' flag it for admin/correction review.
// GLOBAL detection — every forgotten row is caught regardless of the (now-deprecated) per-user
// auto_punch_out toggle, because missing_punch_out is honest + unpaid, never punitive. OVERNIGHT-AWARE:
// end<=start ⇒ the shift ends the next day, so the row lives ONE extra day → an overnight shift is NEVER
// closed mid-shift; a null shift = same-day (closes at the next midnight). With break tracking: any
// dangling OPEN break is closed. After this:
//   • GET /today + the punch flow stop surfacing the row at midnight (the SAME AUTO_CLOSE_AT rule), so a
//     NEW day falls through to a fresh punch-in,
//   • the month record reads the day as 'missing_punch_out' (unpaid until corrected — payroll treats it
//     like absent for pay), the Register shows 'MP' with a blank ('-') punch-out,
//   • if they actually worked, the CORRECTION flow lets them file the real punch-out time.
//
// Cross-tenant by design → adminPool (the platform_all_* RLS policies are USING(true) WITH CHECK(true)).
// IDEMPOTENT: status NOT IN ('absent','missing_punch_out') means an already-closed row is never re-touched.
// Mirrors the other sweepers' lifecycle (setInterval + in-process overlap guard + unref + awaitable stop).
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const { autoCloseAtSql } = require('../services/attendance'); // shared auto-close rule (day midnight / overnight end+grace)

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)
let flagCols = null; // pre-migration gate cache: true once is_auto_closed exists (never re-probed)
let gateLogged = false; // log the waiting state ONCE, not every tick

// One sweep: auto-punch-out every open row that has passed its date-rollover midnight. Returns the
// closed count. Uses the SAME AUTO_CLOSE_AT rule as routes/attendance.js (latestOpenRow + GET /today),
// so the three agree EXACTLY on when an open row stops being "live" — no off-by-one where /today hides
// a row the sweeper hasn't closed (or vice-versa).
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  try {
    // Production runs GLOBAL (a system op on the RLS-bypassing adminPool). A TEST passes { tenantId }
    // to scope the write to its own fixtures.
    // Pre-migration deploy gate (plan §3.2): the UPDATE below writes is_auto_closed/auto_close_reason
    // + the widened 'missing_punch_out' status — all shipped by migrate-attendance-autoclose.sql,
    // which the OWNER runs by hand AFTER this code deploys. Without this gate every tick in that
    // window 42703s into the catch and NOTHING closes stale rows. Probe once (cached true forever).
    if (flagCols !== true) {
      flagCols = (await adminPool.query(
        `SELECT EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = 'anvatrix' AND table_name = 'attendance_records'
                           AND column_name = 'is_auto_closed') AS e`
      )).rows[0].e === true;
      if (!flagCols) {
        if (!gateLogged) {
          gateLogged = true;
          logger.warn('[stale-attendance] migrate-attendance-autoclose.sql not applied yet — sweep skipped until it runs');
        }
        return 0;
      }
    }
    const params = [];
    let tclause = '';
    if (tenantId) {
      params.push(tenantId);
      tclause = ` AND ar.tenant_id = $${params.length}`;
    }
    // The `due` CTE computes each open row's auto-close instant via the SHARED autoCloseAtSql rule
    // (DAY shift → the branch-local date-change midnight; OVERNIGHT shift → its real next-day end + a
    // grace, so a night shift is never closed mid-shift nor blocks the next night's punch-in). The
    // UPDATE acts only on rows now PAST that instant. HONEST close: punch_out_at STAYS NULL (never a
    // fabricated out-time), status='missing_punch_out', worked/overtime zeroed, is_auto_closed + the
    // reason flag set, and any live break cleared. The idempotency guard excludes rows already closed
    // (absent OR missing_punch_out). The flag columns ship in migrate-attendance-autoclose.sql.
    const swept = await adminPool.query(
      `WITH due AS (
         SELECT ar.id,
                ${autoCloseAtSql('ar.attendance_date', 's.end_time', 's.start_time', 'b.timezone')} AS close_at
           FROM anvatrix.attendance_records ar
           JOIN anvatrix.branches b ON b.id = ar.branch_id
           LEFT JOIN anvatrix.shifts s ON s.id = ar.shift_id
          WHERE ar.punch_in_at IS NOT NULL
            AND ar.punch_out_at IS NULL
            AND ar.status NOT IN ('absent','missing_punch_out')
            -- Human-attested rows are never clobbered. KNOWN EDGE (accepted): an in-only admin
            -- edit made in the PRE-MIGRATION window carries status 'present' + is_corrected and
            -- is therefore never swept to MP — a rare, admin-visible stray that a second edit
            -- (adding the real out-time) fixes; post-migration edits write MP directly.
            AND ar.is_corrected IS NOT TRUE${tclause}
       )
       UPDATE anvatrix.attendance_records ar
          SET status = 'missing_punch_out', worked_minutes = 0, overtime_minutes = 0,
              is_auto_closed = TRUE, auto_close_reason = 'forgot_punch_out',
              current_break_started_at = NULL, updated_at = now()
         FROM due
        WHERE ar.id = due.id AND now() >= due.close_at
          -- Re-assert the openness guard on the LOCKED row, not just the due-CTE
          -- snapshot: if end-day committed a real punch-out in the straddle window
          -- around the auto-close instant, EvalPlanQual re-checks these against the
          -- new tuple and DROPS the row -- never clobbering a worked day back to MP.
          AND ar.punch_out_at IS NULL
          AND ar.status NOT IN ('absent','missing_punch_out')
          AND ar.is_corrected IS NOT TRUE
        RETURNING ar.id`,
      params
    );
    const { rowCount } = swept;
    if (rowCount > 0) {
      // HRMS break tracking — close any dangling OPEN break at its own started_at with DURATION 0
      // (plan §3.2, money rule): NEVER fold the forgot-punch-out gap into the break (a 6-hour "break"
      // would make a later correction UNDERPAY: applyCorrection subtracts break minutes), and never
      // stamp sweep-time (that's a fabricated timestamp). The header's break_minutes_actual is
      // PRESERVED as-is (completed real breaks must survive so the corrected day pays right) and
      // current_break_started_at was already cleared in the UPDATE above.
      // GUARDED by to_regclass so before the owner runs migrate-attendance-breaks.sql this is a clean
      // no-op, never a crash on the timer.
      const hasBreaks = (await adminPool.query(
        "SELECT to_regclass('anvatrix.attendance_breaks') IS NOT NULL AS e"
      )).rows[0].e;
      if (hasBreaks) {
        const recIds = swept.rows.map((r) => r.id);
        await adminPool.query(
          `UPDATE anvatrix.attendance_breaks
              SET ended_at = started_at, duration_minutes = 0, updated_at = now()
            WHERE ended_at IS NULL AND attendance_record_id = ANY($1::bigint[])`,
          [recIds]
        );
      }
      logger.info({ closed: rowCount }, '[stale-attendance] closed forgotten rows as missing_punch_out (no fake out-time)');
    }
    return rowCount;
  } catch (e) {
    logger.error({ err: e.message }, '[stale-attendance] tick failed');
    return 0;
  } finally {
    running = false;
  }
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.staleAttendance.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[stale-attendance] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.staleAttendance.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.staleAttendance.sweepIntervalMs }, '[stale-attendance] sweeper started');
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
