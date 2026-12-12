// Monthly leave-accrual sweeper (Sprint 13, Day 61 · §7.16.3).
//
// An in-process setInterval loop (mirrors attendanceReminderSweeper.js — NO node-cron/BullMQ,
// none exists). On the 1st of each month at >= 02:00 in the tenant's ANCHOR-BRANCH local time,
// it credits each effective monthly assignment's DIRECT entitlement_amount (4 means 4 days,
// never annual quota / 12). Mid-month joiners/assignments are pro-rated by active calendar days.
// The legacy employee × type path exists only until the assignment migration runs.
//
// Cross-tenant by design → adminPool (which BYPASSES RLS) → EVERY statement carries an explicit
// tenant_id. Idempotent: the run is CLAIMED via INSERT ... ON CONFLICT DO NOTHING RETURNING on
// leave_accrual_runs(tenant_id, fy_start_date, accrual_month) as the FIRST statement in the same
// txn that writes the balances — so a sweeper ticking many times during the 02:00 window credits
// exactly once. No 'running' status (a crash can't strand the month).
//
// Timezone: there is NO tenants.timezone column — the only TZ anchor is branches.timezone, so
// the gate reads the tenant's HQ (or oldest) branch. FY anchor comes from the shared
// services/dateUtils.getLeaveFyStart (April default, tenants.settings-overridable) so the
// accrual and the Day-62 endpoint never split-brain the balance UNIQUE key.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const { getLeaveFyStart } = require('../services/dateUtils');
const { lockAccrualMonth, postMonthlyCredits } = require('../services/leaveMonthlyCredits');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// migrate-leave-policy.sql gate (cached once-true): is_active + the earned divisor columns
// arrive together. Pre-migration the sweeper credits exactly as before (no is_active filter,
// no earned pass) — the app always deploys BEFORE the owner runs the migration.
let policyColsReady = false;
async function leavePolicyReady() {
  if (policyColsReady) return true;
  const { rows } = await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types'
        AND column_name='accrual_every_n_present_days'`
  );
  policyColsReady = rows.length > 0;
  return policyColsReady;
}

let assignmentTableReady = false;
async function leaveAssignmentsReady() {
  if (assignmentTableReady) return true;
  const { rows } = await adminPool.query(
    `SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS assignments,
            to_regclass('anvatrix.leave_assignment_monthly_credits') IS NOT NULL AS credits`
  );
  if (rows[0]?.assignments === true && rows[0]?.credits !== true) {
    throw new Error('leave_monthly_credit_ledger_not_migrated');
  }
  assignmentTableReady = rows[0]?.assignments === true && rows[0]?.credits === true;
  return assignmentTableReady;
}

// Earned-mode settlement ('per_present_days' — Leave Policy 2026-07-03), run inside runAccrual's
// claimed transaction so monthly + earned commit atomically, exactly once per (tenant, month).
//
// STATELESS RECOMPUTE with a one-way ratchet — no progress ledger:
//   target = FLOOR(cumulative day-credits since FY start / N); the row's accrued is SET to the
//   target, but only ever upward (the ON CONFLICT WHERE clause). Because the cumulative count is
//   re-derived from attendance_records every run:
//     • the FLOOR remainder carries into next month for free (26 present @ N=20 → 1 credited,
//       the 6 roll forward inside the cumulative count);
//     • a backdated correction that ADDS a present day self-heals at the next month-end
//       (higher cumulative → higher target → delta credited);
//     • a correction that REMOVES one never claws back — credits already granted (and possibly
//       spent) are never revoked, matching monthly accrual's own never-revoke behaviour.
//   Day-credit weights = the Attendance-V2 table (present/late/late_fined 1, half_day 0.5;
//   leave/holiday/weekly_off/absent/missing_punch_out 0). When Slice B materialises
//   classifyAttendance's day_credit, ONLY this CASE changes.
//   Counting window is fy_start ≤ date < asOfDate: on the 1st it settles exactly the finished
//   months, never today's partial punches.
const LEGACY_EARNED_ACCRUAL_SQL = `
  WITH day_credits AS (
    SELECT ar.user_id,
           SUM(CASE WHEN ar.status IN ('present','late','late_fined') THEN 1
                    WHEN ar.status = 'half_day' THEN 0.5
                    ELSE 0 END)::numeric AS credits
      FROM anvatrix.attendance_records ar
     WHERE ar.tenant_id = $1
       AND ar.attendance_date >= $2::date
       AND ar.attendance_date < $3::date
     GROUP BY ar.user_id
  ),
  earned_types AS (
    SELECT id, accrual_every_n_present_days AS n
      FROM anvatrix.leave_types
     WHERE tenant_id = $1 AND accrual_pattern = 'per_present_days'
       AND is_active AND accrual_every_n_present_days > 0
  ),
  targets AS (
    SELECT u.id AS user_id, et.id AS leave_type_id,
           FLOOR(COALESCE(dc.credits, 0) / et.n)::numeric AS target
      FROM anvatrix.users u
      CROSS JOIN earned_types et
      LEFT JOIN day_credits dc ON dc.user_id = u.id
     WHERE u.tenant_id = $1
       AND u.is_active = TRUE
       AND u.role <> 'super_admin'
       AND (u.date_of_leaving IS NULL OR u.date_of_leaving >= $3::date)
  )
  INSERT INTO anvatrix.leave_balances (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
  SELECT $1, t.user_id, t.leave_type_id, $2::date, t.target
    FROM targets t
   WHERE t.target > 0
  ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
  DO UPDATE SET accrued = EXCLUDED.accrued, updated_at = now()
   WHERE anvatrix.leave_balances.accrued < EXCLUDED.accrued`;

const ASSIGNED_EARNED_ACCRUAL_SQL = `
  WITH earned_assignments AS (
    SELECT ela.user_id, ela.leave_type_id,
           ela.accrual_every_n_present_days AS n,
           GREATEST(ela.effective_from, $2::date) AS earned_from,
           LEAST(COALESCE(ela.effective_to, $3::date - 1), $3::date - 1) AS earned_to
      FROM anvatrix.employee_leave_assignments ela
      JOIN anvatrix.users u
        ON u.id=ela.user_id AND u.tenant_id=ela.tenant_id
      JOIN anvatrix.leave_types lt
        ON lt.id=ela.leave_type_id AND lt.tenant_id=ela.tenant_id
     WHERE ela.tenant_id=$1
       AND ela.cancelled_at IS NULL
       AND ela.accrual_pattern='per_present_days'
       AND ela.accrual_every_n_present_days > 0
       AND ela.effective_from < $3::date
       AND (ela.effective_to IS NULL OR ela.effective_to >= $2::date)
       AND u.is_active=TRUE AND u.role <> 'super_admin'
       AND (u.date_of_leaving IS NULL OR u.date_of_leaving >= $3::date)
       AND lt.is_active=TRUE
  ),
  assignment_targets AS (
    SELECT ea.user_id, ea.leave_type_id,
           FLOOR(COALESCE(SUM(CASE
             WHEN ar.status IN ('present','late','late_fined') THEN 1
             WHEN ar.status='half_day' THEN 0.5 ELSE 0 END), 0) / ea.n)::numeric AS target
      FROM earned_assignments ea
      LEFT JOIN anvatrix.attendance_records ar
        ON ar.tenant_id=$1 AND ar.user_id=ea.user_id
       AND ar.attendance_date BETWEEN ea.earned_from AND ea.earned_to
     WHERE ea.earned_to >= ea.earned_from
     GROUP BY ea.user_id, ea.leave_type_id, ea.n
  ),
  targets AS (
    SELECT user_id, leave_type_id, SUM(target)::numeric AS target
      FROM assignment_targets GROUP BY user_id, leave_type_id
  )
  INSERT INTO anvatrix.leave_balances (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
  SELECT $1, t.user_id, t.leave_type_id, $2::date, t.target
    FROM targets t WHERE t.target > 0
  ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
  DO UPDATE SET accrued=EXCLUDED.accrued, updated_at=now()
   WHERE anvatrix.leave_balances.accrued < EXCLUDED.accrued`;

// Credit one tenant's monthly accrual for the month containing asOfDate ('YYYY-MM-DD', the
// tenant's anchor-branch local date). Date-INJECTABLE (no new Date()) so tests drive the 1st
// directly, bypassing tick()'s clock gate. Returns 'credited' | 'already-ran' | 'error'.
async function runAccrual({ tenantId, asOfDate, settings } = {}) {
  let tset = settings;
  if (tset === undefined) {
    const r = await adminPool.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId]);
    tset = r.rows[0] ? r.rows[0].settings : {};
  }
  const fyStart = getLeaveFyStart(asOfDate, tset || {});
  const accrualMonth = `${asOfDate.slice(0, 7)}-01`; // first-of-month
  const assignmentsReady = await leaveAssignmentsReady();
  const policyReady = await leavePolicyReady(); // pre-migration → legacy behaviour

  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    // Shared with assignment creation/catch-up: neither transaction can miss
    // the other's uncommitted assignment/run row.
    await lockAccrualMonth(client, tenantId, accrualMonth);
    // Claim the run FIRST — 0 rows back means another tick already credited this month.
    const claim = await client.query(
      `INSERT INTO anvatrix.leave_accrual_runs (tenant_id, fy_start_date, accrual_month)
       VALUES ($1, $2, $3)
       ON CONFLICT (tenant_id, fy_start_date, accrual_month) DO NOTHING
       RETURNING id`,
      [tenantId, fyStart, accrualMonth]
    );
    if (claim.rows.length === 0) {
      await client.query('COMMIT');
      return 'already-ran';
    }

    // Post-migration: credit only effective MONTHLY assignments and use their direct amount;
    // assignment/join/leave dates determine the first/last-month pro-rata. Pre-migration keeps
    // the legacy employee × type annual-quota path. NEVER name generated `closing`.
    const res = assignmentsReady
      ? { rowCount: (await postMonthlyCredits({
        db: client,
        tenantId,
        runId: claim.rows[0].id,
        fyStart,
        accrualMonth,
        source: 'sweeper',
      })).balanceRows }
      : await client.query(
        `INSERT INTO anvatrix.leave_balances
           (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
         SELECT $1, u.id, lt.id, $2::date,
                ROUND((lt.default_annual_quota / 12.0) *
                  CASE
                    WHEN u.date_of_joining IS NOT NULL
                     AND date_trunc('month',u.date_of_joining)::date=$3::date
                    THEN ((date_part('day', ($3::date + interval '1 month - 1 day'))
                           - date_part('day',u.date_of_joining) + 1)
                          / date_part('day', ($3::date + interval '1 month - 1 day')))::numeric
                    ELSE 1
                  END, 2)
           FROM anvatrix.users u CROSS JOIN anvatrix.leave_types lt
          WHERE u.tenant_id=$1 AND lt.tenant_id=$1
            AND u.is_active=TRUE AND u.role <> 'super_admin'
            AND (u.date_of_leaving IS NULL OR u.date_of_leaving >= $3::date)
            AND (u.date_of_joining IS NULL
                 OR date_trunc('month',u.date_of_joining)::date <= $3::date)
            AND lt.accrual_pattern='monthly'${policyReady ? ' AND lt.is_active' : ''}
         ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
         DO UPDATE SET accrued=anvatrix.leave_balances.accrued + EXCLUDED.accrued,
                       updated_at=now()`,
        [tenantId, fyStart, accrualMonth]
      );

    // Earned-mode settlement (per_present_days) — same claim, same txn. See EARNED_ACCRUAL_SQL.
    let earnedRows = 0;
    let carriedRows = 0;
    if (policyReady) {
      const earnedSql = assignmentsReady
        ? ASSIGNED_EARNED_ACCRUAL_SQL : LEGACY_EARNED_ACCRUAL_SQL;
      const er = await client.query(earnedSql, [tenantId, fyStart, asOfDate]);
      earnedRows = er.rowCount;
      // FY-ROLLOVER CLOSEOUT: on the cycle-start month (e.g. Apr 1), fyStart above equals
      // asOfDate → the window [fyStart, asOfDate) is EMPTY, and the OUTGOING FY's final month
      // (March) would otherwise never settle — its present days would silently earn nothing,
      // every year. So when the previous month belongs to a DIFFERENT (the outgoing) FY, run
      // one extra pass anchored there: window [prevFyStart, asOfDate) covers the full old FY
      // incl. its last month, and $2 doubles as the fy_start_date written — the old FY's
      // balance row. The ratchet makes re-running over already-settled months a no-op.
      const [yy, mm] = asOfDate.split('-').map(Number);
      const prevMonthFirst = `${mm === 1 ? yy - 1 : yy}-${String(mm === 1 ? 12 : mm - 1).padStart(2, '0')}-01`;
      const prevFyStart = getLeaveFyStart(prevMonthFirst, tset || {});
      if (prevFyStart !== fyStart) {
        const closeout = await client.query(earnedSql, [tenantId, prevFyStart, asOfDate]);
        earnedRows += closeout.rowCount;
        // FY CARRY-FORWARD (owner: "company khud decide karegi kitni carry hogi").
        // On the cycle-start month, carry each PAID leave type's OUTGOING-FY closing
        // into the NEW FY's opening, capped at the company-set carry_forward_max
        // (NULL / 0 cap = lapse; anything above the cap is dropped). Runs AFTER the
        // earned closeout so prev_closing is final; inside the same claimed txn so it
        // fires EXACTLY once per FY; `opening = EXCLUDED.opening` is an absolute set,
        // so a re-run is a clean no-op. `closing` is GENERATED — never written.
        const cf = await client.query(
          `WITH prev AS (
             SELECT lb.user_id, lb.leave_type_id,
                    GREATEST(lb.opening + lb.accrued - lb.used - lb.encashed - lb.forfeited, 0) AS prev_closing,
                    lt.carry_forward_max AS cap
               FROM anvatrix.leave_balances lb
               JOIN anvatrix.leave_types lt
                 ON lt.id = lb.leave_type_id AND lt.tenant_id = lb.tenant_id
               JOIN anvatrix.users u
                 ON u.id = lb.user_id AND u.tenant_id = lb.tenant_id
              WHERE lb.tenant_id = $1 AND lb.fy_start_date = $2::date
                AND lt.is_active AND COALESCE(lt.is_paid, TRUE)
                AND u.is_active = TRUE AND u.role <> 'super_admin'
                AND (u.date_of_leaving IS NULL OR u.date_of_leaving >= $3::date)
           )
           INSERT INTO anvatrix.leave_balances
             (tenant_id, user_id, leave_type_id, fy_start_date, opening)
           SELECT $1, user_id, leave_type_id, $4::date, LEAST(prev_closing, cap)
             FROM prev
            WHERE cap IS NOT NULL AND cap > 0 AND prev_closing > 0
           ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
           DO UPDATE SET opening = EXCLUDED.opening, updated_at = now()`,
          [tenantId, prevFyStart, asOfDate, fyStart]
        );
        carriedRows = cf.rowCount;
      }
    }

    await client.query('COMMIT');
    logger.info(
      { tenantId, accrualMonth, fyStart, credited: res.rowCount, earned: earnedRows, carried: carriedRows },
      '[leave-accrual] credited'
    );
    return 'credited';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, tenantId }, '[leave-accrual] runAccrual failed');
    return 'error';
  } finally {
    client.release();
  }
}

// One sweep: find every tenant whose ANCHOR-branch local clock is "1st of the month, >= 02:00"
// and run its accrual. The optional tenantId lets a test scope to its own fixture.
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    const params = [];
    let tclause = '';
    if (tenantId) {
      params.push(tenantId);
      tclause = ` AND t.id = $${params.length}`;
    }
    const due = await adminPool.query(
      `SELECT t.id AS tenant_id, t.settings,
              to_char((now() AT TIME ZONE b.timezone)::date, 'YYYY-MM-DD') AS as_of_date
         FROM anvatrix.tenants t
         JOIN LATERAL (
           SELECT timezone FROM anvatrix.branches
            WHERE tenant_id = t.id AND timezone IS NOT NULL
            ORDER BY (code = 'HQ') DESC, created_at ASC
            LIMIT 1
         ) b ON true
        WHERE (now() AT TIME ZONE b.timezone)::date
              = date_trunc('month', now() AT TIME ZONE b.timezone)::date
          AND (now() AT TIME ZONE b.timezone)::time >= TIME '02:00'${tclause}`,
      params
    );
    for (const row of due.rows) {
      // eslint-disable-next-line no-await-in-loop
      const out = await runAccrual({
        tenantId: row.tenant_id,
        asOfDate: row.as_of_date,
        settings: row.settings || {},
      });
      if (out === 'credited') processed += 1;
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.leaveAccrual.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[leave-accrual] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.leaveAccrual.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.leaveAccrual.sweepIntervalMs }, '[leave-accrual] sweeper started');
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

module.exports = { runAccrual, tick, start, stop };
