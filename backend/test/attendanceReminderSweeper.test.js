// ============================================================================
// Day-55 attendance punch-reminder sweeper (apptask Day 55 · §7.14, §7.21.3).
// ============================================================================
// Runs against LIVE Neon, safe by construction: only `zz19test-` rows (disjoint
// prefix), FK-safe teardown, every tick() tenant-scoped. NO device_tokens are ever
// registered → sendToTokens() gets [] and firebase.init() is never called (no real
// push). Deterministic: the shift window is FORCED by setting start_time/end_time
// relative to now() (NOT a wall-clock sleep). SELF-SKIPS until the attendance_reminders
// table exists (so `npm test` stays green before the Day-55 migration runs).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const sweeper = require('../src/jobs/attendanceReminderSweeper');
const staleSweeper = require('../src/jobs/staleAttendanceSweeper');

const PREFIX = 'zz19test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const TZ = 'Asia/Kolkata';
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'attendance_reminders not migrated yet — run: npm run migrate:rls';

let ready = false;
let seq = 0;
const ids = { tenant: null };

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.attendance_reminders WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.attendance_records WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.shifts WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkBranch({ geo = true } = {}) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude, timezone)
     VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
    [ids.tenant, `${SLUG}-br${seq}`, `ZZ19${seq}`, geo ? 12.97 : null, geo ? 77.59 : null, TZ]
  )).rows[0].id;
}

// start_time/end_time forced relative to NOW in the branch tz (minute offsets).
async function mkShift(startOffMin, endOffMin, { weeklyOffToday = false } = {}) {
  seq += 1;
  const off = weeklyOffToday
    ? `ARRAY[EXTRACT(DOW FROM now() AT TIME ZONE $3)::int]`
    : `'{}'::int[]`;
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days)
     VALUES ($1, $2,
       ((now() AT TIME ZONE $3) + ($4 || ' minutes')::interval)::time,
       ((now() AT TIME ZONE $3) + ($5 || ' minutes')::interval)::time,
       ${off})
     RETURNING id`,
    [ids.tenant, `${SLUG}-sh${seq}`, TZ, startOffMin, endOffMin]
  )).rows[0].id;
}

async function mkUser(branchId, shiftId, { active = true } = {}) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, role, name, mobile, email, password_hash, branch_id, shift_id, is_active)
     VALUES ($1, 'user', $2, $3, $4, $5, $6, $7, $8) RETURNING id`,
    [ids.tenant, `${SLUG}-u${seq}`, `9400${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz19test.invalid`, FAKE_HASH, branchId, shiftId, active]
  )).rows[0].id;
}

// attendance_date defaults to branch-local "today". Pass anchorDateToShiftId to date the row off
// that shift's STORED end_time instead — the most-recent past occurrence of its wall-clock end,
// with the sweeper's own overnight (+1 day) rule pre-applied. The sweeper reconstructs shift_end
// as (attendance_date + end_time); the naive (now)::date lands on the WRONG day when the intended
// "ended N min ago" end crossed IST midnight, so anchoring keeps shift_end "N min ago" at ANY run time.
async function seedOpenPunch(userId, branchId, hoursAgo, { anchorDateToShiftId = null } = {}) {
  const attDate = anchorDateToShiftId
    ? `(SELECT (CASE WHEN s.end_time <= (now() AT TIME ZONE $4)::time
                     THEN (now() AT TIME ZONE $4)::date
                     ELSE (now() AT TIME ZONE $4)::date - 1 END)
               - (CASE WHEN s.end_time <= s.start_time THEN 1 ELSE 0 END)
          FROM anvatrix.shifts s WHERE s.id = $6)`
    : `(now() AT TIME ZONE $4)::date`;
  const params = [ids.tenant, userId, branchId, TZ, hoursAgo];
  if (anchorDateToShiftId) params.push(anchorDateToShiftId);
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, attendance_date, punch_in_at, status)
     VALUES ($1, $2, $3, ${attDate}, now() - ($5 || ' hours')::interval, 'present')`,
    params
  );
}

// A shift whose END is `endAgoMin` min before NOW (branch tz), pinned NON-overnight via a fixed
// 00:00 start so the sweeper's overnight (+1 day) branch can NEVER fire. Unlike mkShift (which
// derives both times from now()::time and so wraps past midnight at some hours — mis-flagging the
// shift as overnight → shift_end pushed into the future → the punch-out reminder never fires),
// this is dated by seedOpenPunch({ anchorDateToShiftId }) off the stored end → shift_end is
// "endAgoMin ago" at ANY run time.
async function mkShiftEndedMinAgo(endAgoMin) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days)
     VALUES ($1, $2, '00:00:00',
       ((now() AT TIME ZONE $3) - ($4 || ' minutes')::interval)::time,
       '{}'::int[])
     RETURNING id`,
    [ids.tenant, `${SLUG}-sh${seq}`, TZ, endAgoMin]
  )).rows[0].id;
}

const remCount = async (userId, kind) => (await adminPool.query(
  `SELECT count(*)::int n FROM anvatrix.attendance_reminders WHERE user_id = $1 AND kind = $2`,
  [userId, kind]
)).rows[0].n;

const notifCount = async (userId, eventType) => (await adminPool.query(
  `SELECT count(*)::int n FROM anvatrix.notifications WHERE user_id = $1 AND event_type = $2`,
  [userId, eventType]
)).rows[0].n;

before(async () => {
  ready = (await adminPool.query(`SELECT to_regclass('anvatrix.attendance_reminders') AS t`)).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG, 'ZZ19 Reminders', `${SLUG}@zz19test.invalid`]
  )).rows[0].id;
});

after(async () => {
  try { if (ready) await sweep(); } finally { await adminPool.end(); }
});

describe('Day55 — attendance reminder sweeper', () => {
  it('punch-in: an employee who hasn\'t punched in (shift starts soon) gets ONE reminder; a 2nd tick dedups', async (t) => {
    if (!ready) return t.skip(SKIP);
    const branch = await mkBranch();
    const shift = await mkShift(8, 488); // starts in 8 min (inside the 15-min lead window)
    const u = await mkUser(branch, shift);

    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await remCount(u, 'punch_in'), 1, 'one reminder row claimed');
    assert.equal(await notifCount(u, 'attendance.punch_in_reminder'), 1, 'one in-app notification');

    await sweeper.tick({ tenantId: ids.tenant }); // dedup
    assert.equal(await remCount(u, 'punch_in'), 1, 'second tick must not re-claim');
    assert.equal(await notifCount(u, 'attendance.punch_in_reminder'), 1, 'second tick must not re-notify');
  });

  it('punch-in: a weekly-off day is suppressed', async (t) => {
    if (!ready) return t.skip(SKIP);
    const branch = await mkBranch();
    const shift = await mkShift(8, 488, { weeklyOffToday: true });
    const u = await mkUser(branch, shift);
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await remCount(u, 'punch_in'), 0, 'no reminder on a weekly-off day');
  });

  it('punch-in: a user with NO shift, and a non-geolocated branch, are excluded', async (t) => {
    if (!ready) return t.skip(SKIP);
    const geoBranch = await mkBranch();
    const noShift = await mkUser(geoBranch, null); // no shift
    const nonGeo = await mkBranch({ geo: false });
    const shift = await mkShift(8, 488);
    const noGeoUser = await mkUser(nonGeo, shift);
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await remCount(noShift, 'punch_in'), 0, 'no shift → no reminder');
    assert.equal(await remCount(noGeoUser, 'punch_in'), 0, 'non-geolocated branch → no reminder');
  });

  it('punch-out: an OPEN row past shift_end + grace gets a punch-out reminder', async (t) => {
    if (!ready) return t.skip(SKIP);
    const branch = await mkBranch();
    const shift = await mkShiftEndedMinAgo(120); // ended ~2h ago (> 30-min grace), pinned non-overnight
    const u = await mkUser(branch, shift);
    // Date the open row off the shift's stored end so "past shift_end + grace" holds at ANY run
    // time. punch_in 9h ago, never out (< 18h cap). start_time 00:00 + a today-dated row keep this
    // user out of the punch-IN candidate set, so the punch_in==0 assertion still means "already in".
    await seedOpenPunch(u, branch, 9, { anchorDateToShiftId: shift });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await remCount(u, 'punch_out'), 1, 'one punch-out reminder');
    assert.equal(await notifCount(u, 'attendance.punch_out_reminder'), 1, 'one in-app notification');
    assert.equal(await remCount(u, 'punch_in'), 0, 'already punched in → no punch-in reminder');
  });
});

// v1.1-D5 (updated for V2 Slice A) — forgot-to-punch-out auto-close. The rule is the DATE
// ROLLOVER (autoCloseAtSql: day shift → next branch-local midnight), not a punch-in+18h window,
// and the honest close is status='missing_punch_out' with NO fabricated out-time. A row still
// inside its live window is an ongoing shift and must be left alone.
describe('v1.1-D5 — stale open-punch auto-close', () => {
  const recOf = async (userId) => (await adminPool.query(
    `SELECT status, worked_minutes, punch_out_at FROM anvatrix.attendance_records
       WHERE user_id = $1 ORDER BY punch_in_at DESC LIMIT 1`, [userId])).rows[0];

  it('an OPEN row past its date rollover → missing_punch_out, 0 worked, out-time stays NULL', async (t) => {
    if (!ready) return t.skip(SKIP);
    const branch = await mkBranch();
    const u = await mkUser(branch, await mkShift(-540, -60));
    await seedOpenPunch(u, branch, 30); // punched in 30h ago, never out — forgotten
    // Date the row YESTERDAY so it is past its branch-local midnight (the V2 close instant).
    await adminPool.query(
      `UPDATE anvatrix.attendance_records
          SET attendance_date = (now() AT TIME ZONE $3)::date - 1
        WHERE tenant_id = $1 AND user_id = $2`,
      [ids.tenant, u, TZ]
    );
    const closed = await staleSweeper.tick({ tenantId: ids.tenant });
    assert.ok(closed >= 1, 'the stale row was closed');
    const r = await recOf(u);
    assert.equal(r.status, 'missing_punch_out', 'honest close — never a fake absent/out-time');
    assert.equal(r.worked_minutes, 0, 'worked_minutes → 0 (no hours credited)');
    assert.equal(r.punch_out_at, null, 'punch_out_at stays NULL — never fabricate an out-time');
  });

  it('an OPEN row within 18h is left untouched (still a live shift)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const branch = await mkBranch();
    const u = await mkUser(branch, await mkShift(-120, 360));
    await seedOpenPunch(u, branch, 5); // 5h ago — legit ongoing / overnight shift
    await staleSweeper.tick({ tenantId: ids.tenant });
    const r = await recOf(u);
    assert.equal(r.status, 'present', 'a recent open row is NOT auto-closed');
    assert.equal(r.punch_out_at, null, 'still open so they can punch out');
  });
});
