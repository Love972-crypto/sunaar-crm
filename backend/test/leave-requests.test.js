// ============================================================================
// Day 62 — leave request → approval lifecycle. Live Neon, zz62test- prefix, FK-safe teardown.
// SELF-SKIPS until migrate-leave-tables.sql + migrate:rls have run. Drives via HTTP on /v1/leave.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { LEAVE_EVENTS } = require('../src/services/notify');

const PREFIX = 'zz62test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'leave tables not migrated — run migrate-leave-tables.sql + migrate:rls';

let ready = false;
let assignmentsReady = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, branch: null, shift: null, weekendShift: null };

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

async function eventually(fn, tries = 60, gap = 20) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gap)); }
  return null;
}
const reqSeen = (rid, status) => eventually(() => adminPool.query(
  status ? 'SELECT 1 FROM anvatrix.leave_requests WHERE id=$1 AND status=$2'
         : 'SELECT 1 FROM anvatrix.leave_requests WHERE id=$1',
  status ? [rid, status] : [rid]
).then((r) => r.rowCount > 0));
const notifSeen = (rid, ev) => eventually(() => adminPool.query(
  `SELECT 1 FROM anvatrix.notifications WHERE tenant_id=$1 AND event_type=$2 AND payload->>'leave_request_id'=$3`,
  [ids.tenant, ev, rid]
).then((r) => r.rowCount > 0));

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['notifications', 'leave_requests', 'leave_balances',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'attendance_records',
    'users', 'shifts', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId, reportingTo, joining = '2024-01-01', gender } = {}) {
  seq += 1;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash,
       is_email_verified, is_active, reporting_to_user_id, date_of_joining, gender)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE,$8,$9,$10) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9620${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz62.invalid`, FAKE_HASH, reportingTo ?? null, joining, gender ?? null]
  )).rows[0].id;
  if (assignmentsReady && role !== 'super_admin') {
    await adminPool.query(
      `INSERT INTO anvatrix.employee_leave_assignments
         (tenant_id,user_id,leave_type_id,effective_from,entitlement_amount,
          accrual_pattern,accrual_every_n_present_days,is_flexible_off,assignment_source)
       SELECT $1,$2,lt.id,'1900-01-01',
              CASE WHEN lt.accrual_pattern='monthly' THEN ROUND(lt.default_annual_quota/12.0,2)
                   WHEN lt.accrual_pattern IN ('per_present_days','on_earn') THEN 1
                   ELSE lt.default_annual_quota END,
              lt.accrual_pattern,lt.accrual_every_n_present_days,lt.is_flexible_off,'system'
         FROM anvatrix.leave_types lt
        WHERE lt.tenant_id=$1 AND lt.is_active AND lt.key NOT LIKE 'SYS\_%'`,
      [ids.tenant, userId]
    );
  }
  return userId;
}
function token(id, { role = 'user', branchId } = {}) {
  return signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: 'u', email: 'u@zz62.invalid', token_version: 1 });
}
async function mkLeaveType(key, quota, pattern, { gender, minService = 0 } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, accrual_pattern, gender_restriction, min_service_months)
     VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
    [ids.tenant, key, `${key} leave`, quota, pattern, gender ?? null, minService]
  )).rows[0].id;
}
const mkHoliday = (date) => adminPool.query(
  "INSERT INTO anvatrix.holidays (tenant_id, branch_id, date, name) VALUES ($1, NULL, $2, 'Test Holiday')",
  [ids.tenant, date]
);

const T = {};
before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.leave_requests') AS t")).rows[0].t != null;
  assignmentsReady = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS ready"
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings) VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ62 Leave', `${SLUG}@zz62.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ','Asia/Kolkata') RETURNING id`,
    [ids.tenant, `${SLUG}-hq`]
  )).rows[0].id;
  // weekly_off_days = '{}' → every day is a working day (keeps total_days math simple in tests).
  ids.shift = (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days) VALUES ($1,$2,'09:00','18:00','{}') RETURNING id`,
    [ids.tenant, `${SLUG}-shift`]
  )).rows[0].id;
  // Day-65 fixtures: a SECOND shift with Sat+Sun off (Postgres DOW 0=Sun, 6=Sat). Do NOT mutate
  // ids.shift ('{}') — the 10 existing tests rely on its no-weekly-off math. sweep() deletes
  // 'shifts' by tenant, so this row is torn down with the rest.
  ids.weekendShift = (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days) VALUES ($1,$2,'09:00','18:00','{0,6}') RETURNING id`,
    [ids.tenant, `${SLUG}-wkshift`]
  )).rows[0].id;
  T.cl = await mkLeaveType('CL', 12, 'annual');
  T.ml = await mkLeaveType('ML', 182, 'on_join', { gender: 'female' });
  T.svc = await mkLeaveType('SVC', 10, 'annual', { minService: 6 });
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (ready) await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

// emp with shift + branch + a reporting manager; returns {emp, empTok, mgr, mgrTok}.
async function team({ joining = '2024-01-01', gender } = {}) {
  const mgr = await mkUser({ role: 'manager', branchId: ids.branch });
  const emp = await mkUser({ branchId: ids.branch, reportingTo: mgr, joining, gender });
  // give emp the no-weekly-off shift
  await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [emp, ids.shift]);
  return { emp, empTok: token(emp), mgr, mgrTok: token(mgr, { role: 'manager', branchId: ids.branch }) };
}
const reqBody = (over = {}) => ({ leave_type_id: T.cl, from_date: '2026-06-15', to_date: '2026-06-17', reason: 'trip', ...over });

describe('Day62 — leave request lifecycle', () => {
  it('request lazy-provisions the annual balance (CL) → 201; approve deducts used', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, empTok, mgrTok } = await team();
    const r = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.total_days, 3);
    const rid = r.json.id;
    await reqSeen(rid);
    assert.ok(await notifSeen(rid, LEAVE_EVENTS.requested), 'manager notified');

    const dec = await api('POST', `/v1/leave/requests/${rid}/decide`, { token: mgrTok, body: { decision: 'approve' } });
    assert.equal(dec.status, 200, JSON.stringify(dec.json));
    assert.equal(dec.json.status, 'approved');
    // The decide txn COMMITs on the response 'finish' event (tenantContext.settle), which can
    // land AFTER fetch() resolves — poll the committed balance rather than racing the commit.
    await reqSeen(rid, 'approved');
    const bal = await eventually(() => adminPool.query(
      `SELECT used, closing FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`,
      [ids.tenant, emp, T.cl]
    ).then((r) => (Number(r.rows[0]?.used) === 3 ? r.rows[0] : null)));
    assert.ok(bal, 'balance reflects the committed deduction');
    assert.equal(Number(bal.used), 3, 'used += total_days on approve');
    assert.equal(Number(bal.closing), 9, '12 quota - 3 used');
  });

  it('insufficient balance → 422 with available + requested', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team();
    const r = await api('POST', '/v1/leave/requests',
      { token: empTok, body: reqBody({ from_date: '2026-06-01', to_date: '2026-06-15' }) }); // 15 > CL 12
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'insufficient_balance');
    assert.equal(r.json.available, 12);
    assert.equal(r.json.requested, 15);
  });

  it('overlapping pending request → 409 leave_overlap', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team();
    assert.equal((await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody() })).status, 201);
    const dup = await api('POST', '/v1/leave/requests',
      { token: empTok, body: reqBody({ from_date: '2026-06-16', to_date: '2026-06-18' }) });
    assert.equal(dup.status, 409);
    assert.equal(dup.json.error, 'leave_overlap');
  });

  it('a request spanning the FY boundary → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team();
    const r = await api('POST', '/v1/leave/requests',
      { token: empTok, body: reqBody({ from_date: '2026-03-30', to_date: '2026-04-02' }) });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'leave_spans_fy_boundary');
  });

  it('half-day → total_days 0.5; half-day on a holiday → 422 no_working_days', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team();
    const half = await api('POST', '/v1/leave/requests',
      { token: empTok, body: reqBody({ from_date: '2026-06-20', to_date: '2026-06-20', is_half_day: true, half_day_session: 'AM' }) });
    assert.equal(half.status, 201, JSON.stringify(half.json));
    assert.equal(half.json.total_days, 0.5);

    await mkHoliday('2026-06-21');
    const onHol = await api('POST', '/v1/leave/requests',
      { token: empTok, body: reqBody({ from_date: '2026-06-21', to_date: '2026-06-21', is_half_day: true, half_day_session: 'PM' }) });
    assert.equal(onHol.status, 422);
    assert.equal(onHol.json.error, 'no_working_days');
  });

  it('maternity gating: gender unknown → 422; female → 201 (on_join lazy-provision)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team(); // gender null
    const unknown = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody({ leave_type_id: T.ml }) });
    assert.equal(unknown.status, 422);
    assert.equal(unknown.json.error, 'gender_unknown');

    const f = await team({ gender: 'female' });
    const ok = await api('POST', '/v1/leave/requests', { token: f.empTok, body: reqBody({ leave_type_id: T.ml }) });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
  });

  it('min-service not met → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok } = await team({ joining: '2026-06-01' }); // ~2 weeks before the leave
    const r = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody({ leave_type_id: T.svc }) });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'min_service_not_met');
  });

  it('a manager cannot approve their OWN leave → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { mgr, mgrTok } = await team();
    await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [mgr, ids.shift]);
    const r = await api('POST', '/v1/leave/requests', { token: mgrTok, body: reqBody() });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    const dec = await api('POST', `/v1/leave/requests/${r.json.id}/decide`, { token: mgrTok, body: { decision: 'approve' } });
    assert.equal(dec.status, 403);
    assert.equal(dec.json.error, 'cannot_approve_own_request');
  });

  it('cancel: approved → re-credits used; pending → withdrawn (no balance change)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, empTok, mgrTok } = await team();
    // approve then cancel → used back to 0
    const a = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody() });
    await reqSeen(a.json.id);
    await api('POST', `/v1/leave/requests/${a.json.id}/decide`, { token: mgrTok, body: { decision: 'approve' } });
    await reqSeen(a.json.id, 'approved');
    const cancel = await api('POST', `/v1/leave/requests/${a.json.id}/cancel`, { token: empTok });
    assert.equal(cancel.json.status, 'cancelled', JSON.stringify(cancel.json));
    // The cancel txn (status='cancelled' + used re-credit) COMMITs on the response 'finish' event,
    // which can land after fetch() resolves — poll the committed re-credit, don't race the commit.
    await reqSeen(a.json.id, 'cancelled');
    const recredited = await eventually(() => adminPool.query(
      `SELECT used FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`, [ids.tenant, emp, T.cl]
    ).then((r) => (Number(r.rows[0]?.used) === 0 ? r.rows[0] : null)));
    assert.ok(recredited, 'used re-credited on cancel-of-approved');

    // a fresh pending request → withdraw (no deduction ever happened)
    const p = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody({ from_date: '2026-07-10', to_date: '2026-07-11' }) });
    const w = await api('POST', `/v1/leave/requests/${p.json.id}/cancel`, { token: empTok });
    assert.equal(w.json.status, 'withdrawn');
  });

  it('GET /requests/:id — requester + approver see it (with type name); a stranger 404s', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { empTok, mgrTok } = await team();
    const r = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody() });
    const rid = r.json.id;
    await reqSeen(rid);

    const own = await api('GET', `/v1/leave/requests/${rid}`, { token: empTok });
    assert.equal(own.status, 200, JSON.stringify(own.json));
    assert.equal(own.json.id, rid);
    assert.equal(own.json.leave_type_key, 'CL'); // the leave_types JOIN resolves the name

    const mgr = await api('GET', `/v1/leave/requests/${rid}`, { token: mgrTok });
    assert.equal(mgr.status, 200, 'the routed approver can read it');

    const stranger = await mkUser({ branchId: ids.branch }); // not the requester, not the approver
    const s = await api('GET', `/v1/leave/requests/${rid}`, { token: token(stranger) });
    assert.equal(s.status, 404, 'an unrelated user gets 404, not a leak');
  });

  // ── Day 65 — net-new coverage ──────────────────────────────────────────────────
  it('T1 total_days excludes weekly-off + holiday (weekend shift, Fri holiday) → 2', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Emp on the Sat/Sun-off shift; CL (annual → lazy-provisions full quota, so total_days is the
    // thing under test, not the balance). EL would lazy-provision accrued=0 → 422 before this.
    const emp = await mkUser({ branchId: ids.branch });
    await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [emp, ids.weekendShift]);
    await mkHoliday('2026-06-19'); // a Friday — a WORKING day but a company holiday
    // 2026-06-18 Thu, 19 Fri(holiday), 20 Sat(off), 21 Sun(off), 22 Mon → only Thu+Mon count.
    const r = await api('POST', '/v1/leave/requests',
      { token: token(emp), body: { leave_type_id: T.cl, from_date: '2026-06-18', to_date: '2026-06-22', reason: 'trip' } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.total_days, 2, 'Thu-18 + Mon-22 only; Fri=holiday, Sat/Sun=weekly_off');
  });

  it('a male user requesting a female-only type → 422 gender_mismatch', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.branch, gender: 'male' });
    await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [emp, ids.shift]);
    const r = await api('POST', '/v1/leave/requests', { token: token(emp), body: reqBody({ leave_type_id: T.ml }) });
    assert.equal(r.status, 422, JSON.stringify(r.json));
    assert.equal(r.json.error, 'gender_mismatch'); // distinct from gender_unknown (null-gender user)
  });

  it('T3 GET /balance/summary — admin sees rows; user 403; manager scoped; null-branch 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    // A known active employee with a lazily-provisioned CL balance (file a request → provisions it).
    const { emp, empTok } = await team();
    const fileR = await api('POST', '/v1/leave/requests', { token: empTok, body: reqBody({ from_date: '2026-08-03', to_date: '2026-08-04' }) });
    assert.equal(fileR.status, 201, JSON.stringify(fileR.json));
    await reqSeen(fileR.json.id);

    // (a) admin (tenant-wide) → 200, the known emp×CL row present with numeric fields + pending_days.
    const admin = await mkUser({ role: 'admin', branchId: ids.branch });
    const adminTok = token(admin, { role: 'admin', branchId: ids.branch });
    const sum = await api('GET', '/v1/leave/balance/summary', { token: adminTok });
    assert.equal(sum.status, 200, JSON.stringify(sum.json));
    const mine = sum.json.rows.find((x) => x.user_id === emp && x.leave_type_key === 'CL');
    assert.ok(mine, 'the known employee×CL appears in the admin report');
    for (const k of ['accrued', 'used', 'available', 'pending_days']) {
      assert.equal(typeof Number(mine[k]), 'number');
      assert.ok(Number.isFinite(Number(mine[k])), `${k} is numeric`);
    }
    assert.ok(Number(mine.pending_days) >= 2, 'the 2-day pending request shows as exposure');

    // (b) a plain user token → 403 (requireRole gate).
    const plain = await api('GET', '/v1/leave/balance/summary', { token: empTok });
    assert.equal(plain.status, 403);

    // (c) a manager with a branch → 200, scoped to their branch: an employee in a DIFFERENT
    // branch must be ABSENT from the rows.
    const otherBranch = (await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'BR2','Asia/Kolkata') RETURNING id`,
      [ids.tenant, `${SLUG}-br2`]
    )).rows[0].id;
    const otherEmp = await mkUser({ branchId: otherBranch });
    const bm = await mkUser({ role: 'manager', branchId: ids.branch });
    const bmTok = token(bm, { role: 'manager', branchId: ids.branch });
    const scoped = await api('GET', '/v1/leave/balance/summary', { token: bmTok });
    assert.equal(scoped.status, 200, JSON.stringify(scoped.json));
    assert.ok(scoped.json.rows.some((x) => x.user_id === emp), 'own-branch employee present');
    assert.ok(!scoped.json.rows.some((x) => x.user_id === otherEmp), 'a different-branch employee is excluded');

    // (d) a manager with NO branch → 400 no_branch_assigned.
    const bmNull = await mkUser({ role: 'manager' }); // branch_id null
    const nullTok = token(bmNull, { role: 'manager' }); // branchId null in the JWT too
    const noBranch = await api('GET', '/v1/leave/balance/summary', { token: nullTok });
    assert.equal(noBranch.status, 400);
    assert.equal(noBranch.json.error, 'no_branch_assigned');
    // NOTE: cross-tenant isolation is not asserted here — this harness provisions a single tenant.
    // RLS (req.db) + the role/branch scoping above cover the in-tenant exposure; a 2-tenant leak
    // test would need a second tenant the harness doesn't create.
  });

  it('T4 absent_days = elapsed working days with no record, excl. holiday + approved leave', async (t) => {
    if (!ready) return t.skip(SKIP);
    // A fully-PAST month (run date 2026-06-10) so every working day is elapsed → date-robust.
    const MONTH = '2026-04'; // April 2026: 30 days, 22 weekdays (Mon–Fri)
    const weekdayCount = (() => {
      let n = 0;
      for (let day = 1; day <= 30; day += 1) {
        const w = new Date(Date.UTC(2026, 3, day)).getUTCDay(); // 0=Sun..6=Sat
        if (w >= 1 && w <= 5) n += 1;
      }
      return n;
    })();
    assert.equal(weekdayCount, 22, 'sanity: April 2026 has 22 weekdays');

    const emp = await mkUser({ branchId: ids.branch }); // branch TZ = Asia/Kolkata
    await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [emp, ids.weekendShift]); // Sat/Sun off
    await mkHoliday('2026-04-08'); // a Wednesday — a working day, one fewer absent
    // ONE approved full-day leave covering a weekday (2026-04-15 Wed) — inserted directly.
    await adminPool.query(
      `INSERT INTO anvatrix.leave_requests
         (tenant_id, user_id, leave_type_id, from_date, to_date, is_half_day, total_days, status, approved_at)
       VALUES ($1,$2,$3,'2026-04-15','2026-04-15',FALSE,1,'approved',now())`,
      [ids.tenant, emp, T.cl]
    );
    // No attendance rows seeded → every OTHER weekday is absent.

    const me = await api('GET', `/v1/attendance/me?month=${MONTH}`, { token: token(emp) });
    assert.equal(me.status, 200, JSON.stringify(me.json));
    assert.equal(me.json.summary.holiday_days, 1, 'exactly the one seeded April holiday applies');
    // weekday working days − 1 holiday − 1 approved-leave day = 22 − 1 − 1 = 20. The value being
    // weekdayCount−2 proves BOTH the holiday and the leave day were excluded (else it would be
    // higher — every working day with no record is absent).
    assert.equal(me.json.summary.absent_days, weekdayCount - 2, 'holiday + leave day excluded from absent');
    assert.equal(me.json.summary.absent_days, 20);
  });

  it('T5 absent_days counts an auto-closed forgotten-punch-out (status=missing_punch_out) row, not a present one', async (t) => {
    if (!ready) return t.skip(SKIP);
    // April 2026 (fully past): 22 weekdays. Seed a SWEPT forgotten-punch-out row (punch_in, NO
    // punch_out, status='missing_punch_out') on a working Monday + a normal PRESENT day on the Tuesday.
    const emp = await mkUser({ branchId: ids.branch });
    await adminPool.query('UPDATE anvatrix.users SET shift_id=$2 WHERE id=$1', [emp, ids.weekendShift]); // Sat/Sun off
    // T4 (above) seeded a company-wide 2026-04-08 holiday that PERSISTS into this test — the
    // file-level sweep only runs in before/after, not between `it`s. Clear it so April is
    // holiday-free here: this test asserts forgotten-punch-out counting, not holiday exclusion.
    await adminPool.query('DELETE FROM anvatrix.holidays WHERE tenant_id=$1', [ids.tenant]);
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, punch_in_at, status, worked_minutes)
       VALUES ($1,$2,$3,'2026-04-06','2026-04-06 09:30:00+05:30','missing_punch_out',0)`,
      [ids.tenant, emp, ids.branch]
    );
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, punch_in_at, punch_out_at, status, worked_minutes)
       VALUES ($1,$2,$3,'2026-04-07','2026-04-07 09:30:00+05:30','2026-04-07 18:00:00+05:30','present',480)`,
      [ids.tenant, emp, ids.branch]
    );
    const me = await api('GET', '/v1/attendance/me?month=2026-04', { token: token(emp) });
    assert.equal(me.status, 200, JSON.stringify(me.json));
    // 22 weekdays − 1 PRESENT day = 21 absent. The forgotten-out 'missing_punch_out' row (04-06) IS
    // counted as absent (has_present_record excludes BOTH absent AND missing_punch_out — unpaid days);
    // the present day (04-07) is NOT. The OLD has_record logic would wrongly give 20.
    assert.equal(me.json.summary.absent_days, 21, 'forgotten-out missing_punch_out row counts; present day excluded');
  });
});
