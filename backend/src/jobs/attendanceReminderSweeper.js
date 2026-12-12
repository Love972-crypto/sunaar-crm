// Attendance punch-reminder sweeper (apptask Day 55 · §7.14, §7.21.3).
//
// An in-process setInterval loop (mirrors slaSweeper.js / reminderSweeper.js — NO Redis/BullMQ;
// none exists in this codebase). Each tick fires two reminders, both in BRANCH-local time:
//   • punch_in  — N (config.leadMinutes) min BEFORE shift_start, to an active employee with a
//                 geolocated branch + a shift, who is NOT on a weekly-off day and has NO
//                 attendance_records row today (i.e. hasn't punched in).
//   • punch_out — M (config.graceMinutes) min AFTER shift_end (overnight-aware), to an employee
//                 with an OPEN row (punched in, not out), but NOT past maxOpenShiftHours (that's a
//                 forgotten-punch-out correction case, handled on Day 56, not a reminder).
//
// Fire-once dedup lives in anvatrix.attendance_reminders (the punch-IN target has no
// attendance row, so dedup can't live there). A reminder is CLAIMED via
//   INSERT ... ON CONFLICT (tenant,user,date,kind) DO NOTHING RETURNING
// so a 60s sweeper across a 15-min window pushes exactly ONCE (no spam) and two
// ticks/instances can't double-send.
//
// Cross-tenant by design → adminPool. tick({ tenantId }) lets a TEST scope to its own
// fixtures. FCM is POST-COMMIT (lock + connection released first); the durable channel is
// the committed notifications row, the push is a soft best-effort. Punch reminders are
// time-critical → they BYPASS quiet-hours but still honor an explicit mute.
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

const DEEP_LINK = 'anvatrix://attendance';

function messageFor(kind) {
  return kind === 'punch_in'
    ? {
        eventType: 'attendance.punch_in_reminder',
        title: 'Punch-in reminder',
        body: "Your shift starts soon. Don't forget to punch in at your branch.",
      }
    : {
        eventType: 'attendance.punch_out_reminder',
        title: 'Punch-out reminder',
        body: 'Your shift has ended. Remember to punch out.',
      };
}

// Build the kind-specific candidate query. Each excludes anyone who already has a reminder
// row today (rem.id IS NULL) so a claimed reminder is never re-selected. The optional
// tenantId is appended LAST (tests scope to their own fixtures).
function candidateQuery(kind, tenantId) {
  if (kind === 'punch_in') {
    const params = [config.attendanceReminders.leadMinutes];
    let tclause = '';
    if (tenantId) {
      params.push(tenantId);
      tclause = ` AND u.tenant_id = $${params.length}`;
    }
    const sql = `
      SELECT u.tenant_id, u.id AS user_id,
             (now() AT TIME ZONE b.timezone)::date AS reminder_date
        FROM anvatrix.users u
        JOIN anvatrix.shifts s   ON s.id = u.shift_id  AND s.tenant_id = u.tenant_id
        JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
        LEFT JOIN anvatrix.attendance_records ar
          ON ar.tenant_id = u.tenant_id AND ar.user_id = u.id
         AND ar.attendance_date = (now() AT TIME ZONE b.timezone)::date
        LEFT JOIN anvatrix.attendance_reminders rem
          ON rem.tenant_id = u.tenant_id AND rem.user_id = u.id AND rem.kind = 'punch_in'
         AND rem.reminder_date = (now() AT TIME ZONE b.timezone)::date
       WHERE u.is_active
         AND u.role <> 'super_admin'
         AND b.latitude IS NOT NULL AND b.longitude IS NOT NULL
         AND ar.id IS NULL
         AND rem.id IS NULL
         AND NOT (EXTRACT(DOW FROM (now() AT TIME ZONE b.timezone))::int
                  = ANY(COALESCE(s.weekly_off_days, ARRAY[]::int[])))
         -- Day 64: never nag an employee who is on approved leave, or whose branch (or the whole
         -- company) has a holiday today. leave_requests + holidays are migrated (Day 61).
         AND NOT EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                          WHERE lr.tenant_id = u.tenant_id AND lr.user_id = u.id AND lr.status = 'approved'
                            AND (now() AT TIME ZONE b.timezone)::date BETWEEN lr.from_date AND lr.to_date)
         AND NOT EXISTS (SELECT 1 FROM anvatrix.holidays h
                          WHERE h.tenant_id = u.tenant_id AND h.date = (now() AT TIME ZONE b.timezone)::date
                            AND (h.branch_id IS NULL OR h.branch_id = u.branch_id))
         AND (now() AT TIME ZONE b.timezone)::time >= (s.start_time - ($1 * interval '1 minute'))
         AND (now() AT TIME ZONE b.timezone)::time <  s.start_time${tclause}
       ORDER BY u.tenant_id, u.id
       LIMIT 1`;
    return { sql, params };
  }
  // punch_out — an OPEN row whose shift_end+grace has passed (overnight-aware), but not yet
  // the maxOpenShiftHours "forgotten punch-out" correction case. weekly-off does NOT apply
  // (they punched in → they're working → remind them to punch out).
  const params = [config.attendanceReminders.graceMinutes, config.attendanceReminders.maxOpenShiftHours];
  let tclause = '';
  if (tenantId) {
    params.push(tenantId);
    tclause = ` AND ar.tenant_id = $${params.length}`;
  }
  const sql = `
    SELECT ar.tenant_id, ar.user_id, ar.attendance_date AS reminder_date
      FROM anvatrix.attendance_records ar
      JOIN anvatrix.users u    ON u.id = ar.user_id   AND u.tenant_id = ar.tenant_id
      JOIN anvatrix.shifts s   ON s.id = u.shift_id    AND s.tenant_id = u.tenant_id
      JOIN anvatrix.branches b ON b.id = ar.branch_id  AND b.tenant_id = ar.tenant_id
      LEFT JOIN anvatrix.attendance_reminders rem
        ON rem.tenant_id = ar.tenant_id AND rem.user_id = ar.user_id AND rem.kind = 'punch_out'
       AND rem.reminder_date = ar.attendance_date
     WHERE ar.punch_in_at IS NOT NULL
       AND ar.punch_out_at IS NULL
       -- V2 Slice A: a row the stale sweeper already closed (missing_punch_out — punch_out_at
       -- stays NULL forever — or legacy absent) is DONE; never ping "remember to punch out"
       -- for a day that is already honestly closed and awaiting a correction instead.
       AND ar.status NOT IN ('absent','missing_punch_out')
       AND u.is_active
       AND u.role <> 'super_admin'
       AND rem.id IS NULL
       AND now() >= ( ((ar.attendance_date + s.end_time) AT TIME ZONE b.timezone)
                      + CASE WHEN s.end_time <= s.start_time THEN interval '1 day' ELSE interval '0 day' END
                      + ($1 * interval '1 minute') )
       AND now() < ar.punch_in_at + ($2 * interval '1 hour')${tclause}
     ORDER BY ar.tenant_id, ar.user_id
     LIMIT 1`;
  return { sql, params };
}

// Claim + notify exactly ONE candidate of `kind`. Returns 'handled' | 'empty' | 'error'.
async function processOne(kind, { tenantId } = {}) {
  const client = await adminPool.connect();
  let push = null;
  try {
    await client.query('BEGIN');
    const { sql, params } = candidateQuery(kind, tenantId);
    const cand = await client.query(sql, params);
    if (cand.rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    const row = cand.rows[0];

    // Claim: only the row that actually INSERTS gets the push (fire-once across ticks/instances).
    const claim = await client.query(
      `INSERT INTO anvatrix.attendance_reminders (tenant_id, user_id, reminder_date, kind)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (tenant_id, user_id, reminder_date, kind) DO NOTHING
       RETURNING id`,
      [row.tenant_id, row.user_id, row.reminder_date, kind]
    );
    if (claim.rows.length === 0) {
      // A concurrent tick/instance already claimed it — nothing to send. The candidate query
      // filters rem.id IS NULL, so this row won't be re-selected next iteration.
      await client.query('COMMIT');
      return 'handled';
    }

    const msg = messageFor(kind);
    await client.query(
      `INSERT INTO anvatrix.notifications
         (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, $3, $4, $5, $6, $7, 'HIGH')`,
      [row.tenant_id, row.user_id, msg.eventType, msg.title, msg.body, DEEP_LINK,
       { kind, reminder_date: row.reminder_date }]
    );
    await client.query('COMMIT');
    push = { tenantId: row.tenant_id, userId: row.user_id, ...msg };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, kind }, '[att-reminder] processOne failed');
    return 'error';
  } finally {
    client.release();
  }

  // ── post-commit, best-effort push (mute-respecting, quiet-hours-BYPASSING) ──
  if (push) {
    try {
      if (await pushAllowed(adminPool, push.tenantId, push.userId, push.eventType, { ignoreQuietHours: true })) {
        const tk = await adminPool.query(
          `SELECT fcm_token FROM anvatrix.device_tokens
            WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
          [push.tenantId, push.userId]
        );
        const tokens = tk.rows.map((x) => x.fcm_token);
        if (tokens.length > 0) {
          const result = await sendToTokens({
            tokens,
            title: push.title,
            body: push.body,
            data: { type: push.eventType, deep_link: DEEP_LINK },
          });
          if (result.dead && result.dead.length > 0) {
            await adminPool.query(
              `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
              [result.dead]
            );
          }
        }
      }
    } catch (e) {
      logger.warn({ err: e.message }, '[att-reminder] FCM send failed (soft)');
    }
  }
  return 'handled';
}

// One sweep: drain up to batchLimit of EACH kind. Continue past 'error', stop a kind on 'empty'.
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    for (const kind of ['punch_in', 'punch_out']) {
      for (let i = 0; i < config.attendanceReminders.batchLimit; i += 1) {
        // eslint-disable-next-line no-await-in-loop
        const outcome = await processOne(kind, opts);
        if (outcome === 'empty') break;
        if (outcome === 'handled') processed += 1;
        // 'error' → keep going so other rows still get processed this tick
      }
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.attendanceReminders.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[att-reminder] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.attendanceReminders.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.attendanceReminders.sweepIntervalMs }, '[att-reminder] sweeper started');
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

module.exports = { tick, processOne, start, stop };
