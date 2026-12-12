// ============================================================================
// Day 57 — attendance correction workflow endpoints (request → 2-tier approve → apply).
// Live Neon, zz21test- prefix, FK-safe teardown. SELF-SKIPS until attendance_corrections is
// migrated. Needs NODE_ENV=test (or `npm test`) so readLimiter is relaxed. Seeds via adminPool;
// drives via HTTP on an ephemeral app.listen.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { CORRECTION_EVENTS } = require('../src/services/notify');

const PREFIX = 'zz21test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const TZ = 'Asia/Kolkata';
const SKIP = 'attendance_corrections not migrated yet — run: npm run migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, brA: null, brB: null, shift: null };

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

// tenantContext COMMITs on the response 'finish' event — a chained follow-up request can race
// that commit. Poll (adminPool sees only committed rows) so a step never reads a half-committed write.
async function eventually(fn, tries = 60, gapMs = 20) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
  return null;
}
const corrSeen = (cid, status) => eventually(() => adminPool.query(
  status ? 'SELECT 1 FROM anvatrix.attendance_corrections WHERE id=$1 AND final_status=$2'
         : 'SELECT 1 FROM anvatrix.attendance_corrections WHERE id=$1',
  status ? [cid, status] : [cid]
).then((r) => r.rowCount > 0));

// A notification row for THIS correction (filter by payload.correction_id, NOT user_id — admins
// accumulate across tests in the shared tenant, so absolute counts are flaky). Polls because the
// in-app INSERT commits on res 'finish' AFTER the HTTP response resolves.
const notifSeen = (cid, eventType) => eventually(() => adminPool.query(
  `SELECT 1 FROM anvatrix.notifications WHERE tenant_id=$1 AND event_type=$2 AND payload->>'correction_id'=$3`,
  [ids.tenant, eventType, cid]
).then((r) => r.rowCount > 0));

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // notifications + device_tokens reference users → delete them FIRST or teardown FK-errors
  // (Day-59 correction hooks write notification rows for the recipients).
  for (const t of ['notifications', 'device_tokens', 'attendance_corrections', 'attendance_records', 'users', 'shifts', 'branches']) {
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like);
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch() {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude, timezone)
     VALUES ($1,$2,$3,12.97,77.59,$4) RETURNING id`,
    [ids.tenant, `${SLUG}-br${seq}`, `ZZ21${seq}`, TZ]
  )).rows[0].id;
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9210${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz21.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zz21.invalid`, token_version: 1 });
  return { id, token };
}

// A completed record (in 09:00 / out 17:00 local) `daysAgo` days back; returns {id, date}.
async function mkRecord(userId, daysAgo = 0) {
  const r = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at, status, worked_minutes)
     VALUES ($1,$2,$3,$4,
       ((now() AT TIME ZONE $5)::date - make_interval(days => $6)),
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '09:00') AT TIME ZONE $5,
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '17:00') AT TIME ZONE $5,
       'present', 420)
     RETURNING id::text AS id, to_char(attendance_date,'YYYY-MM-DD') AS date`,
    [ids.tenant, userId, ids.brA, ids.shift, TZ, daysAgo]
  )).rows[0];
  return { id: Number(r.id), date: r.date };
}

before(async () => {
  // Phase-4 Day-5 made `reason_category` a REQUIRED create field, so create-correction now INSERTs
  // that column. Gate on BOTH the table AND the column so the suite stays green on a DB that has not
  // yet run migrate-corrections-reason-category.sql (owner-run by hand).
  const tablePresent = (await adminPool.query("SELECT to_regclass('anvatrix.attendance_corrections') AS t")).rows[0].t != null;
  const colPresent = tablePresent && (await adminPool.query(
    "SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='attendance_corrections' AND column_name='reason_category'"
  )).rowCount > 0;
  ready = tablePresent && colPresent;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1,$2,$3,'{"correction_max_per_month":100}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ21 Corrections', `${SLUG}@zz21.invalid`]
  )).rows[0].id;
  ids.brA = await mkBranch();
  ids.brB = await mkBranch();
  ids.shift = (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time) VALUES ($1,$2,'09:00','18:00') RETURNING id`,
    [ids.tenant, `${SLUG}-shift`]
  )).rows[0].id;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

// future-safe corrected punch-out at HH:00 local on the record's own date.
const outAt = (date, hh) => `${date}T${String(hh).padStart(2, '0')}:00:00+05:30`;

describe('Day57 — attendance correction workflow', () => {
  it('happy path: request → branch approve → company approve → record corrected + recomputed (geo frozen)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1);
    // freeze the geo audit BEFORE (seed wrote none → set some so we can prove it's untouched).
    // break_minutes_actual=60: worked-hours subtract ONLY the ACTUAL tracked break (HRMS break
    // tracking decision) — not the shift's flat break — so the 480 assertion needs a real one.
    await adminPool.query(
      `UPDATE anvatrix.attendance_records
          SET punch_in_lat=11.1, punch_in_lng=22.2, punch_in_device_id='dev-x', break_minutes_actual=60
        WHERE id=$1`,
      [rec.id]
    );

    const reqRes = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'Left at 6pm, system logged 5' } });
    assert.equal(reqRes.status, 201, JSON.stringify(reqRes.json));
    const cid = reqRes.json.id;
    await corrSeen(cid); // the INSERT is committed before tier-1 reads it

    const bd = await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bmA.token, body: { decision: 'approve' } });
    assert.equal(bd.json.final_status, 'branch_approved', JSON.stringify(bd.json));
    await corrSeen(cid, 'branch_approved'); // tier-1 committed before tier-2 reads it

    const co = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
      { token: admin.token, body: { decision: 'approve' } });
    assert.equal(co.status, 200, JSON.stringify(co.json));
    assert.equal(co.json.final_status, 'applied');

    // wait for the apply UPDATE to commit, then assert the corrected record.
    const row = await eventually(() => adminPool.query(
      `SELECT is_corrected, worked_minutes, status, punch_in_lat::float8 AS lat, punch_in_device_id,
              to_char(punch_out_at AT TIME ZONE $2,'HH24:MI') AS out_local
         FROM anvatrix.attendance_records WHERE id=$1 AND is_corrected=TRUE`, [rec.id, TZ]
    ).then((r) => r.rows[0]));
    assert.ok(row, 'corrected record is visible');
    assert.equal(row.out_local, '18:00', 'punch_out_at moved to 18:00 local');
    assert.equal(row.worked_minutes, 480, '09:00→18:00 minus 60 break = 480');
    assert.equal(row.status, 'present', 'on-time → present');
    assert.equal(row.lat, 11.1, 'geo lat FROZEN'); // unchanged
    assert.equal(row.punch_in_device_id, 'dev-x', 'device id FROZEN');
  });

  it('a date outside the correction window → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const old = await mkRecord(emp.id, 30); // 30 days back > default 7
    const r = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: old.id, requested_punch_out_at: outAt(old.date, 18), reason_category: 'other', reason: 'too old' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'correction_window_exceeded');
  });

  it('a second OPEN request for the same record → 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const body = { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'first' };
    assert.equal((await api('POST', '/v1/attendance/correction-request', { token: emp.token, body })).status, 201);
    const dup = await api('POST', '/v1/attendance/correction-request', { token: emp.token, body });
    assert.equal(dup.status, 409);
    assert.equal(dup.json.error, 'open_correction_exists');
  });

  it('branch reject requires a note; with a note → branch_rejected', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const cid = (await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'left at six pm' } })).json.id;
    await corrSeen(cid);
    assert.equal((await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bmA.token, body: { decision: 'reject' } })).status, 400); // no note
    const ok = await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bmA.token, body: { decision: 'reject', note: 'No proof attached' } });
    assert.equal(ok.json.final_status, 'branch_rejected');
  });

  it('a manager of ANOTHER branch cannot decide → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmB = await mkUser({ role: 'manager', branchId: ids.brB });
    const rec = await mkRecord(emp.id, 1);
    const cid = (await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'left at six pm' } })).json.id;
    await corrSeen(cid);
    const r = await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bmB.token, body: { decision: 'approve' } });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'forbidden_branch');
  });

  it('company-decision on a still-pending correction → 409 invalid_state', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1);
    const cid = (await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'left at six pm' } })).json.id;
    await corrSeen(cid);
    const r = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
      { token: admin.token, body: { decision: 'approve' } }); // skipped tier 1
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'invalid_state');
  });

  it('not the record owner → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const other = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const r = await api('POST', '/v1/attendance/correction-request',
      { token: other.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'not mine' } });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'not_record_owner');
  });

  it('a late punch (in AFTER shift end) recomputes to ZERO overtime — no fabricated OT', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1); // shift 09:00–18:00
    // 60 min of ACTUAL tracked break — worked-hours subtract only actual breaks (HRMS decision),
    // so the "1 min − 60 break → 0 worked" assertion needs a real break on the record.
    await adminPool.query(
      'UPDATE anvatrix.attendance_records SET break_minutes_actual=60 WHERE id=$1', [rec.id]
    );
    // Correct to a 9:25 PM → 9:26 PM punch (the exact "2h56m OT for a 1-min punch" bug Vipin hit).
    const cid = (await api('POST', '/v1/attendance/correction-request', {
      token: emp.token,
      body: {
        attendance_record_id: rec.id,
        requested_punch_in_at: `${rec.date}T21:25:00+05:30`,
        requested_punch_out_at: `${rec.date}T21:26:00+05:30`,
        reason_category: 'other', reason: 'fixing a wrong-night punch',
      },
    })).json.id;
    await corrSeen(cid);
    assert.equal((await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bmA.token, body: { decision: 'approve' } })).json.final_status, 'branch_approved');
    await corrSeen(cid, 'branch_approved');
    assert.equal((await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
      { token: admin.token, body: { decision: 'approve' } })).status, 200);
    const row = await eventually(() => adminPool.query(
      'SELECT overtime_minutes, worked_minutes FROM anvatrix.attendance_records WHERE id=$1 AND is_corrected=TRUE', [rec.id]
    ).then((r) => r.rows[0]));
    assert.ok(row, 'corrected record visible');
    assert.equal(row.overtime_minutes, 0, 'a 1-min late punch must NOT fabricate overtime');
    assert.equal(row.worked_minutes, 0, '1 min − 60 break → 0 worked');
  });

  it('in-only correction on a punch-out-less day → 422 (V2 §3.5 guard)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    await adminPool.query(
      "UPDATE anvatrix.attendance_records SET punch_out_at = NULL, status = 'missing_punch_out', worked_minutes = 0 WHERE id = $1",
      [rec.id]
    );
    const r = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token,
      body: { attendance_record_id: rec.id, requested_punch_in_at: `${rec.date}T09:30:00+05:30`, reason_category: 'forgot_punch' },
    });
    assert.equal(r.status, 422, JSON.stringify(r.json));
    assert.equal(r.json.error, 'punch_out_required_for_missing_punch_out');
  });

  it('generated-absent row (no punch-in): correction must supply BOTH times → 422 (L13 guard)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    // Slice-D shape: an auto-generated absent row carries NO punches at all.
    await adminPool.query(
      "UPDATE anvatrix.attendance_records SET punch_in_at = NULL, punch_out_at = NULL, status = 'absent', worked_minutes = 0 WHERE id = $1",
      [rec.id]
    );
    const outOnly = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token,
      body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'forgot_punch' },
    });
    assert.equal(outOnly.status, 422, JSON.stringify(outOnly.json));
    assert.equal(outOnly.json.error, 'both_punches_required_for_generated_absent');
    const both = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token,
      body: {
        attendance_record_id: rec.id,
        requested_punch_in_at: `${rec.date}T09:00:00+05:30`,
        requested_punch_out_at: outAt(rec.date, 18),
        reason_category: 'forgot_punch',
      },
    });
    assert.equal(both.status, 201, JSON.stringify(both.json));
  });

  it('SoD (§2.0 hotfix): the requester cannot company-decide their OWN correction — single or bulk', async (t) => {
    if (!ready) return t.skip(SKIP);
    const reqAdmin = await mkUser({ role: 'admin', branchId: ids.brA }); // requester AND would-be final approver
    const bm = await mkUser({ role: 'manager', branchId: ids.brA });
    const otherAdmin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(reqAdmin.id, 1);
    const cid = (await api('POST', '/v1/attendance/correction-request', {
      token: reqAdmin.token,
      body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'wrong_time' },
    })).json.id;
    await corrSeen(cid);
    assert.equal((await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
      { token: bm.token, body: { decision: 'approve' } })).json.final_status, 'branch_approved');
    await corrSeen(cid, 'branch_approved');

    const self = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
      { token: reqAdmin.token, body: { decision: 'approve' } });
    assert.equal(self.status, 403, JSON.stringify(self.json));
    assert.equal(self.json.error, 'cannot_decide_own_request');

    const bulkSelf = await api('POST', '/v1/attendance/corrections/bulk/company-decision',
      { token: reqAdmin.token, body: { ids: [cid], decision: 'approve' } });
    assert.equal(bulkSelf.json.results[0].error, 'cannot_decide_own_request', JSON.stringify(bulkSelf.json));

    // …while a DIFFERENT admin still applies it (the guard blocks only the requester).
    const other = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
      { token: otherAdmin.token, body: { decision: 'approve' } });
    assert.equal(other.status, 200, JSON.stringify(other.json));
    assert.equal(other.json.final_status, 'applied');
  });

  it('L2 bridge: correction approved AFTER the run is finalized → employee_arrears for the day wage', async (t) => {
    if (!ready) return t.skip(SKIP);
    const hasArrears = (await adminPool.query(
      "SELECT to_regclass('anvatrix.employee_arrears') IS NOT NULL AS e"
    )).rows[0].e;
    if (!hasArrears) return t.skip('employee_arrears not migrated');

    const emp = await mkUser({ branchId: ids.brA });
    const bm = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 2);
    // the day is an unpaid missing_punch_out inside an already-FINALIZED run
    await adminPool.query(
      "UPDATE anvatrix.attendance_records SET punch_out_at = NULL, status = 'missing_punch_out', worked_minutes = 0 WHERE id = $1",
      [rec.id]
    );
    const runId = (await adminPool.query(
      `INSERT INTO anvatrix.payroll_runs (tenant_id, period_start, period_end, status)
       VALUES ($1, date_trunc('month', $2::date)::date,
               (date_trunc('month', $2::date) + interval '1 month - 1 day')::date, 'finalized')
       RETURNING id`,
      [ids.tenant, rec.date]
    )).rows[0].id;
    await adminPool.query(
      `INSERT INTO anvatrix.payroll_run_lines (tenant_id, run_id, user_id, daily_wage, earned_wages, paid_days)
       VALUES ($1, $2, $3, 1000, 20000, 20)`,
      [ids.tenant, runId, emp.id]
    );
    try {
      const cid = (await api('POST', '/v1/attendance/correction-request', {
        token: emp.token,
        body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'forgot_punch' },
      })).json.id;
      await corrSeen(cid);
      assert.equal((await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`,
        { token: bm.token, body: { decision: 'approve' } })).json.final_status, 'branch_approved');
      await corrSeen(cid, 'branch_approved');
      const co = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`,
        { token: admin.token, body: { decision: 'approve' } });
      assert.equal(co.status, 200, JSON.stringify(co.json));

      const arr = await eventually(() => adminPool.query(
        'SELECT amount_created::float8 AS amt, reason FROM anvatrix.employee_arrears WHERE tenant_id = $1 AND user_id = $2',
        [ids.tenant, emp.id]
      ).then((r) => (r.rowCount === 1 ? r.rows[0] : undefined)));
      assert.ok(arr, 'exactly one bridged arrears row');
      assert.equal(arr.amt, 1000, 'delta 1 day × the frozen line daily_wage');
      assert.match(arr.reason, /^attendance-correction:/, 'idempotency marker present');
    } finally {
      await adminPool.query('DELETE FROM anvatrix.employee_arrears WHERE tenant_id = $1 AND user_id = $2', [ids.tenant, emp.id]);
      await adminPool.query('DELETE FROM anvatrix.payroll_run_lines WHERE run_id = $1', [runId]);
      await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id = $1', [runId]);
    }
  });

  it('the monthly cap → 429 on the over-limit request', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query(`UPDATE anvatrix.tenants SET settings = jsonb_set(settings,'{correction_max_per_month}','1') WHERE id=$1`, [ids.tenant]);
    const empCap = await mkUser({ branchId: ids.brA });
    const r1 = await mkRecord(empCap.id, 1);
    const r2 = await mkRecord(empCap.id, 2);
    assert.equal((await api('POST', '/v1/attendance/correction-request',
      { token: empCap.token, body: { attendance_record_id: r1.id, requested_punch_out_at: outAt(r1.date, 18), reason_category: 'other', reason: 'one' } })).status, 201);
    const over = await api('POST', '/v1/attendance/correction-request',
      { token: empCap.token, body: { attendance_record_id: r2.id, requested_punch_out_at: outAt(r2.date, 18), reason_category: 'other', reason: 'two' } });
    assert.equal(over.status, 429);
    assert.equal(over.json.error, 'correction_limit_reached');
    await adminPool.query(`UPDATE anvatrix.tenants SET settings = jsonb_set(settings,'{correction_max_per_month}','100') WHERE id=$1`, [ids.tenant]);
  });
});

// ── Day 60 — Sprint-12 close-out coverage (net-new; the existing 9 cover happy/window/cap/dup) ──
describe('Day60 — corrections coverage', () => {
  it('the final_status CHECK no longer accepts the dropped company_approved', async (t) => {
    if (!ready) return t.skip(SKIP);
    const def = (await adminPool.query(
      `SELECT pg_get_constraintdef(oid) AS d FROM pg_constraint
        WHERE conname = 'attendance_corrections_final_status_check'`
    )).rows[0];
    assert.ok(def, 'the final_status CHECK exists');
    assert.ok(!/company_approved/.test(def.d),
      'drop migration must have run — CHECK still lists company_approved');
  });

  it('re-submit after a branch rejection → 201 with a NEW id (terminal drops out of the open guard)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA }); // fresh user → cap starts at 0
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const body = { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'left at 6' };

    const first = await api('POST', '/v1/attendance/correction-request', { token: emp.token, body });
    assert.equal(first.status, 201, JSON.stringify(first.json));
    const cid1 = first.json.id;
    await corrSeen(cid1);

    const rej = await api('POST', `/v1/attendance/corrections/${cid1}/branch-decision`,
      { token: bmA.token, body: { decision: 'reject', note: 'wrong time' } });
    assert.equal(rej.json.final_status, 'branch_rejected', JSON.stringify(rej.json));
    await corrSeen(cid1, 'branch_rejected');

    const second = await api('POST', '/v1/attendance/correction-request', { token: emp.token, body });
    assert.equal(second.status, 201, JSON.stringify(second.json));
    assert.notEqual(second.json.id, cid1, 'a re-submit creates a NEW correction row');

    // both the rejected + the re-filed row count toward the cap (locked shipped behavior).
    const me = await api('GET', '/v1/attendance/corrections/me', { token: emp.token });
    assert.equal(me.json.cap.used, 2, 'rejected requests count toward the monthly cap');
  });

  it('window boundary: a record at the edge is accepted, one day older is rejected (+ oldest_allowed)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const inEdge = await mkRecord(emp.id, 7); // default window 7 → inclusive boundary
    const ok = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: inEdge.id, requested_punch_out_at: outAt(inEdge.date, 18), reason_category: 'other', reason: 'edge in' } });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));

    const emp2 = await mkUser({ branchId: ids.brA });
    const outEdge = await mkRecord(emp2.id, 8); // one past the window
    const bad = await api('POST', '/v1/attendance/correction-request',
      { token: emp2.token, body: { attendance_record_id: outEdge.id, requested_punch_out_at: outAt(outEdge.date, 18), reason_category: 'other', reason: 'edge out' } });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'correction_window_exceeded');
    assert.ok(bad.json.oldest_allowed, 'the 400 body carries oldest_allowed (the dialog reads it)');
  });

  it('GET /corrections/:id — authz matrix (exact status + error strings)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const other = await mkUser({ branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1);
    const made = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'mine' } });
    assert.equal(made.status, 201);
    const cid = made.json.id;
    await corrSeen(cid);

    const bad = await api('GET', '/v1/attendance/corrections/not-a-uuid', { token: emp.token });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'invalid_id');

    const foreign = await api('GET', `/v1/attendance/corrections/${cid}`, { token: other.token });
    assert.equal(foreign.status, 404);
    assert.equal(foreign.json.error, 'correction_not_found');

    const own = await api('GET', `/v1/attendance/corrections/${cid}`, { token: emp.token });
    assert.equal(own.status, 200, JSON.stringify(own.json));
    assert.equal(own.json.id, cid);

    const byAdmin = await api('GET', `/v1/attendance/corrections/${cid}`, { token: admin.token });
    assert.equal(byAdmin.status, 200);
    assert.equal(byAdmin.json.id, cid);
  });

  it('GET /corrections — no-branch manager → 400 no_branch_assigned; else only own-branch rows', async (t) => {
    if (!ready) return t.skip(SKIP);
    const noBranchMgr = await mkUser({ role: 'manager' }); // branch_id null
    const r = await api('GET', '/v1/attendance/corrections', { token: noBranchMgr.token });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');

    // a brB correction must be ABSENT from a brA manager's queue.
    const empB = await mkUser({ branchId: ids.brB });
    const recB = await mkRecord(empB.id, 1);
    await adminPool.query('UPDATE anvatrix.attendance_records SET branch_id=$2 WHERE id=$1', [recB.id, ids.brB]);
    const madeB = await api('POST', '/v1/attendance/correction-request',
      { token: empB.token, body: { attendance_record_id: recB.id, requested_punch_out_at: outAt(recB.date, 18), reason_category: 'other', reason: 'brB' } });
    assert.equal(madeB.status, 201, JSON.stringify(madeB.json));
    const cidB = madeB.json.id;
    await corrSeen(cidB);

    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const queue = await api('GET', '/v1/attendance/corrections', { token: bmA.token });
    assert.equal(queue.status, 200);
    assert.ok(!queue.json.corrections.some((c) => c.id === cidB), 'a brA manager never sees a brB correction');
  });

  it('notification fan-out: a request notifies admins; the apply notifies the employee', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1);
    const made = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'notif' } });
    assert.equal(made.status, 201);
    const cid = made.json.id;
    assert.ok(await notifSeen(cid, CORRECTION_EVENTS.requested), 'request wrote a correction_requested row');
    await corrSeen(cid);

    await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`, { token: bmA.token, body: { decision: 'approve' } });
    await corrSeen(cid, 'branch_approved');
    await api('POST', `/v1/attendance/corrections/${cid}/company-decision`, { token: admin.token, body: { decision: 'approve' } });

    assert.ok(await notifSeen(cid, CORRECTION_EVENTS.decided), 'apply wrote a correction_decided row');
  });

  it('double-Approve at the branch tier → 409 invalid_state (CAS replay-safety)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const made = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'cas' } });
    const cid = made.json.id;
    await corrSeen(cid);

    const okd = await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`, { token: bmA.token, body: { decision: 'approve' } });
    assert.equal(okd.json.final_status, 'branch_approved');
    await corrSeen(cid, 'branch_approved');

    const replay = await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`, { token: bmA.token, body: { decision: 'approve' } });
    assert.equal(replay.status, 409);
    assert.equal(replay.json.error, 'invalid_state');
  });

  it('null-shift apply → late_minutes=0, status=present (GREATEST(0,NULL)=0; no NULL write)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const rec = await mkRecord(emp.id, 1);
    await adminPool.query('UPDATE anvatrix.attendance_records SET shift_id=NULL WHERE id=$1', [rec.id]);

    const made = await api('POST', '/v1/attendance/correction-request',
      { token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other', reason: 'no shift' } });
    const cid = made.json.id;
    await corrSeen(cid);
    await api('POST', `/v1/attendance/corrections/${cid}/branch-decision`, { token: bmA.token, body: { decision: 'approve' } });
    await corrSeen(cid, 'branch_approved');
    const co = await api('POST', `/v1/attendance/corrections/${cid}/company-decision`, { token: admin.token, body: { decision: 'approve' } });
    assert.equal(co.json.final_status, 'applied', JSON.stringify(co.json));

    const row = await eventually(() => adminPool.query(
      `SELECT late_minutes, overtime_minutes, status FROM anvatrix.attendance_records WHERE id=$1 AND is_corrected=TRUE`,
      [rec.id]
    ).then((r) => r.rows[0]));
    assert.ok(row, 'corrected record is visible');
    assert.equal(row.late_minutes, 0, 'GREATEST(0,NULL)=0 → late_minutes 0, never NULL');
    assert.equal(row.overtime_minutes, 0);
    assert.equal(row.status, 'present');
  });
});
