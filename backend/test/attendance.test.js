// ============================================================================
// Day 52 — POST /v1/attendance/punch-in + /punch-out (real logic over HTTP).
// SELF-SKIPS until `npm run migrate:rls` (attendance_records must exist). Prefix zz18test-.
// Status/worked/overtime are made DETERMINISTIC by deriving shift times in SQL from
// (now() AT TIME ZONE tz) — midnight-safe via the handler's overnight anchor — and by
// injecting punch_in_at via adminPool before punch-out (never relying on wall-clock drift).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const staleSweeper = require('../src/jobs/staleAttendanceSweeper');
const payrollRuns = require('../src/routes/payrollRuns'); // exposes rederiveOvertime as a test seam

const PREFIX = 'zz18test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const GEO = { lat: 12.9716, lng: 77.5946 }; // a branch point; punching here = distance ~0

const ids = { tenant: null };
let server, BASE, ready = false, skipReason = 'attendance setup not ready';
let mobileSeq = 9180000000;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const tbl of [
    'notifications',
    'notification_preferences',
    'device_tokens',
    'attendance_corrections',
    'attendance_reminders',
    'attendance_records',
    'leave_requests',
    'leave_balances',
    'leave_types',
    'holidays',
    'users',
    'shifts',
    'branches',
  ]) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); }
    catch (err) {
      if (!['42P01', '42703'].includes(err.code)) throw err;
    }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch({ lat = null, lng = null, radius = 150, tz = 'Asia/Kolkata', code }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude, geofence_radius_m, timezone)
     VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
    [ids.tenant, `ZZ18 ${code}`, code, lat, lng, radius, tz]
  )).rows[0].id;
}

// Fixed-time shift (e.g. 09:00-18:00). weeklyOff defaults to the schema default `{0}` (Sunday off)
// so every existing caller is unchanged; pass `weeklyOff: []` for a shift that is never a weekly-off
// (used by the roster test so a no-punch employee is `not_yet` on ANY day, weekends included).
async function mkShift({ start = '09:00', end = '18:00', grace = 15, half = 60, absent = 240, slabs = [], weeklyOff = null }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts
       (tenant_id, name, start_time, end_time, late_grace_min, half_day_after_late_min,
        absent_after_late_min, late_fine_slabs, break_minutes, weekly_off_days)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,60,COALESCE($9::int[],'{0}')) RETURNING id`,
    [ids.tenant, `ZZ18 shift ${RUN}-${start}-${end}-wo${weeklyOff === null ? 'def' : weeklyOff.join('_')}`,
      start, end, grace, half, absent, JSON.stringify(slabs), weeklyOff]
  )).rows[0].id;
}

// Time-relative shift: start/end offset (minutes) from the branch-local NOW, derived in SQL
// (so it tracks the same clock the handler uses; the overnight anchor absorbs midnight wrap).
async function mkShiftRel({ tz = 'Asia/Kolkata', startOffMin, endOffMin, grace = 15, half = 60, absent = 240, slabs = [] }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts
       (tenant_id, name, start_time, end_time, late_grace_min, half_day_after_late_min,
        absent_after_late_min, late_fine_slabs, break_minutes)
     VALUES ($1,$2,
       (now() AT TIME ZONE $3 + ($4 || ' minutes')::interval)::time,
       (now() AT TIME ZONE $3 + ($5 || ' minutes')::interval)::time,
       $6,$7,$8,$9::jsonb,60) RETURNING id`,
    [ids.tenant, `ZZ18 relshift ${RUN}-${startOffMin}`, tz, startOffMin, endOffMin, grace, half, absent, JSON.stringify(slabs)]
  )).rows[0].id;
}

// A shift whose END is `endAgoMin` minutes before NOW (IST), pinned NON-overnight via a fixed
// 00:00 start so the punch-out handler's overnight (+1 day) branch can NEVER fire. Unlike
// mkShiftRel (which derives BOTH times from now()::time and so wraps past midnight at some hours
// — mis-flagging the shift as overnight → shift_end pushed into the future → overtime collapsed
// to 0), this is dated by seedOpenPunch({ anchorDateToShiftEnd:true }) off the stored end, so the
// reconstructed shift_end is exactly `endAgoMin` ago at ANY run time.
async function mkShiftEndedMinAgo(endAgoMin, { grace = 15, half = 60, absent = 240, slabs = [] } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts
       (tenant_id, name, start_time, end_time, late_grace_min, half_day_after_late_min,
        absent_after_late_min, late_fine_slabs, break_minutes)
     VALUES ($1,$2,'00:00:00',
       ((now() AT TIME ZONE 'Asia/Kolkata') - ($3 || ' minutes')::interval)::time,
       $4,$5,$6,$7::jsonb,60) RETURNING id`,
    [ids.tenant, `ZZ18 pastend ${RUN}-${endAgoMin}`, endAgoMin, grace, half, absent, JSON.stringify(slabs)]
  )).rows[0].id;
}

async function mkUser({ branchId = null, shiftId = null }) {
  const m = String(++mobileSeq);
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, shift_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,'user',$4,$5,$6,$7,TRUE) RETURNING id`,
    [ids.tenant, branchId, shiftId, `ZZ18 ${m}`, m, `${PREFIX}${RUN}-${m}@zz18.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({
    id, tenant_id: ids.tenant, branch_id: branchId, role: 'user', name: `ZZ18 ${m}`,
    email: `${PREFIX}${RUN}-${m}@zz18.invalid`, token_version: 1,
  });
  return { id, token };
}

// Seed an OPEN punch-in row directly (committed by adminPool) — race-free, unlike an HTTP
// punch-in whose tenantContext COMMIT is deferred to the response 'finish' event.
//
// attendance_date defaults to branch-local "today". For a shift pinned to "ended N min ago"
// (mkShiftEndedMinAgo) pass anchorDateToShiftEnd:true — the row is then dated off the shift's
// STORED end_time: the most-recent past occurrence of that wall-clock end, with the punch-out
// handler's own overnight (+1 day) rule pre-applied. The handler reconstructs shift_end as
// (attendance_date + end_time); the naive (now)::date lands on the WRONG day when "N min ago"
// crossed IST midnight, so this anchors the date to the stored end instead → shift_end is
// exactly "N min ago" at ANY run time.
async function seedOpenPunch(u, { branchId, shiftId, punchInOffsetMin = -480, anchorDateToShiftEnd = false }) {
  const attDate = anchorDateToShiftEnd
    ? `(SELECT (CASE WHEN s.end_time <= (now() AT TIME ZONE 'Asia/Kolkata')::time
                     THEN (now() AT TIME ZONE 'Asia/Kolkata')::date
                     ELSE (now() AT TIME ZONE 'Asia/Kolkata')::date - 1 END)
               - (CASE WHEN s.end_time <= s.start_time THEN 1 ELSE 0 END)
          FROM anvatrix.shifts s WHERE s.id = $4)`
    : `(now() AT TIME ZONE 'Asia/Kolkata')::date`;
  return (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at,
        punch_in_lat, punch_in_lng, punch_in_within_geofence, status)
     VALUES ($1,$2,$3,$4,${attDate},
             now() + ($5 || ' minutes')::interval, $6,$7,TRUE,'present') RETURNING id`,
    [ids.tenant, u.id, branchId, shiftId, punchInOffsetMin, GEO.lat, GEO.lng]
  )).rows[0].id;
}

const fx = {};

before(async () => {
  const who = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (who !== 'anvatrix_app') { skipReason = `pool is "${who}", not anvatrix_app`; return; }
  const exists = (await adminPool.query("SELECT to_regclass('anvatrix.attendance_records') IS NOT NULL AS e")).rows[0].e;
  if (!exists) { skipReason = 'attendance_records not migrated yet — run `npm run migrate:rls`'; return; }
  // HRMS break tracking — the punch flow now reads break columns + the attendance_breaks child table,
  // so the whole suite needs them. Owner-run migration: skip cleanly (not fail) until it is applied.
  const hasBreaks = (await adminPool.query("SELECT to_regclass('anvatrix.attendance_breaks') IS NOT NULL AS e")).rows[0].e;
  if (!hasBreaks) {
    skipReason = 'attendance_breaks not migrated — run `node db/run-sql.js migrate-attendance-breaks.sql` then `npm run migrate:rls`';
    return;
  }
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [`${PREFIX}${RUN}-a`, 'ZZ18 Co', `${PREFIX}${RUN}@zz18.invalid`]
  )).rows[0].id;

  fx.branchGeo = await mkBranch({ lat: GEO.lat, lng: GEO.lng, code: `GEO${RUN}` });
  fx.branchNoGeo = await mkBranch({ lat: null, lng: null, code: `NOGEO${RUN}` });
  fx.shiftNormal = await mkShift({});
  // No weekly-off day → a no-punch employee is `not_yet` regardless of the run day (weekend-safe roster).
  fx.shiftNoWeeklyOff = await mkShift({ weeklyOff: [] });
  // Overnight shift (22:00–06:00) for the midnight auto-punch-out tests. ONE shared fixture — mkShift
  // is UNIQUE(tenant,name) and the name is derived from start/end, so re-creating it per test conflicts.
  fx.shiftOvernight = await mkShift({ start: '22:00', end: '06:00' });
  // A shift that started 30 min ago (IST) with a 16-45 min slab → a punch now is late_fined ₹100.
  fx.shiftLate = await mkShiftRel({ startOffMin: -30, endOffMin: 480, slabs: [{ upto_min: 45, fine: '100.00' }] });
  // A shift that ENDED 2h ago → a punch-out now is ~90 min overtime (120 − 30 grace). Pinned
  // non-overnight and dated off its stored end (mkShiftEndedMinAgo + anchorDateToShiftEnd) so the
  // ~90-min overtime holds at ANY run time — not only the hours where now()::time didn't wrap.
  fx.shiftPastEnd = await mkShiftEndedMinAgo(120);

  await new Promise((r) => { server = app.listen(0, r); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  ready = true;
});

after(async () => {
  try { if (server) await new Promise((r) => server.close(r)); if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

const IN = (extra = {}) => ({ lat: GEO.lat, lng: GEO.lng, accuracy_m: 10, is_mock_location: false, ...extra });

describe('Day52 — punch-in', () => {
  it('happy path inside the geofence → 201 with a row', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.ok(r.json.id);
    assert.equal(r.json.within_geofence, true);
    assert.equal(r.json.distance_m, 0);
    assert.ok(['present', 'late', 'late_fined', 'half_day', 'absent'].includes(r.json.status));
  });

  it('a second punch-in same day → 409 already_punched_in', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    assert.equal((await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() })).status, 201);
    const r2 = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r2.status, 409);
    assert.equal(r2.json.error, 'already_punched_in');
  });

  it('outside the geofence → 422 outside_geofence with distance/radius', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN({ lat: 13.2, lng: 78.0 }) });
    assert.equal(r.status, 422, JSON.stringify(r.json));
    assert.equal(r.json.error, 'outside_geofence');
    assert.ok(r.json.distance_m > 150);
    assert.equal(r.json.radius_m, 150);
  });

  it('mock GPS → 422 mock_location_detected (no row written)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN({ is_mock_location: true }) });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'mock_location_detected');
    const cnt = (await adminPool.query(
      'SELECT count(*)::int AS n FROM anvatrix.attendance_records WHERE user_id=$1', [u.id])).rows[0].n;
    assert.equal(cnt, 0, 'a rejected mock punch must not write a row');
  });

  it('missing is_mock_location → 400 (never fail-open)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in',
      { token: u.token, body: { lat: GEO.lat, lng: GEO.lng, accuracy_m: 10 } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });

  it('user with no branch → 400 no_branch_assigned', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: null, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('branch without GPS coords → 409 branch_not_geolocated', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'branch_not_geolocated');
  });

  it('user with no shift → 400 no_shift_assigned', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: null });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_shift_assigned');
  });

  it('late by ~30 min into a 16-45 slab → status late_fined, fine 100.00 (classifyLate wired)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftLate });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.status, 'late_fined');
    assert.equal(r.json.late_fine_amount, '100.00');
    assert.ok(r.json.late_minutes >= 25 && r.json.late_minutes <= 40, `late_minutes=${r.json.late_minutes}`);
  });

  it('a teleport from a recent far-away punch-out → is_flagged_impossible_speed (coord cast works)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    // Seed a COMPLETED punch in Delhi 1 minute ago; punching now in Bengaluru = impossible speed.
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, punch_in_at,
          punch_out_at, punch_out_lat, punch_out_lng, status)
       VALUES ($1,$2,$3,(now() AT TIME ZONE 'Asia/Kolkata')::date - 1,
               now() - interval '2 minutes', now() - interval '1 minute', 28.6139, 77.2090, 'present')`,
      [ids.tenant, u.id, fx.branchGeo]
    );
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.is_flagged_impossible_speed, true);
  });
});

describe('Day52 — punch-out / end-day', () => {
  it('end-day from an 8h-old open punch → 200 (~480 worked, no break taken)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -480 });
    const r = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_out');
    // Actual-break-only (Vipin): with NO break logged, worked = full ~480 — the old flat-60 deduction is gone.
    assert.ok(r.json.worked_minutes >= 475 && r.json.worked_minutes <= 485, `worked=${r.json.worked_minutes}`);
    assert.equal(r.json.break_minutes_actual, 0);
  });

  it('a second end-day → 409 already_punched_out', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -120 });
    assert.equal((await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() })).status, 200);
    const out2 = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(out2.status, 409);
    assert.equal(out2.json.error, 'already_punched_out');
  });

  it('punch-out / end-day with no open punch → 409 not_punched_in_today', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('POST', '/v1/attendance/punch-out', { token: u.token, body: IN() });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'not_punched_in_today');
    const r2 = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(r2.status, 409);
    assert.equal(r2.json.error, 'not_punched_in_today');
  });

  it('overtime: shift ended ~2h ago → end-day overtime_minutes > 0 (apptask T4)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftPastEnd });
    // Punch IN well BEFORE the shift_end so the post-shift time is REAL overtime. Overtime now
    // anchors on GREATEST(punch_in, shift_end) — a punch-in AFTER shift_end yields 0 OT (the
    // "2h56m OT for a 1-min late punch" fix), so the worker must have actually been on shift.
    // anchorDateToShiftEnd dates the row off the shift's stored end → shift_end is "2h ago" at
    // any run time (without it, (now)::date mis-dates the row when 2h-ago crossed IST midnight).
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftPastEnd, punchInOffsetMin: -300, anchorDateToShiftEnd: true });
    const r = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_out');
    assert.ok(r.json.overtime_minutes >= 60 && r.json.overtime_minutes <= 120, `ot=${r.json.overtime_minutes}`);
  });

  it('outside the geofence -> 422 and keeps the open punch unclosed', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -120 });
    const r = await api('POST', '/v1/attendance/punch-out', { token: u.token, body: IN({ lat: 13.2, lng: 78.0 }) });
    assert.equal(r.status, 422, JSON.stringify(r.json));
    assert.equal(r.json.error, 'outside_geofence');
    assert.ok(r.json.distance_m > 150);
    assert.equal(r.json.radius_m, 150);
    const row = (await adminPool.query(
      'SELECT punch_out_at FROM anvatrix.attendance_records WHERE id=$1',
      [recId]
    )).rows[0];
    assert.equal(row.punch_out_at, null, 'outside punch-out must not close the attendance row');
  });
});

describe('HRMS — break tracking + accidental-punch-out recovery', () => {
  // Seed an OPEN break on an existing record (started `agoMin` ago), mirroring the live flag.
  async function seedOpenBreak(recId, userId, agoMin, source = 'auto_punch_out') {
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_breaks (tenant_id, attendance_record_id, user_id, started_at, source)
       VALUES ($1,$2,$3, now() - ($4 || ' minutes')::interval, $5)`,
      [ids.tenant, recId, userId, agoMin, source]
    );
    await adminPool.query(
      `UPDATE anvatrix.attendance_records SET current_break_started_at = now() - ($2 || ' minutes')::interval WHERE id=$1`,
      [recId, agoMin]
    );
  }
  // Seed a COMPLETED break (closed `endAgoMin` ago, lasting `durMin`) + bump break_minutes_actual.
  async function seedClosedBreak(recId, userId, startAgoMin, endAgoMin, durMin, source = 'explicit') {
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_breaks
         (tenant_id, attendance_record_id, user_id, started_at, ended_at, duration_minutes, source)
       VALUES ($1,$2,$3, now() - ($4 || ' minutes')::interval, now() - ($5 || ' minutes')::interval, $6, $7)`,
      [ids.tenant, recId, userId, startAgoMin, endAgoMin, durMin, source]
    );
    await adminPool.query(
      `UPDATE anvatrix.attendance_records SET break_minutes_actual = break_minutes_actual + $2 WHERE id=$1`,
      [recId, durMin]
    );
  }

  it('punch-out DURING the shift → 200 on_break; the day stays OPEN (no punch_out_at)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -120 });
    const r = await api('POST', '/v1/attendance/punch-out', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'on_break');
    assert.equal(r.json.source, 'auto_punch_out');
    // Verify via a COMMITTED read: the GET round-trip guarantees the punch-out's deferred 'finish'
    // COMMIT has landed (an adminPool read right after the POST races that commit).
    const today = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(today.json.state, 'on_break');
    assert.equal(today.json.today.punch_out_at, null, 'a break must NOT end the day');
    const row = (await adminPool.query(
      'SELECT punch_out_at, current_break_started_at FROM anvatrix.attendance_records WHERE id=$1', [recId]
    )).rows[0];
    assert.equal(row.punch_out_at, null);
    assert.ok(row.current_break_started_at, 'on break → current_break_started_at set');
    const brk = (await adminPool.query(
      'SELECT source, ended_at FROM anvatrix.attendance_breaks WHERE attendance_record_id=$1', [recId]
    )).rows;
    assert.equal(brk.length, 1);
    assert.equal(brk[0].source, 'auto_punch_out');
    assert.equal(brk[0].ended_at, null, 'the break is still open');
  });

  it('break/start (explicit Break button) → 200 on_break (source explicit)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -60 });
    const r = await api('POST', '/v1/attendance/break/start', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'on_break');
    assert.equal(r.json.source, 'explicit');
  });

  it('punch-out / break-start while ALREADY on a break → 409 already_on_break', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -60 });
    await seedOpenBreak(recId, u.id, 5);
    const r1 = await api('POST', '/v1/attendance/punch-out', { token: u.token, body: IN() });
    assert.equal(r1.status, 409);
    assert.equal(r1.json.error, 'already_on_break');
    const r2 = await api('POST', '/v1/attendance/break/start', { token: u.token, body: IN() });
    assert.equal(r2.status, 409);
    assert.equal(r2.json.error, 'already_on_break');
  });

  it('re-punch-in while on a break → 200 resumed; the gap is FOLDED into break', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -120 });
    await seedOpenBreak(recId, u.id, 20); // break started 20 min ago
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_in');
    assert.equal(r.json.resumed, true);
    assert.ok(r.json.last_break_minutes >= 18 && r.json.last_break_minutes <= 22, `lastBreak=${r.json.last_break_minutes}`);
    assert.ok(r.json.break_minutes_actual >= 18 && r.json.break_minutes_actual <= 22, `break=${r.json.break_minutes_actual}`);
    // Committed read: /today shows working again with the live-break flag cleared (GET round-trip =
    // the resume's deferred COMMIT has landed; an adminPool read right after the POST races it).
    const today = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(today.json.state, 'punched_in');
    assert.equal(today.json.today.on_break_started_at, null, 'resume clears the live-break flag');
  });

  it('end-day subtracts the ACTUAL break from worked_minutes', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -180 });
    await seedClosedBreak(recId, u.id, 90, 60, 30); // a 30-min break, fully inside the shift
    const r = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.break_minutes_actual, 30);
    assert.ok(r.json.worked_minutes >= 145 && r.json.worked_minutes <= 155, `worked=${r.json.worked_minutes}`);
  });

  it('punch-in AFTER the day ended → 409 day_already_ended (no re-punch-in)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -120 });
    assert.equal((await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() })).status, 200);
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'day_already_ended');
  });

  it('GET /today → state on_break with on_break_started_at', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -60 });
    await seedOpenBreak(recId, u.id, 10, 'explicit');
    const r = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'on_break');
    assert.ok(r.json.today && r.json.today.on_break_started_at, 'on_break_started_at surfaced');
  });

  it('overtime EXCLUDES a break taken AFTER shift end', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftPastEnd });
    const recId = await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftPastEnd, punchInOffsetMin: -300, anchorDateToShiftEnd: true });
    // Shift ended ~120 min ago; without a break that is ~90 OT (120 − 30 grace). A 30-min break
    // entirely AFTER shift end (started 40 ago, ended 10 ago) must drop OT by ~30 → ~60.
    await seedClosedBreak(recId, u.id, 40, 10, 30);
    const r = await api('POST', '/v1/attendance/end-day', { token: u.token, body: IN() });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(r.json.overtime_minutes >= 45 && r.json.overtime_minutes <= 75, `ot=${r.json.overtime_minutes}`);
  });
});

describe('HRMS — missing-punch-out sweeper (forgot punch-out → missing_punch_out, no fake out-time)', () => {
  // Seed an OPEN row dated `daysAgo` branch-local days back, punched in at that day's `hhmm` (IST).
  async function seedOpenOnDay(u, { branchId, shiftId, daysAgo = 1, hhmm = '09:00' }) {
    return (await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at,
          punch_in_lat, punch_in_lng, punch_in_within_geofence, status)
       VALUES ($1,$2,$3,$4,
               ((now() AT TIME ZONE 'Asia/Kolkata')::date - $5::int),
               ((((now() AT TIME ZONE 'Asia/Kolkata')::date - $5::int) + $6::time) AT TIME ZONE 'Asia/Kolkata'),
               $7,$8,TRUE,'present') RETURNING id`,
      [ids.tenant, u.id, branchId, shiftId, daysAgo, hhmm, GEO.lat, GEO.lng]
    )).rows[0].id;
  }

  it('an MP row is NOT re-swept — the second tick is a 0-row no-op (idempotency)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    const first = await staleSweeper.tick({ tenantId: ids.tenant });
    assert.ok(first >= 1, 'first tick closes the forgotten row');
    const again = await staleSweeper.tick({ tenantId: ids.tenant });
    assert.equal(again, 0, 'an already-swept missing_punch_out row must never re-match the predicate');
  });

  it('an admin in-only day edit (is_corrected) is NEVER clobbered by the sweeper', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    await adminPool.query('UPDATE anvatrix.attendance_records SET is_corrected = TRUE WHERE id = $1', [recId]);
    await staleSweeper.tick({ tenantId: ids.tenant });
    const row = (await adminPool.query(
      'SELECT status FROM anvatrix.attendance_records WHERE id = $1', [recId]
    )).rows[0];
    assert.notEqual(row.status, 'missing_punch_out', 'human-attested (is_corrected) rows are excluded from the sweep');
  });

  it('/me summary exposes missing_punch_out_days and the day still counts absent (money)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    await staleSweeper.tick({ tenantId: ids.tenant });
    const month = (await adminPool.query(
      "SELECT to_char(attendance_date,'YYYY-MM') AS m FROM anvatrix.attendance_records WHERE id = $1", [recId]
    )).rows[0].m;
    const r = await api('GET', `/v1/attendance/me?month=${month}`, { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(r.json.summary.missing_punch_out_days >= 1, 'additive MP counter present');
    assert.ok(r.json.summary.absent_days >= r.json.summary.missing_punch_out_days,
      'MP days are a SUBSET of absent_days (unpaid until corrected)');
  });

  it('a day-shift open row from YESTERDAY → swept to missing_punch_out, punch_out_at NULL, worked 0', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    const closed = await staleSweeper.tick({ tenantId: ids.tenant });
    assert.ok(closed >= 1, `closed=${closed}`);
    const row = (await adminPool.query(
      `SELECT status, worked_minutes, overtime_minutes, punch_out_at, is_auto_closed, auto_close_reason
         FROM anvatrix.attendance_records WHERE id=$1`, [recId]
    )).rows[0];
    assert.equal(row.status, 'missing_punch_out');
    assert.equal(row.worked_minutes, 0);
    assert.equal(row.overtime_minutes, 0);
    assert.equal(row.punch_out_at, null, 'punch_out_at STAYS NULL — the honest close never fabricates an out-time');
    assert.equal(row.is_auto_closed, true, 'flagged as system-auto-closed for admin/correction review');
    assert.equal(row.auto_close_reason, 'forgot_punch_out');
  });

  it('an OVERNIGHT shift WITHIN its window is NOT auto-closed (never mid-shift)', async (t) => {
    if (!ready) return t.skip(skipReason);
    // 22:00–06:00 overnight; an in-window row's auto-close = its real next-day end + 6h grace — well in
    // the FUTURE for a today-dated row — so a sweep NOW leaves it open (a night worker is never absented
    // mid-shift). Direct insert with a sane past punch_in (the close instant depends on attendance_date+shift).
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftOvernight });
    const recId = (await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at,
          punch_in_lat, punch_in_lng, punch_in_within_geofence, status)
       VALUES ($1,$2,$3,$4,(now() AT TIME ZONE 'Asia/Kolkata')::date, now() - interval '2 hours',
               $5,$6,TRUE,'present') RETURNING id`,
      [ids.tenant, u.id, fx.branchGeo, fx.shiftOvernight, GEO.lat, GEO.lng]
    )).rows[0].id;
    await staleSweeper.tick({ tenantId: ids.tenant });
    const row = (await adminPool.query(
      'SELECT status, punch_out_at FROM anvatrix.attendance_records WHERE id=$1', [recId]
    )).rows[0];
    assert.equal(row.status, 'present', 'an overnight shift must not be auto-closed within its window');
    assert.equal(row.punch_out_at, null);
  });

  it('an OVERNIGHT forgot-punch-out IS auto-closed ~6h after the shift ends (not the far-off midnight)', async (t) => {
    if (!ready) return t.skip(skipReason);
    // Punched in 2 nights ago 22:00 → that shift ended the next morning 06:00 → end + 6h grace is well in
    // the PAST now → swept to absent + auto punch-out (so it doesn't dangle / block the next night).
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftOvernight });
    const recId = await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftOvernight, daysAgo: 2, hhmm: '22:00' });
    const closed = await staleSweeper.tick({ tenantId: ids.tenant });
    assert.ok(closed >= 1, `closed=${closed}`);
    const row = (await adminPool.query(
      'SELECT status, worked_minutes, punch_out_at FROM anvatrix.attendance_records WHERE id=$1', [recId]
    )).rows[0];
    assert.equal(row.status, 'missing_punch_out');
    assert.equal(row.worked_minutes, 0);
    assert.equal(row.punch_out_at, null, 'punch_out_at STAYS NULL — no fabricated out-time');
  });

  it('a forgotten previous overnight shift does NOT block the NEXT night punch-in (collision fix)', async (t) => {
    if (!ready) return t.skip(skipReason);
    // The EXPIRED overnight row (past end+grace) is not "live", so latestOpenRow ignores it → the next
    // shift's punch-in starts FRESH instead of 409 already_punched_in.
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftOvernight });
    await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftOvernight, daysAgo: 2, hhmm: '22:00' });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_in');
  });

  it('an on-break open row from yesterday → swept missing_punch_out, the open break closed + live-break cleared', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const recId = await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_breaks (tenant_id, attendance_record_id, user_id, started_at, source)
       VALUES ($1,$2,$3, now() - interval '30 minutes', 'explicit')`, [ids.tenant, recId, u.id]);
    await adminPool.query(
      `UPDATE anvatrix.attendance_records SET current_break_started_at = now() - interval '30 minutes',
              break_minutes_actual = 45 WHERE id=$1`, [recId]);
    await staleSweeper.tick({ tenantId: ids.tenant });
    const row = (await adminPool.query(
      `SELECT status, break_minutes_actual, current_break_started_at
         FROM anvatrix.attendance_records WHERE id=$1`, [recId]
    )).rows[0];
    assert.equal(row.status, 'missing_punch_out');
    assert.equal(row.break_minutes_actual, 45, 'break_minutes_actual is preserved as honest audit (unused since worked=0)');
    assert.equal(row.current_break_started_at, null, 'the live-break flag is cleared');
    const open = (await adminPool.query(
      'SELECT 1 FROM anvatrix.attendance_breaks WHERE attendance_record_id=$1 AND ended_at IS NULL', [recId]
    )).rowCount;
    assert.equal(open, 0, 'no dangling open break');
  });

  it('GET /today does NOT surface a past-auto-close open row (a NEW day starts fresh)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    const r = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'not_punched_in', 'a yesterday day-shift open row is not live today');
  });

  it('after the date rollover the employee can punch in fresh today', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1 });
    await staleSweeper.tick({ tenantId: ids.tenant });
    const r = await api('POST', '/v1/attendance/punch-in', { token: u.token, body: IN() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_in');
  });

  it('payroll OT re-derivation earns ZERO phantom OT from an auto-closed missing_punch_out day (⚠ MONEY)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenOnDay(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, daysAgo: 1, hhmm: '09:00' });
    await staleSweeper.tick({ tenantId: ids.tenant }); // → missing_punch_out + punch_out_at NULL
    // A missing_punch_out row keeps punch_out_at NULL (no fabricated out-time) AND is excluded from
    // rederiveOvertime by the `status NOT IN ('absent','missing_punch_out')` guard → zero phantom OT.
    const ymd = (offsetDays) => {
      const d = new Date(Date.now() + offsetDays * 86400000);
      return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}-${String(d.getUTCDate()).padStart(2, '0')}`;
    };
    const otMap = await payrollRuns.rederiveOvertime(adminPool, ids.tenant, [fx.branchGeo], ymd(-3), ymd(1), 30);
    const ot = otMap.get(u.id);
    assert.ok(!ot || ot.total === 0, `phantom OT on a missing_punch_out day: ${JSON.stringify(ot)}`);
  });
});

describe('Day53 — GET /v1/attendance/today', () => {
  it('no row → state not_punched_in, with branch geo + shift times', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'not_punched_in');
    assert.equal(r.json.today, null);
    assert.ok(r.json.branch && r.json.branch.latitude === GEO.lat, 'branch geo present');
    assert.equal(r.json.shift.start_time, '09:00');
  });

  it('an open punch → state punched_in', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await seedOpenPunch(u, { branchId: fx.branchGeo, shiftId: fx.shiftNormal, punchInOffsetMin: -60 });
    const r = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_in');
    assert.ok(r.json.today && r.json.today.punch_in_at);
  });

  it('a completed punch → state punched_out', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at,
          punch_in_lat, punch_in_lng, status)
       VALUES ($1,$2,$3,$4,(now() AT TIME ZONE 'Asia/Kolkata')::date, now() - interval '8 hours',
               now() - interval '10 minutes', $5,$6,'present')`,
      [ids.tenant, u.id, fx.branchGeo, fx.shiftNormal, GEO.lat, GEO.lng]
    );
    const r = await api('GET', '/v1/attendance/today', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.state, 'punched_out');
  });
});

describe('Day54 — GET /v1/attendance/me (month history + summary)', () => {
  it('returns the month records + mutually-exclusive summary; NO lat/lng (privacy)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, status, late_fine_amount, late_minutes, overtime_minutes, punch_in_lat, punch_in_lng)
       VALUES ($1,$2,$3,'2026-03-03','present','0.00',0,0,$4,$5),
              ($1,$2,$3,'2026-03-04','late_fined','100.00',30,0,$4,$5),
              ($1,$2,$3,'2026-03-05','half_day','0.00',75,0,$4,$5)`,
      [ids.tenant, u.id, fx.branchGeo, GEO.lat, GEO.lng]
    );
    const r = await api('GET', '/v1/attendance/me?month=2026-03', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.records.length, 3);
    assert.equal(r.json.summary.present_days, 1, 'present excludes late');
    assert.equal(r.json.summary.late_days, 1, 'late + late_fined');
    assert.equal(r.json.summary.half_days, 1);
    assert.equal(r.json.summary.total_fine, '100.00');
    // Privacy: coordinates must NEVER reach the history payload.
    const rec = r.json.records.find((x) => x.attendance_date === '2026-03-04');
    assert.ok(!('punch_in_lat' in rec) && !('punch_in_lng' in rec), 'no lat/lng keys');
    assert.equal(rec.attendance_date, '2026-03-04', 'date is YYYY-MM-DD text (no UTC instant)');
  });

  it('an empty month → total_fine "0.00" (COALESCE, not null)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    const r = await api('GET', '/v1/attendance/me?month=2030-01', { token: u.token });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.records.length, 0);
    assert.equal(r.json.summary.total_fine, '0.00');
    assert.equal(r.json.summary.present_days, 0);
  });
});

describe('Day54 — GET /v1/attendance/branch-today (roster)', () => {
  const TUID = '00000000-0000-0000-0000-0000000000aa';
  const tok = (role, branch_id) => signAccessToken({
    id: TUID, tenant_id: ids.tenant, branch_id, role, name: role, email: `${role}@zz18.invalid`, token_version: 1,
  });

  it('admin without branch_id → 400 branch_id_required', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/attendance/branch-today', { token: tok('admin', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'branch_id_required');
  });

  it('a null-branch manager → 400 no_branch_assigned', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/attendance/branch-today', { token: tok('manager', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('a plain user (role=user) → 403', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    assert.equal((await api('GET', `/v1/attendance/branch-today?branch_id=${fx.branchGeo}`, { token: u.token })).status, 403);
  });

  it('a manager sees own-branch roster incl a not-yet employee; other branch absent', async (t) => {
    if (!ready) return t.skip(skipReason);
    // shiftNoWeeklyOff (no weekly-off day) keeps this deterministic: a no-punch employee is `not_yet`
    // on every weekday AND weekend. With shiftNormal (Sunday off) the route correctly returns
    // `weekly_off` on Sundays, which is right behaviour but would flip this assertion every weekend.
    const uA = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff }); // no punch → not_yet
    const uB = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNormal }); // other branch
    // Employee identity — a stable employee code so the roster identity field is assertable.
    await adminPool.query(`UPDATE anvatrix.users SET emp_code = 'ZZ18-RA1' WHERE id = $1`, [uA.id]);
    // crafted ?branch_id pointing at the OTHER branch must be ignored for a manager.
    const r = await api('GET', `/v1/attendance/branch-today?branch_id=${fx.branchNoGeo}`, { token: tok('manager', fx.branchGeo) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const ids2 = r.json.roster.map((x) => x.user_id);
    assert.ok(ids2.includes(uA.id), 'own-branch user present (even with no punch → not_yet)');
    assert.ok(!ids2.includes(uB.id), 'other-branch user absent (scope forced + crafted branch_id ignored)');
    const me = r.json.roster.find((x) => x.user_id === uA.id);
    assert.equal(me.status, 'not_yet');
    // Employee identity — the roster row carries the employee's stable code (additive).
    assert.equal(me.emp_code, 'ZZ18-RA1');
    assert.ok(r.json.counts.not_yet >= 1);
  });
});

// ============================================================================
// Day1 — GET /v1/attendance/register (muster matrix) + /register/export (CSV).
// Set-based employee×day matrix. Dates are pinned to a fully-elapsed PAST window
// (March 2026, before the 2026-06 "today") so every working day is A unless a
// holiday/weekly_off/record/leave overrides it; a separate FUTURE-month case
// asserts blanks. The shift used here has NO weekly-off day (shiftNoWeeklyOff)
// so weekend handling never flips an assertion — weekly_off is tested explicitly
// with shiftNormal (Sunday off).
// ============================================================================
describe('Day1 — GET /v1/attendance/register (muster)', () => {
  const TUID = '00000000-0000-0000-0000-0000000000bb';
  const tok = (role, branch_id) => signAccessToken({
    id: TUID, tenant_id: ids.tenant, branch_id, role, name: role, email: `${role}@zz18.invalid`, token_version: 1,
  });

  // Lazily-seeded leave_types (one paid, one unpaid, per run) for the PL/LWP cases.
  let paidLeaveTypeId = null;
  let unpaidLeaveTypeId = null;
  async function ensureLeaveType(isPaid = true) {
    if (isPaid) {
      if (paidLeaveTypeId) return paidLeaveTypeId;
      paidLeaveTypeId = (await adminPool.query(
        `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, is_paid)
         VALUES ($1,$2,'ZZ18 Casual',12,TRUE) RETURNING id`,
        [ids.tenant, `CL${RUN}`.slice(0, 10)]
      )).rows[0].id;
      return paidLeaveTypeId;
    }
    if (unpaidLeaveTypeId) return unpaidLeaveTypeId;
    unpaidLeaveTypeId = (await adminPool.query(
      `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, is_paid)
       VALUES ($1,$2,'ZZ18 LWP',0,FALSE) RETURNING id`,
      [ids.tenant, `LWP${RUN}`.slice(0, 10)]
    )).rows[0].id;
    return unpaidLeaveTypeId;
  }
  async function seedRecord(u, branchId, date, status) {
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, status, late_fine_amount, late_minutes, overtime_minutes, punch_in_lat, punch_in_lng)
       VALUES ($1,$2,$3,$4,$5,'0.00',0,0,$6,$7)`,
      [ids.tenant, u.id, branchId, date, status, GEO.lat, GEO.lng]
    );
  }
  async function seedApprovedLeave(u, from, to, { half = false, paid = true } = {}) {
    const lt = await ensureLeaveType(paid);
    await adminPool.query(
      `INSERT INTO anvatrix.leave_requests
         (tenant_id, user_id, leave_type_id, from_date, to_date, is_half_day, half_day_session, total_days, status, approved_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,'approved',now())`,
      [ids.tenant, u.id, lt, from, to, half, half ? 'AM' : null, half ? 0.5 : inclDays(from, to)]
    );
  }
  function inclDays(a, b) {
    return Math.floor((Date.UTC(+b.slice(0, 4), +b.slice(5, 7) - 1, +b.slice(8, 10))
      - Date.UTC(+a.slice(0, 4), +a.slice(5, 7) - 1, +a.slice(8, 10))) / 86400000) + 1;
  }

  it('a plain user (role=user) → 403', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await api('GET', `/v1/attendance/register?from=2026-03-01&to=2026-03-05`, { token: u.token });
    assert.equal(r.status, 403);
  });

  it('malformed date 2026-13-40 → 400 invalid_query (NOT 500 from generate_series)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', `/v1/attendance/register?from=2026-13-40&to=2026-13-41`, { token: tok('admin', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_query');
  });

  it('from>to → 400 invalid_date_range', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', `/v1/attendance/register?from=2026-03-10&to=2026-03-01`, { token: tok('admin', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_date_range');
  });

  it('span > 62 days → 400 range_too_large', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', `/v1/attendance/register?from=2026-01-01&to=2026-04-30`, { token: tok('admin', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'range_too_large');
  });

  it('a null-branch manager → 400 no_branch_assigned', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', `/v1/attendance/register?from=2026-03-01&to=2026-03-05`, { token: tok('manager', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('admin with unknown branch_id → 404 branch_not_found', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET',
      `/v1/attendance/register?from=2026-03-01&to=2026-03-05&branch_id=00000000-0000-0000-0000-0000000000ff`,
      { token: tok('admin', null) });
    assert.equal(r.status, 404);
    assert.equal(r.json.error, 'branch_not_found');
  });

  it('per-day codes match /me semantics (FD/HD/A/blank) + matrix shape', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    await seedRecord(u, fx.branchGeo, '2026-03-02', 'present');     // FD
    await seedRecord(u, fx.branchGeo, '2026-03-03', 'late_fined');  // FD (late maps to full)
    await seedRecord(u, fx.branchGeo, '2026-03-04', 'half_day');    // HD
    // 2026-03-05 elapsed, no record → A
    const r = await api('GET', `/v1/attendance/register?from=2026-03-02&to=2026-03-05&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.days, ['2026-03-02', '2026-03-03', '2026-03-04', '2026-03-05']);
    assert.equal(r.json.from, '2026-03-02');
    assert.ok(r.json.branch && r.json.branch.id === fx.branchGeo, 'single branch field');
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.ok(row, 'employee row present');
    assert.equal(row.cells['2026-03-02'], 'FD');
    assert.equal(row.cells['2026-03-03'], 'FD');
    assert.equal(row.cells['2026-03-04'], 'HD');
    assert.equal(row.cells['2026-03-05'], 'A');
    assert.equal(row.branch.id, fx.branchGeo);
  });

  it('future days (vs branch-local today) are blank, never A', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await api('GET', `/v1/attendance/register?from=2030-01-01&to=2030-01-03&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.ok(row, 'employee row present even with no cells');
    assert.equal(row.cells['2030-01-01'], undefined, 'future day has no cell (blank)');
    assert.equal(row.summary.absent, 0, 'no absent counted for future');
  });

  it('holiday>weekly_off>record precedence + WO/H codes', async (t) => {
    if (!ready) return t.skip(skipReason);
    // shiftNormal has Sunday (DOW 0) as weekly-off. 2026-03-01 is a Sunday → WO.
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNormal });
    // Company-wide holiday on a Sunday → H must beat WO.
    await adminPool.query(
      `INSERT INTO anvatrix.holidays (tenant_id, branch_id, date, name) VALUES ($1, NULL, '2026-03-01', 'ZZ18 Sun Holiday')`,
      [ids.tenant]
    );
    // A present record on the holiday → H still wins (holiday beats record).
    await seedRecord(u, fx.branchGeo, '2026-03-01', 'present');
    // 2026-03-08 is a Sunday with NO holiday → WO.
    const r = await api('GET', `/v1/attendance/register?from=2026-03-01&to=2026-03-08&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.equal(row.cells['2026-03-01'], 'H', 'holiday beats weekly_off AND a record');
    assert.equal(row.cells['2026-03-08'], 'WO', 'plain Sunday is weekly_off');
  });

  it('effective-dated shift history resolves old days from old shift and later days from new shift', async (t) => {
    if (!ready) return t.skip(skipReason);
    const historyReady = (await adminPool.query(
      "SELECT to_regclass('anvatrix.user_shift_assignments') AS t"
    )).rows[0]?.t != null;
    if (!historyReady) return t.skip('user_shift_assignments migration not applied');
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const newShiftName = `ZZ18 Late ${RUN}`.slice(0, 40);
    const newShift = (await adminPool.query(
      `INSERT INTO anvatrix.shifts
         (tenant_id, name, start_time, end_time, weekly_off_days)
       VALUES ($1,$2,'11:00','20:00','{}'::int[])
       RETURNING id`,
      [ids.tenant, newShiftName]
    )).rows[0].id;
    await adminPool.query(
      `INSERT INTO anvatrix.user_shift_assignments (tenant_id, user_id, shift_id, effective_from)
       VALUES ($1,$2,$3,'2026-03-01'), ($1,$2,$4,'2026-03-06')`,
      [ids.tenant, u.id, fx.shiftNoWeeklyOff, newShift]
    );

    const r = await api('GET', `/v1/attendance/register?from=2026-03-05&to=2026-03-06&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.ok(row, 'employee row present');
    assert.notEqual(row.shift_names['2026-03-05'], newShiftName, 'old date keeps old shift');
    assert.equal(row.shift_names['2026-03-06'], newShiftName, 'effective date uses new shift');
    assert.match(row.shift_start_times['2026-03-06'], /^11:00/);
    assert.match(row.shift_end_times['2026-03-06'], /^20:00/);
  });

  it('approved paid leave → PL; half-day leave → one cell (0.5 in totals); cells reconcile', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    // 2026-03-09..10 full-day approved PAID leave → 2 PL cells (is_paid default TRUE).
    await seedApprovedLeave(u, '2026-03-09', '2026-03-10');
    // 2026-03-11 half-day approved paid leave, NO record → ONE PL cell, counting 0.5.
    await seedApprovedLeave(u, '2026-03-11', '2026-03-11', { half: true });
    // 2026-03-12 half-day leave BUT a present record → FD wins (record beats leave).
    await seedApprovedLeave(u, '2026-03-12', '2026-03-12', { half: true });
    await seedRecord(u, fx.branchGeo, '2026-03-12', 'present');
    // 2026-03-13 elapsed, nothing → A.
    const r = await api('GET', `/v1/attendance/register?from=2026-03-09&to=2026-03-13&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.equal(row.cells['2026-03-09'], 'PL');
    assert.equal(row.cells['2026-03-10'], 'PL');
    assert.equal(row.cells['2026-03-11'], 'PL', 'half-day paid leave renders one PL cell');
    assert.equal(row.cells['2026-03-12'], 'FD', 'record beats leave');
    assert.equal(row.cells['2026-03-13'], 'A');
    // Two full + one half paid-leave day ⇒ 2.5; no unpaid; leave rollup mirrors it.
    assert.equal(row.summary.paid_leave, 2.5, 'two full + one half paid-leave day (0.5)');
    assert.equal(row.summary.unpaid_leave, 0);
    assert.equal(row.summary.leave, 2.5, 'back-compat rollup = paid_leave + unpaid_leave');
    assert.equal(row.summary.full, 1);
    assert.equal(row.summary.absent, 1.5,
      'one A cell plus the unworked half of the half-day PL');
    assert.equal(row.summary.paid_half_day_topup, 0);
    // The grid still emits ONE cell per leave day (3 leave cells). The absent
    // summary additionally carries the hidden unworked 0.5 remainder.
    let leaveCellCount = 0;
    const counts = { FD: 0, HD: 0, A: 0, WO: 0, H: 0 };
    for (const c of Object.values(row.cells)) {
      if (c === 'PL' || c === 'LWP') leaveCellCount += 1;
      else counts[c] += 1;
    }
    assert.equal(leaveCellCount, 3, 'three leave cells emitted (grid still one cell per leave day)');
    assert.equal(counts.FD, row.summary.full);
    assert.equal(counts.HD, row.summary.half);
    assert.equal(counts.A + 0.5, row.summary.absent);
    assert.equal(counts.WO, row.summary.week_off);
    assert.equal(counts.H, row.summary.holiday);
  });

  it('MONEY-CRITICAL: 1 paid-CL day + 1 LWP day → paid_leave==1, unpaid_leave==1 (Risk C-LEAVE-1)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    // 2026-03-16 full-day PAID casual leave (is_paid=true)  → PL.
    await seedApprovedLeave(u, '2026-03-16', '2026-03-16', { paid: true });
    // 2026-03-17 full-day UNPAID leave (is_paid=false)      → LWP.
    await seedApprovedLeave(u, '2026-03-17', '2026-03-17', { paid: false });
    const r = await api('GET', `/v1/attendance/register?from=2026-03-16&to=2026-03-17&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const row = r.json.rows.find((x) => x.user_id === u.id);
    assert.equal(row.cells['2026-03-16'], 'PL', 'paid casual leave → PL cell');
    assert.equal(row.cells['2026-03-17'], 'LWP', 'unpaid leave → LWP cell');
    assert.equal(row.summary.paid_leave, 1, 'one paid-leave day');
    assert.equal(row.summary.unpaid_leave, 1, 'one unpaid-leave day');
    assert.equal(row.summary.leave, 2, 'back-compat rollup = 1 + 1');
  });

  it('MONEY-CRITICAL: paid half leave tops up HD; leave-only half day keeps its absent remainder', async (t) => {
    if (!ready) return t.skip(skipReason);
    const combo = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const unpaidOnly = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });

    await seedApprovedLeave(combo, '2026-03-18', '2026-03-18', { half: true, paid: true });
    await seedRecord(combo, fx.branchGeo, '2026-03-18', 'half_day');
    await seedApprovedLeave(unpaidOnly, '2026-03-18', '2026-03-18', { half: true, paid: false });

    const comboResult = await api(
      'GET',
      `/v1/attendance/register?from=2026-03-18&to=2026-03-18&branch_id=${fx.branchGeo}&employee_id=${combo.id}`,
      { token: tok('admin', null) }
    );
    assert.equal(comboResult.status, 200, JSON.stringify(comboResult.json));
    const comboRow = comboResult.json.rows.find((x) => x.user_id === combo.id);
    assert.equal(comboRow.cells['2026-03-18'], 'HD', 'register keeps one HD cell');
    assert.equal(comboRow.summary.half, 1);
    assert.equal(comboRow.summary.paid_leave, 0.5);
    assert.equal(comboRow.summary.paid_half_day_topup, 0.5);
    assert.equal(comboRow.summary.leave, 0.5);
    assert.equal(comboRow.summary.absent, 0);

    const unpaidResult = await api(
      'GET',
      `/v1/attendance/register?from=2026-03-18&to=2026-03-18&branch_id=${fx.branchGeo}&employee_id=${unpaidOnly.id}`,
      { token: tok('admin', null) }
    );
    assert.equal(unpaidResult.status, 200, JSON.stringify(unpaidResult.json));
    const unpaidRow = unpaidResult.json.rows.find((x) => x.user_id === unpaidOnly.id);
    assert.equal(unpaidRow.cells['2026-03-18'], 'LWP', 'register keeps one LWP cell');
    assert.equal(unpaidRow.summary.unpaid_leave, 0.5);
    assert.equal(unpaidRow.summary.absent, 0.5, 'unworked half remains absent');
    assert.equal(unpaidRow.summary.paid_half_day_topup, 0);
  });

  it('admin all-branches when branch_id omitted → branches[] + a branch per row', async (t) => {
    if (!ready) return t.skip(skipReason);
    const uA = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const uB = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await api('GET', `/v1/attendance/register?from=2026-03-02&to=2026-03-03`, { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.branches), 'branches list returned, not a single branch');
    assert.equal(r.json.branch, undefined);
    const ra = r.json.rows.find((x) => x.user_id === uA.id);
    const rb = r.json.rows.find((x) => x.user_id === uB.id);
    assert.ok(ra && rb, 'rows from BOTH branches present');
    assert.equal(ra.branch.id, fx.branchGeo);
    assert.equal(rb.branch.id, fx.branchNoGeo);
  });

  it('manager: crafted ?branch_id ignored → only own branch', async (t) => {
    if (!ready) return t.skip(skipReason);
    const own = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const other = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await api('GET', `/v1/attendance/register?from=2026-03-02&to=2026-03-03&branch_id=${fx.branchNoGeo}`,
      { token: tok('manager', fx.branchGeo) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const idsSeen = r.json.rows.map((x) => x.user_id);
    assert.ok(idsSeen.includes(own.id), 'own-branch employee present');
    assert.ok(!idsSeen.includes(other.id), 'crafted branch_id ignored — other branch excluded');
  });

  it('rows are ordered by name; super_admin + inactive excluded', async (t) => {
    if (!ready) return t.skip(skipReason);
    // Two users in the same branch — assert name ordering holds.
    const u1 = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const u2 = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    // An inactive user must NOT appear.
    const inactive = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    await adminPool.query('UPDATE anvatrix.users SET is_active=FALSE WHERE id=$1', [inactive.id]);
    const r = await api('GET', `/v1/attendance/register?from=2026-03-02&to=2026-03-02&branch_id=${fx.branchGeo}`,
      { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const names = r.json.rows.map((x) => x.name);
    const sorted = [...names].sort((a, b) => a.localeCompare(b));
    assert.deepEqual(names, sorted, 'rows ordered by name');
    const idsSeen = r.json.rows.map((x) => x.user_id);
    assert.ok(idsSeen.includes(u1.id) && idsSeen.includes(u2.id));
    assert.ok(!idsSeen.includes(inactive.id), 'inactive excluded');
  });

  it('/register/export → text/csv + Content-Disposition; a =cmd name is neutered to \'=cmd', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    // Make this employee's name a CSV-injection payload.
    await adminPool.query('UPDATE anvatrix.users SET name=$2 WHERE id=$1', [u.id, '=cmd|calc']);
    await seedRecord(u, fx.branchGeo, '2026-03-02', 'present');
    const res = await fetch(`${BASE}/v1/attendance/register/export?from=2026-03-02&to=2026-03-02&branch_id=${fx.branchGeo}&employee_id=${u.id}`,
      { headers: { authorization: `Bearer ${tok('admin', null)}` } });
    assert.equal(res.status, 200);
    assert.match(res.headers.get('content-type'), /text\/csv; charset=utf-8/);
    assert.match(res.headers.get('content-disposition'), /attachment; filename="muster-2026-03-02-to-2026-03-02\.csv"/);
    const body = await res.text();
    assert.ok(body.includes('"\'=cmd|calc"'), 'injection-prefixed name neutered to \'=cmd');
    const header = body.split('\n')[0];
    assert.ok(header.includes('"Emp code"'), 'header row has Emp code column');
    assert.ok(header.includes('"Branch"'), 'header row has Branch column');
    assert.ok(header.includes('"Date"'), 'header row has Date column');
    assert.ok(header.includes('"Shift name"'), 'header row has Shift name column');
    assert.ok(header.includes('"Shift start"'), 'header row has Shift start column');
    assert.ok(header.includes('"Shift end"'), 'header row has Shift end column');
    assert.ok(body.includes('"09:00 AM"'), 'shift start exported in hh:mm AM/PM');
    assert.ok(body.includes('"06:00 PM"'), 'shift end exported in hh:mm AM/PM');
    assert.ok(body.includes('"02-Mar-2026"'), 'export date uses dd-MMM-yyyy');
  });

  it('/register/export bm crafted ?branch_id=<other> → only own branch in CSV', async (t) => {
    if (!ready) return t.skip(skipReason);
    const own = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    await adminPool.query('UPDATE anvatrix.users SET emp_code=$2 WHERE id=$1', [own.id, `OWN${RUN}`.slice(0, 12)]);
    const other = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNoWeeklyOff });
    await adminPool.query('UPDATE anvatrix.users SET emp_code=$2 WHERE id=$1', [other.id, `OTH${RUN}`.slice(0, 12)]);
    const res = await fetch(`${BASE}/v1/attendance/register/export?from=2026-03-02&to=2026-03-02&branch_id=${fx.branchNoGeo}`,
      { headers: { authorization: `Bearer ${tok('manager', fx.branchGeo)}` } });
    assert.equal(res.status, 200);
    const body = await res.text();
    assert.ok(body.includes(`OWN${RUN}`.slice(0, 12)), 'own-branch employee in CSV');
    assert.ok(!body.includes(`OTH${RUN}`.slice(0, 12)), 'crafted branch_id ignored — other branch absent from CSV');
  });
});

// ============================================================================
// Day10 — POST /v1/attendance/bulk-adjust (pre-run attendance cleanup, 207 partial).
// Asserts: admin-tier gate + manager force-scope (own branch only); 207 partial-result
// (valid ids commit, bad status / out-of-scope / unknown user fail individually); idempotency
// (re-Saving the SAME batch changes nothing); and the L-DOMAIN-1 round-trip — a bulk adjust
// feeds a SUBSEQUENT Day-5 recompute (buildMusterSummary → computePayrollLine) that reflects the
// corrected day-counts AND a genuine PAY delta (the unpaid/LWP marker docks pay, a fixed-absent
// day restores it). Dates are pinned to an elapsed PAST window (March 2026) so every working day
// is A unless overridden, exactly like the muster suite above.
// ============================================================================
describe('Day10 — POST /v1/attendance/bulk-adjust', () => {
  const TUID = '00000000-0000-0000-0000-0000000000cc';
  const tok = (role, branch_id) => signAccessToken({
    id: TUID, tenant_id: ids.tenant, branch_id, role, name: role, email: `${role}@zz18.invalid`, token_version: 1,
  });
  const adjust = (token, adjustments) => api('POST', '/v1/attendance/bulk-adjust', { token, body: { adjustments } });

  // tenantContext COMMITs on the response 'finish' event — a follow-up adminPool read (or a chained
  // dependent adjust) can race that commit. Poll (adminPool sees only committed rows) so a step never
  // reads a half-committed write. Same idiom as corrections.test.js.
  async function eventually(fn, tries = 60, gapMs = 20) {
    for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
    return null;
  }

  // Direct (adminPool-committed) reads of what a cell resolves to AFTER an adjust.
  async function recAt(userId, date) {
    return (await adminPool.query(
      'SELECT status FROM anvatrix.attendance_records WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=$3',
      [ids.tenant, userId, date]
    )).rows[0] || null;
  }
  async function approvedLeaveAt(userId, date) {
    return (await adminPool.query(
      `SELECT lt.is_paid FROM anvatrix.leave_requests lr
         JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id
        WHERE lr.tenant_id=$1 AND lr.user_id=$2 AND lr.status='approved'
          AND lr.from_date <= $3::date AND lr.to_date >= $3::date`,
      [ids.tenant, userId, date]
    )).rows;
  }
  // Poll until the (user, date) record has the EXACT expected status ('present'/'half_day'/etc.) or
  // is absent (expected===null). Returns true once the committed state matches.
  const recIs = (userId, date, expected) => eventually(async () => {
    const r = await recAt(userId, date);
    return expected === null ? r === null : (r != null && r.status === expected);
  });
  // Poll until exactly `n` approved leave rows cover the day (and, when n===1, match is_paid).
  const leaveIs = (userId, date, n, isPaid) => eventually(async () => {
    const rows = await approvedLeaveAt(userId, date);
    if (rows.length !== n) return false;
    return n === 1 && isPaid !== undefined ? rows[0].is_paid === isPaid : true;
  });

  it('a plain user (role=user) → 403', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await adjust(u.token, [{ user_id: u.id, date: '2026-03-02', status: 'FD' }]);
    assert.equal(r.status, 403);
  });

  it('a null-branch manager → 400 no_branch_assigned (same gate as /register)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await adjust(tok('manager', null), [{ user_id: u.id, date: '2026-03-02', status: 'FD' }]);
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('empty / malformed body → 400 invalid_body', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await adjust(tok('admin', null), []);
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });

  it('all-valid batch → 200 (not 207); FD/HD/A/PL/LWP land in the right tables', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await adjust(tok('admin', null), [
      { user_id: u.id, date: '2026-03-02', status: 'FD' },
      { user_id: u.id, date: '2026-03-03', status: 'HD' },
      { user_id: u.id, date: '2026-03-04', status: 'PL' },
      { user_id: u.id, date: '2026-03-05', status: 'LWP' },
    ]);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.applied, 4);
    assert.equal(r.json.failed, 0);
    assert.ok(r.json.results.every((x) => x.ok), 'every id ok');
    // FD/HD → attendance_records; PL/LWP → an approved leave_request (NO ar row), tied to is_paid.
    assert.ok(await recIs(u.id, '2026-03-02', 'present'), 'FD → present record');
    assert.ok(await recIs(u.id, '2026-03-03', 'half_day'), 'HD → half_day record');
    assert.ok(await recIs(u.id, '2026-03-04', null), 'PL writes no attendance_records row');
    assert.ok(await recIs(u.id, '2026-03-05', null), 'LWP writes no attendance_records row');
    assert.ok(await leaveIs(u.id, '2026-03-04', 1, true), 'PL → one paid system leave_type');
    assert.ok(await leaveIs(u.id, '2026-03-05', 1, false), 'LWP → one unpaid system leave_type (Day-1.5 split)');
  });

  it('207 PARTIAL: valid ids commit while bad status + unknown user + out-of-scope fail individually', async (t) => {
    if (!ready) return t.skip(skipReason);
    const own = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const other = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNoWeeklyOff });
    const r = await adjust(tok('manager', fx.branchGeo), [
      { user_id: own.id, date: '2026-03-06', status: 'FD' },              // ok
      { user_id: own.id, date: '2026-03-07', status: 'NONSENSE' },        // invalid_status
      { user_id: '00000000-0000-0000-0000-0000000000aa', date: '2026-03-06', status: 'FD' }, // user_not_found
      { user_id: other.id, date: '2026-03-06', status: 'FD' },           // out_of_scope (other branch)
      { user_id: own.id, date: '2026-13-40', status: 'FD' },             // invalid_date
    ]);
    assert.equal(r.status, 207, JSON.stringify(r.json));
    assert.equal(r.json.applied, 1);
    assert.equal(r.json.failed, 4);
    assert.equal(r.json.results[0].ok, true);
    assert.equal(r.json.results[1].error, 'invalid_status');
    assert.equal(r.json.results[2].error, 'user_not_found');
    assert.equal(r.json.results[3].error, 'out_of_scope');
    assert.equal(r.json.results[4].error, 'invalid_date');
    // The ONLY committed write is the valid id; the out-of-scope user got NOTHING.
    assert.ok(await recIs(own.id, '2026-03-06', 'present'), 'valid id committed in the same txn');
    assert.equal(await recAt(other.id, '2026-03-06'), null, 'out-of-scope id wrote nothing');
  });

  it('FORCE-SCOPE: a bm crafted cross-branch user_id is rejected for THAT id (cannot widen scope)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const other = await mkUser({ branchId: fx.branchNoGeo, shiftId: fx.shiftNoWeeklyOff });
    // The bm is scoped to branchGeo; targeting a branchNoGeo employee must fail just that id.
    const r = await adjust(tok('manager', fx.branchGeo), [
      { user_id: other.id, date: '2026-03-08', status: 'LWP' },
    ]);
    assert.equal(r.status, 207, JSON.stringify(r.json));
    assert.equal(r.json.applied, 0);
    assert.equal(r.json.results[0].error, 'out_of_scope');
    assert.equal((await approvedLeaveAt(other.id, '2026-03-08')).length, 0, 'no leave marker leaked cross-branch');
  });

  it('IDEMPOTENT: re-Saving the SAME batch changes nothing (one row, one leave marker)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    const batch = [
      { user_id: u.id, date: '2026-03-09', status: 'FD' },
      { user_id: u.id, date: '2026-03-10', status: 'LWP' },
    ];
    assert.equal((await adjust(tok('admin', null), batch)).status, 200);
    // Wait for the FIRST save to COMMIT before the re-save reads it (else the 2nd request's req.db
    // could miss it and the upsert/delete-insert would not be exercised as a true re-run).
    assert.ok(await recIs(u.id, '2026-03-09', 'present'), 'first save committed');
    assert.ok(await leaveIs(u.id, '2026-03-10', 1, false), 'first save committed the LWP marker');
    assert.equal((await adjust(tok('admin', null), batch)).status, 200); // re-save
    // Still exactly ONE attendance_records row for the FD day; exactly ONE approved leave for the LWP day.
    const stable = await eventually(async () => {
      const recN = (await adminPool.query(
        'SELECT count(*)::int AS n FROM anvatrix.attendance_records WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=$3',
        [ids.tenant, u.id, '2026-03-09'])).rows[0].n;
      const lvN = (await approvedLeaveAt(u.id, '2026-03-10')).length;
      return recN === 1 && lvN === 1 ? { recN, lvN } : null;
    });
    assert.ok(stable, 're-save did not duplicate the record or the leave marker (exactly one each)');
  });

  it('RE-ADJUST flips a cell: LWP → FD clears the leave marker and writes the record', async (t) => {
    if (!ready) return t.skip(skipReason);
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    assert.equal((await adjust(tok('admin', null), [{ user_id: u.id, date: '2026-03-11', status: 'LWP' }])).status, 200);
    assert.ok(await leaveIs(u.id, '2026-03-11', 1, false), 'LWP marker present first');
    assert.equal((await adjust(tok('admin', null), [{ user_id: u.id, date: '2026-03-11', status: 'FD' }])).status, 200);
    assert.ok(await leaveIs(u.id, '2026-03-11', 0), 'flip to FD cleared the leave marker');
    assert.ok(await recIs(u.id, '2026-03-11', 'present'), 'flip to FD wrote the record');
  });

  // ── The L-DOMAIN-1 acceptance: adjust → a SUBSEQUENT Day-5 recompute reflects corrected days
  //    AND a PAY delta. Drives the SAME path the run uses: attendance.buildMusterSummary →
  //    services/payrollRun.computePayrollLine. A single all-percent Basic (balancing) head with
  //    statutory OFF isolates the delta to pure proration, so the net change is unambiguous.
  it('MONEY: bulk-adjust feeds a recompute with a PAY delta (absent→FD restores; FD→LWP docks)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const { buildMusterSummary } = require('../src/routes/attendance');
    const { computePayrollLine } = require('../src/services/payrollRun');

    const GROSS = 30000;
    const u = await mkUser({ branchId: fx.branchGeo, shiftId: fx.shiftNoWeeklyOff });
    // Salaried employee, statutory toggles off at the EMPLOYEE level too (clean proration delta).
    await adminPool.query(
      `UPDATE anvatrix.users SET monthly_salary=$2, salary_type='monthly', pf_applicable=FALSE, esi_applicable=FALSE,
              date_of_joining='2026-02-01' WHERE id=$1`,
      [u.id, GROSS]
    );
    const groupConfig = {
      daily_wage_basis: 'calendar_days',
      gross_wages_heads: [{ key: 'BASIC', name: 'Basic', calc_type: 'balancing', is_pf_wage: true, is_esi_wage: true }],
      pf_enabled: false, esi_enabled: false, pt_enabled: false, tds_enabled: false,
    };
    // A full elapsed calendar month (March 2026, 31 days; shiftNoWeeklyOff → no weekly-offs, no holidays
    // seeded for this fresh user) so calendar_days=working_days=31 and the ratio is exact.
    const FROM = '2026-03-01';
    const TO = '2026-03-31';
    const netFor = async () => {
      const muster = await buildMusterSummary(adminPool, ids.tenant, [fx.branchGeo], FROM, TO, u.id);
      const s = (muster.rows.find((r) => r.user_id === u.id) || {});
      const sum = s.summary || {};
      const line = computePayrollLine({
        employee: { monthly_salary: GROSS, pf_applicable: false, esi_applicable: false },
        groupConfig,
        attendance: {
          full_days: Number(sum.full) || 0,
          half_days: Number(sum.half) || 0,
          off_days: Number(sum.week_off) || 0,
          off_days_worked: s.off_days_worked || 0,
          paid_leave_days: Number(sum.paid_leave) || 0,
          unpaid_days: Number(sum.unpaid_leave) || 0,
          absent_days: Number(sum.absent) || 0,
          holiday_days: s.holiday_days || 0,
          calendar_days: s.calendar_days || 0,
          working_days: s.working_days || 0,
          overtime_minutes: s.overtime_minutes || 0,
          penalty_amount: s.late_fine_amount || 0,
        },
      });
      return { net: line.net_payable, unpaid: Number(sum.unpaid_leave) || 0, absent: Number(sum.absent) || 0 };
    };

    // Baseline: no records, no leave → every elapsed working day is A. Net is heavily docked.
    const base = await netFor();
    assert.ok(base.absent > 0, 'baseline has absent days');

    // (1) Fix two wrongly-absent days to FD → fewer absents AND a HIGHER net (pre-run cleanup).
    assert.equal((await adjust(tok('admin', null), [
      { user_id: u.id, date: '2026-03-02', status: 'FD' },
      { user_id: u.id, date: '2026-03-03', status: 'FD' },
    ])).status, 200);
    // The recompute reads COMMITTED state (adminPool) — wait for the FD writes to land first.
    assert.ok(await recIs(u.id, '2026-03-02', 'present') && await recIs(u.id, '2026-03-03', 'present'), 'FD fixes committed');
    const afterFix = await netFor();
    assert.equal(afterFix.absent, base.absent - 2, 'two absents corrected away');
    assert.ok(afterFix.net > base.net, `absent→FD must RAISE net (${base.net} → ${afterFix.net})`);

    // (2) Now mark one of those FD days as LWP → unpaid_days rises AND net DROPS vs the fixed state.
    //     This is the L-DOMAIN-1 marker: a recompute reads the Day-1.5 unpaid split, not ar.status.
    assert.equal((await adjust(tok('admin', null), [
      { user_id: u.id, date: '2026-03-02', status: 'LWP' },
    ])).status, 200);
    // Wait for the FD→LWP flip to commit: the record is cleared AND the unpaid marker materialised.
    assert.ok(await recIs(u.id, '2026-03-02', null) && await leaveIs(u.id, '2026-03-02', 1, false), 'LWP flip committed');
    const afterLwp = await netFor();
    assert.equal(afterLwp.unpaid, 1, 'the LWP marker is counted as one unpaid day');
    assert.ok(afterLwp.net < afterFix.net, `FD→LWP must DOCK net (${afterFix.net} → ${afterLwp.net})`);
    // Exact proration check: one LWP day off a 31-day calendar at ₹30000 ⇒ −(30000/31) vs the all-FD state.
    const perDay = Math.round((GROSS / 31) * 100) / 100;
    assert.ok(Math.abs((afterFix.net - afterLwp.net) - perDay) < 1, 'the docked amount ≈ one calendar-day of gross');
  });
});
