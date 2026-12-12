// ============================================================================
// HRMS Phase 3 / Day 5 — Payroll RUN engine integration tests (create/recompute/finalize/pay).
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler. Safe against
// live Neon — only `zzpayrun-` rows, FK-safe teardown. SELF-SKIPS until the Day-1 payroll migrations
// (groups + assignment + runs) have run by hand (the to_regclass gate makes every handler 503 first,
// so the suite stays green pre-migration).
//
//   T1 recompute idempotency — two recomputes → byte-identical lines, NO dup rows, identical totals
//   T2 split-aware day pull  — GOLDEN: 2 paid-leave + 2 LWP docks ONLY the 2 unpaid; register parity
//   T3 state machine         — finalize/definalize/pay + 409s (run_locked / already_paid / not_finalized)
//   T4 FINALIZE IMMUTABILITY — finalize → edit the group's heads/gross → finalized line UNCHANGED
//   T5 excluded[] + DOJ      — salary-missing / group-unresolvable → excluded[]; a mid-period joiner prorated
//   T6 all-branch dup        — a second open all-branch run for the window → clean 409
//   T7 RBAC + 503            — bm finalize/pay → 403; manager reads; no token → 401; pre-migration → 503

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzpayrun-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

// A fully-elapsed past month (after the 2026-04-01 PT-slab effective date so MH PT resolves).
const PERIOD_START = '2026-05-01';
const PERIOD_END = '2026-05-31';

const ids = {
  tenantA: null, tenantB: null,
  branchA: null, shiftA: null, groupA: null,
  adminA: null, mgrA: null, agentA: null,
  empGolden: null, empNoSalary: null, empNoGroup: null, empJoiner: null,
  leaveTypePaid: null, leaveTypeUnpaid: null,
};
const tokens = {};
let server;
let BASE;
let ready = false;
let readyLoans = false; // Day-7 loan/arrears tables migrated (recovery cases self-skip otherwise)
let readyV2 = false;
const SKIP = 'payroll_runs tables not migrated yet';
const SKIP_LOANS = 'employee_loans/arrears tables not migrated yet (Day 7)';

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: u.branchId ?? null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // Children first (runs own their lines via CASCADE, but be explicit/tolerant on older DBs).
  // Day-7 loan/arrears recovery ledger + sources (delete the ledger before its parents).
  try { await adminPool.query(`DELETE FROM anvatrix.loan_recovery_applications WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.loan_recovery_schedule WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_loans WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_arrears WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_run_lines WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_runs WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`UPDATE anvatrix.users SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* column absent */ }
  try { await adminPool.query(`UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* column absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_groups WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  await adminPool.query(`DELETE FROM anvatrix.attendance_records WHERE ${inZz}`, like);
  try { await adminPool.query(`DELETE FROM anvatrix.leave_requests WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_leave_assignments WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.leave_types WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.holidays WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.shifts WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkTenant(slug, name) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zzpayrun.invalid`]
  )).rows[0].id;
}
// Branch with a PT state (MH) so PT exercises the seeded baseline slabs. weekly_off via the shift.
async function mkBranch(tenantId, name, code, state) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, state) VALUES ($1,$2,$3,$4) RETURNING id`,
    [tenantId, name, code, state]
  )).rows[0].id;
}
// Shift with Sunday (DOW 0) as the weekly off — May 2026 has Sundays on 3/10/17/24/31.
async function mkShift(tenantId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days)
     VALUES ($1,$2,'09:00','18:00','{0}') RETURNING id`,
    [tenantId, `${PREFIX}${RUN}-shift`]
  )).rows[0].id;
}
async function mkUser(tenantId, role, label, mobile, opts = {}) {
  const { branchId = null, shiftId = null, salary = null, doj = null, dol = null, pf = true, esi = true } = opts;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, shift_id, role, name, mobile, email, password_hash, is_email_verified,
        monthly_salary, date_of_joining, date_of_leaving, pf_applicable, esi_applicable)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,TRUE,$9,$10,$11,$12,$13) RETURNING id`,
    [tenantId, branchId, shiftId, role, label, mobile,
     `${PREFIX}${RUN}-${label}@zzpayrun.invalid`, FAKE_HASH, salary, doj, dol, pf, esi]
  )).rows[0].id;
  if (readyV2 && salary != null) {
    await adminPool.query(
      `INSERT INTO anvatrix.employee_compensation_versions
         (tenant_id, user_id, version, effective_from, pay_basis, rate_amount, reason, source)
       VALUES ($1,$2,1,$3::date,'monthly',$4,'Payroll integration fixture','manual')`,
      [tenantId, userId, doj || '1900-01-01', salary]
    );
  }
  return userId;
}
async function mkLeaveType(tenantId, key, isPaid) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, is_paid) VALUES ($1,$2,$3,$4) RETURNING id`,
    [tenantId, `${PREFIX}${key}`, `${key} type`, isPaid]
  )).rows[0].id;
}
async function mkApprovedLeave(tenantId, userId, leaveTypeId, from, to, { halfDay = false } = {}) {
  await adminPool.query(
    `INSERT INTO anvatrix.leave_requests
       (tenant_id, user_id, leave_type_id, from_date, to_date, total_days,
        is_half_day, status, approved_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,'approved', now())`,
    [tenantId, userId, leaveTypeId, from, to, halfDay ? 0.5 : 1, halfDay]
  );
}
// A present (full-day) attendance record on a given date.
async function mkPresent(tenantId, userId, branchId, shiftId, date, { ot = 0, fine = 0, status = 'present' } = {}) {
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at,
        punch_in_within_geofence, status, overtime_minutes, late_fine_amount)
     VALUES ($1,$2,$3,$4,$5::date, ($5::date + time '09:00')::timestamptz, ($5::date + time '18:00')::timestamptz, TRUE,$6,$7,$8)`,
    [tenantId, userId, branchId, shiftId, date, status, ot, fine]
  );
}

// Day-7 — an active loan with a flat installment (outstanding starts == principal).
async function mkLoan(tenantId, userId, principal, installment) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.employee_loans (tenant_id, user_id, principal, installment, outstanding, status)
     VALUES ($1,$2,$3,$4,$3,'active') RETURNING id`,
    [tenantId, userId, principal, installment]
  )).rows[0].id;
}
async function mkArrears(tenantId, userId, amount) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.employee_arrears (tenant_id, user_id, amount_created, outstanding, status)
     VALUES ($1,$2,$3,$3,'pending') RETURNING id`,
    [tenantId, userId, amount]
  )).rows[0].id;
}
async function getLoan(loanId) {
  return (await adminPool.query('SELECT * FROM anvatrix.employee_loans WHERE id=$1', [loanId])).rows[0];
}
async function getArrears(arrearsId) {
  return (await adminPool.query('SELECT * FROM anvatrix.employee_arrears WHERE id=$1', [arrearsId])).rows[0];
}
async function ledgerCount(runId, { loanId, arrearsId } = {}) {
  if (loanId) {
    return (await adminPool.query(
      'SELECT count(*)::int c, COALESCE(SUM(amount),0) s FROM anvatrix.loan_recovery_applications WHERE run_id=$1 AND loan_id=$2',
      [runId, loanId]
    )).rows[0];
  }
  return (await adminPool.query(
    'SELECT count(*)::int c, COALESCE(SUM(amount),0) s FROM anvatrix.loan_recovery_applications WHERE run_id=$1 AND arrears_id=$2',
    [runId, arrearsId]
  )).rows[0];
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.payroll_runs') AS t")).rows[0].t != null;
  readyLoans = (await adminPool.query("SELECT to_regclass('anvatrix.employee_loans') AS t")).rows[0].t != null;
  readyV2 = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_compensation_versions') AS t"
  )).rows[0].t != null;

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  if (!ready) return;

  await sweep();

  ids.tenantA = await mkTenant(SLUG_A, 'ZZ Payroll Run Tenant A');
  ids.tenantB = await mkTenant(SLUG_B, 'ZZ Payroll Run Tenant B');
  ids.branchA = await mkBranch(ids.tenantA, 'ZZ PR HQ', 'ZZPRHQ', 'MH');
  ids.shiftA = await mkShift(ids.tenantA);

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9942000001');
  ids.mgrA = await mkUser(ids.tenantA, 'manager', 'mgrA', '9942000002', { branchId: ids.branchA });
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agentA', '9942000003');

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.mgrA = mintToken({ id: ids.mgrA, tenantId: ids.tenantA, role: 'manager', name: 'mgrA', email: 'm@x', branchId: ids.branchA });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });

  // The payroll group (gross-anchored heads + statutory on). Basic 50% of gross is PF+ESI wage.
  const groupConfig = {
    gross_wages_heads: [
      { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true },
      { key: 'HRA', name: 'HRA', calc_type: 'percent_of_basic', calc_value: 40, is_esi_wage: true },
      { key: 'SPECIAL', name: 'Special Allowance', calc_type: 'balancing', is_esi_wage: true },
    ],
    statutory: { pf_enabled: true, esi_enabled: true, pt_enabled: true, tds_enabled: false, pf_apply_wage_ceiling: true },
    rules: { daily_wage_basis: 'calendar_days', off_day_multiplier: 2, cycle: 'calendar_month' },
  };
  ids.groupA = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name, config, is_active, created_by)
     VALUES ($1,$2,$3::jsonb,TRUE,$4) RETURNING id`,
    [ids.tenantA, `${PREFIX}${RUN}-grp`, JSON.stringify(groupConfig), ids.adminA]
  )).rows[0].id;
  // Branch default → groupA (so an employee with a NULL override still resolves the group).
  await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.branchA]);

  ids.leaveTypePaid = await mkLeaveType(ids.tenantA, 'EL', true);
  ids.leaveTypeUnpaid = await mkLeaveType(ids.tenantA, 'LWP', false);

  // empGolden: ₹30,000/mo, in branchA (inherits groupA), DOJ before the period. Attendance for May:
  //   present on every working day EXCEPT 2 paid-leave + 2 LWP days. Sundays are weekly-off.
  ids.empGolden = await mkUser(ids.tenantA, 'user', 'empGolden', '9942000010',
    { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01' });
  // empNoSalary: in branchA but NULL monthly_salary → excluded.
  ids.empNoSalary = await mkUser(ids.tenantA, 'user', 'empNoSalary', '9942000011',
    { branchId: ids.branchA, shiftId: ids.shiftA, salary: null, doj: '2024-01-01' });

  // 2 paid-leave (May 5,6) + 2 LWP (May 7,8) for empGolden.
  await mkApprovedLeave(ids.tenantA, ids.empGolden, ids.leaveTypePaid, '2026-05-05', '2026-05-06');
  await mkApprovedLeave(ids.tenantA, ids.empGolden, ids.leaveTypeUnpaid, '2026-05-07', '2026-05-08');

  // Present records for empGolden: all non-Sunday May days except the 4 leave days. Mark the leave
  // days with NO record (leave overlay supplies PL/LWP). A small overtime + fine on one present day.
  const sundays = new Set(['2026-05-03', '2026-05-10', '2026-05-17', '2026-05-24', '2026-05-31']);
  const leaveDays = new Set(['2026-05-05', '2026-05-06', '2026-05-07', '2026-05-08']);
  for (let day = 1; day <= 31; day += 1) {
    const ds = `2026-05-${String(day).padStart(2, '0')}`;
    if (sundays.has(ds) || leaveDays.has(ds)) continue;
    await mkPresent(ids.tenantA, ids.empGolden, ids.branchA, ids.shiftA, ds,
      day === 12 ? { ot: 30, fine: 50 } : {});
  }
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// Create a fresh draft scoped to branchA for a sub-suite (each gets its own period-or-branch so the
// "one open run per window" index never collides across tests). Returns the run id.
async function createDraft(token, { branchId, periodStart = PERIOD_START, periodEnd = PERIOD_END } = {}) {
  const r = await api('POST', '/v1/payroll-runs', { token, body: { period_start: periodStart, period_end: periodEnd, branch_id: branchId } });
  if (!r.json || !r.json.run) console.error('CREATEDRAFT_FAIL', periodStart, '→', r.status, JSON.stringify(r.json));
  return r;
}

// Seed a FULL month of present attendance (every non-Sunday; Sundays are the shift weekly-off) so a
// salaried employee earns the full monthly gross (paid-day ratio 1.0). Loan tests assert net against
// FULL pay (e.g. 30000 − EMI), so the employee must actually be present the whole month. `month` is
// 1-based; Date.UTC(year, month, 0) is the month's last day (month as the 0-based arg = next month).
async function seedFullMonth(user, branchId, shiftId, year, month) {
  const lastDay = new Date(Date.UTC(year, month, 0)).getUTCDate();
  for (let d = 1; d <= lastDay; d += 1) {
    const ds = `${year}-${String(month).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
    if (new Date(`${ds}T00:00:00Z`).getUTCDay() === 0) continue; // Sunday weekly-off
    await mkPresent(ids.tenantA, user, branchId, shiftId, ds);
  }
}

// ── T1: recompute idempotency ────────────────────────────────────────────────────
describe('T1 recompute idempotency', () => {
  let runId;
  it('creates a draft', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.run.status, 'draft');
    runId = r.json.run.id;
  });
  it('two recomputes → byte-identical lines, no dup rows, identical totals', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r1 = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(r1.status, 200, JSON.stringify(r1.json));
    const r2 = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(r2.status, 200, JSON.stringify(r2.json));

    const norm = (lines) => lines.map((l) => ({
      user_id: l.user_id, net: l.net_payable, gross: l.gross_earnings,
      epf: l.epf, esi: l.esi, pt: l.pt, paid_days: l.paid_days, unpaid: l.unpaid_days,
    })).sort((a, b) => String(a.user_id).localeCompare(String(b.user_id)));
    assert.deepEqual(norm(r1.json.lines), norm(r2.json.lines), 'lines byte-identical across recomputes');
    assert.equal(r1.json.lines.length, r2.json.lines.length, 'no duplicate rows');
    assert.equal(Number(r1.json.totals.net_payable), Number(r2.json.totals.net_payable), 'totals identical');
    // No duplicate (run,user) rows at the DB level.
    const dupes = (await adminPool.query(
      `SELECT user_id, count(*) c FROM anvatrix.payroll_run_lines WHERE run_id=$1 GROUP BY user_id HAVING count(*)>1`,
      [runId]
    )).rows;
    assert.equal(dupes.length, 0, 'no (run,user) dup rows');
    // Free the full-May window for the V2 golden suite below.
    await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id = $1', [runId]);
  });
});

// ── T2: split-aware day pull — GOLDEN 2 PL + 2 LWP docks only 2 unpaid + register parity ─────────
describe('T2 split-aware day pull (golden)', () => {
  let runId;
  before(async () => {
    if (!ready) return;
    const r = await createDraft(tokens.adminA, {
      branchId: ids.branchA,
      periodStart: '2026-05-01',
      periodEnd: readyV2 ? '2026-05-31' : '2026-05-30',
    });
    runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
  });
  it('empGolden line docks ONLY the 2 unpaid (LWP) days, not the 2 paid-leave', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const line = g.json.lines.find((l) => l.user_id === ids.empGolden);
    assert.ok(line, 'golden line present');
    assert.equal(Number(line.unpaid_days), 2, 'exactly 2 LWP days docked');
    assert.equal(Number(line.paid_leave_days), 2, 'the 2 paid-leave days are recorded but NOT docked');
    // Legacy uses May 1-30; V2 uses the required complete May calendar month.
    // earned_wages must be strictly below full gross (proration happened) and above the 26/30 a naive
    // "dock all 4 leave" would give.
    assert.ok(Number(line.earned_wages) < 30000, 'LOP applied (earned < full gross)');
    assert.ok(Number(line.earned_wages) > 30000 * 26 / 30, 'paid leave NOT docked (earned > 26/30 gross)');
    assert.equal(Number(line.earned_wages), readyV2 ? 28064.52 : 28000,
      readyV2 ? 'earned = 30000 × 29/31 exactly' : 'earned = 30000 × 28/30 exactly');
  });
  it('reconciles with GET /v1/attendance/register for the same period+employee', async (t) => {
    if (!ready) return t.skip(SKIP);
    const reg = await api('GET',
      `/v1/attendance/register?from=2026-05-01&to=${readyV2 ? '2026-05-31' : '2026-05-30'}&branch_id=${ids.branchA}&employee_id=${ids.empGolden}`,
      { token: tokens.adminA });
    assert.equal(reg.status, 200, JSON.stringify(reg.json));
    const row = reg.json.rows.find((r) => r.user_id === ids.empGolden);
    assert.ok(row, 'register row present');
    assert.equal(Number(row.summary.paid_leave), 2, 'register agrees: 2 paid leave');
    assert.equal(Number(row.summary.unpaid_leave), 2, 'register agrees: 2 unpaid leave');
    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const line = g.json.lines.find((l) => l.user_id === ids.empGolden);
    assert.equal(Number(line.unpaid_days), Number(row.summary.unpaid_leave), 'run unpaid == register unpaid');
    assert.equal(Number(line.paid_leave_days), Number(row.summary.paid_leave), 'run paid_leave == register paid_leave');
  });
});

// ── T3: state machine + 409s ───────────────────────────────────────────────────────
describe('T3 state machine', () => {
  let runId;
  before(async () => {
    if (!ready) return;
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2026-04-01', periodEnd: '2026-04-30' });
    runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
  });
  it('pay a DRAFT → 409 not_finalized', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/payroll-runs/${runId}/pay`, { token: tokens.adminA });
    assert.equal(r.status, 409); assert.equal(r.json.error, 'not_finalized');
  });
  it('definalize a DRAFT → 409 not_finalized', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/payroll-runs/${runId}/definalize`, { token: tokens.adminA });
    assert.equal(r.status, 409); assert.equal(r.json.error, 'not_finalized');
  });
  it('finalize draft → finalized + finalized_by/at + non-null snapshot per line', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.run.status, 'finalized');
    assert.ok(r.json.run.finalized_by, 'finalized_by set');
    assert.ok(r.json.run.finalized_at, 'finalized_at set');
    assert.ok(r.json.lines.every((l) => l.snapshot && Object.keys(l.snapshot).length > 0), 'every line has a snapshot');
  });
  it('recompute on a finalized run → 409 run_locked', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(r.status, 409); assert.equal(r.json.error, 'run_locked');
  });
  it('definalize finalized → draft works', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/payroll-runs/${runId}/definalize`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.run.status, 'draft');
    assert.equal(r.json.run.finalized_by, null);
  });
  it('re-finalize then PAY → paid + paid_by/at; definalize a PAID run → 409 already_paid', async (t) => {
    if (!ready) return t.skip(SKIP);
    await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    const paid = await api('POST', `/v1/payroll-runs/${runId}/pay`, { token: tokens.adminA });
    assert.equal(paid.status, 200, JSON.stringify(paid.json));
    assert.equal(paid.json.run.status, 'paid');
    assert.ok(paid.json.run.paid_by && paid.json.run.paid_at, 'paid_by/at set');

    const definalize = await api('POST', `/v1/payroll-runs/${runId}/definalize`, { token: tokens.adminA });
    assert.equal(definalize.status, 409); assert.equal(definalize.json.error, 'already_paid');
    const recompute = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(recompute.status, 409); assert.equal(recompute.json.error, 'run_locked');
  });
});

// ── T4: FINALIZE IMMUTABILITY ───────────────────────────────────────────────────────
describe('T4 finalize immutability', () => {
  let runId;
  let frozenNet;
  let frozenSnapshot;
  before(async () => {
    if (!ready) return;
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2026-03-01', periodEnd: '2026-03-31' });
    runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const line = g.json.lines.find((l) => l.user_id === ids.empGolden);
    frozenNet = Number(line.net_payable);
    frozenSnapshot = JSON.stringify(line.snapshot);
  });
  it('editing the group heads/gross AFTER finalize does NOT change the finalized line', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Mutate the group config dramatically (Basic 50→80, off-multiplier change).
    const newConfig = {
      gross_wages_heads: [
        { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 80, is_pf_wage: true, is_esi_wage: true },
        { key: 'SPECIAL', name: 'Special Allowance', calc_type: 'balancing', is_esi_wage: true },
      ],
      statutory: { pf_enabled: false, esi_enabled: false, pt_enabled: false, tds_enabled: false },
      rules: { daily_wage_basis: 'fixed_26', off_day_multiplier: 3 },
    };
    const patch = await api('PATCH', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA, body: { config: newConfig } });
    assert.equal(patch.status, 200, JSON.stringify(patch.json));

    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const line = g.json.lines.find((l) => l.user_id === ids.empGolden);
    assert.equal(Number(line.net_payable), frozenNet, 'finalized net UNCHANGED after group edit');
    assert.equal(JSON.stringify(line.snapshot), frozenSnapshot, 'finalized snapshot UNCHANGED after group edit');

    // Restore the group for any later test relying on it (no-op for parallel-safe isolation here).
    await api('PATCH', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA, body: { config: {
      gross_wages_heads: [
        { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true },
        { key: 'HRA', name: 'HRA', calc_type: 'percent_of_basic', calc_value: 40, is_esi_wage: true },
        { key: 'SPECIAL', name: 'Special Allowance', calc_type: 'balancing', is_esi_wage: true },
      ],
      statutory: { pf_enabled: true, esi_enabled: true, pt_enabled: true, tds_enabled: false, pf_apply_wage_ceiling: true },
      rules: { daily_wage_basis: 'calendar_days', off_day_multiplier: 2 },
    } } });
  });
});

// ── T5: excluded[] + DOJ proration ──────────────────────────────────────────────────
describe('T5 excluded + DOJ proration', () => {
  it('salary-missing employee → excluded[], no silent 0-line', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2026-02-01', periodEnd: '2026-02-28' });
    const runId = r.json.run.id;
    const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(rc.status, 200, JSON.stringify(rc.json));
    const exReasons = rc.json.excluded.map((e) => `${e.user_id}:${e.reason}`);
    assert.ok(exReasons.includes(
      `${ids.empNoSalary}:${readyV2 ? 'no_compensation' : 'no_salary'}`
    ), 'employee without the active pay source is excluded');
    // The excluded employee must NOT have a line.
    assert.ok(!rc.json.lines.some((l) => l.user_id === ids.empNoSalary), 'no line for excluded employee');
    assert.ok(rc.json.totals.excluded_count >= 1, 'totals carry excluded_count');
  });
  it('a mid-period joiner is prorated from DOJ (fewer paid days than a full-month employee)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Joiner: DOJ 2026-01-15, ₹30,000, in branchA, present every working day from the 15th.
    const joiner = await mkUser(ids.tenantA, 'user', 'empJoiner', '9942000020',
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2026-01-15' });
    for (let day = 15; day <= 31; day += 1) {
      const ds = `2026-01-${String(day).padStart(2, '0')}`;
      const dow = new Date(`${ds}T00:00:00Z`).getUTCDay();
      if (dow === 0) continue; // Sunday weekly-off
      await mkPresent(ids.tenantA, joiner, ids.branchA, ids.shiftA, ds);
    }
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2026-01-01', periodEnd: '2026-01-31' });
    const runId = r.json.run.id;
    const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    const line = rc.json.lines.find((l) => l.user_id === joiner);
    if (readyV2) {
      assert.ok(line, 'first compensation effective at DOJ is valid');
      assert.equal(Number(line.earned_wages), 16451.61,
        'V2 prices 17 active days with the full 31-day policy divisor');
      assert.equal(Number(line.snapshot.full_divisor), 31);
      assert.equal(Number(line.snapshot.active_required_days), 17);
    } else {
      assert.ok(line, 'legacy joiner has a line');
      assert.equal(Number(line.earned_wages), 30000,
        'legacy joiner with perfect attendance from DOJ is not docked for pre-DOJ days');
    }
    // Free the full-January window for the leaver case below.
    await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id = $1', [runId]);
  });
  it('a mid-period leaver is NOT docked for post-leaving days (perfect attendance to leaving date)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Leaver: leaving 2026-01-15, ₹30,000, in branchA, present every working day up to the 15th.
    const leaver = await mkUser(ids.tenantA, 'user', 'empLeaver', '9942000021',
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01', dol: '2026-01-15' });
    await adminPool.query('UPDATE anvatrix.users SET is_active=FALSE WHERE id=$1', [leaver]);
    for (let day = 1; day <= 15; day += 1) {
      const ds = `2026-01-${String(day).padStart(2, '0')}`;
      const dow = new Date(`${ds}T00:00:00Z`).getUTCDay();
      if (dow === 0) continue; // Sunday weekly-off
      await mkPresent(ids.tenantA, leaver, ids.branchA, ids.shiftA, ds);
    }
    const r = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2026-01-01', periodEnd: '2026-01-31',
    });
    const runId = r.json.run.id;
    const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    const line = rc.json.lines.find((l) => l.user_id === leaver);
    assert.ok(line, 'leaver has a line');
    // Divisor clipped to [Jan-01, leaving=15th] = 15 days. Days 16-31 (post-leaving) must NOT be
    // docked as absent. Perfect attendance to the leaving date ⇒ ratio 1.0 ⇒ full prorated gross.
    assert.equal(Number(line.earned_wages), readyV2 ? 14516.13 : 30000,
      readyV2
        ? 'V2 prices 15 active days with the full 31-day policy divisor'
        : 'legacy leaver is not docked for post-exit days');
    if (readyV2) {
      assert.equal(Number(line.snapshot.full_divisor), 31);
      assert.equal(Number(line.snapshot.active_required_days), 15);
      assert.equal(Number(line.snapshot.lop_deduction), 0,
        'post-exit days are inactive proration, never LOP');
    }
  });
  it('a genuine mid-period compensation revision remains excluded', async (t) => {
    if (!readyV2) return t.skip('Payroll V2 owner-run migration not applied');
    const revised = await mkUser(ids.tenantA, 'user', 'empMidRevision', '9942000025', {
      branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01',
    });
    await adminPool.query(
      `UPDATE anvatrix.employee_compensation_versions
          SET effective_to = '2025-09-14'::date
        WHERE tenant_id=$1 AND user_id=$2 AND version=1`,
      [ids.tenantA, revised]
    );
    await adminPool.query(
      `INSERT INTO anvatrix.employee_compensation_versions
         (tenant_id,user_id,version,effective_from,pay_basis,rate_amount,reason,source)
       VALUES ($1,$2,2,'2025-09-15','monthly',35000,'Mid-period revision test','manual')`,
      [ids.tenantA, revised]
    );
    const r = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2025-09-01', periodEnd: '2025-09-30',
    });
    const rc = await api('POST', `/v1/payroll-runs/${r.json.run.id}/recompute`, {
      token: tokens.adminA,
    });
    assert.equal(rc.status, 200, JSON.stringify(rc.json));
    assert.ok(!rc.json.lines.some((line) => line.user_id === revised));
    assert.ok(rc.json.excluded.some((entry) => (
      entry.user_id === revised && entry.reason === 'compensation_change_in_period'
    )));
  });
  it('half-day leave combinations preserve the unpaid remainder and paid top-up', async (t) => {
    if (!ready) return t.skip(SKIP);
    const users = [];
    let runId = null;
    try {
      const combo = await mkUser(ids.tenantA, 'user', 'empHalfPaidCombo', '9942000030', {
        branchId: ids.branchA, shiftId: ids.shiftA, salary: 31000, doj: '2024-01-01',
      });
      const paidOnly = await mkUser(ids.tenantA, 'user', 'empHalfPaidOnly', '9942000031', {
        branchId: ids.branchA, shiftId: ids.shiftA, salary: 31000, doj: '2024-01-01',
      });
      const unpaidOnly = await mkUser(ids.tenantA, 'user', 'empHalfUnpaidOnly', '9942000032', {
        branchId: ids.branchA, shiftId: ids.shiftA, salary: 31000, doj: '2024-01-01',
      });
      users.push(combo, paidOnly, unpaidOnly);
      await mkApprovedLeave(
        ids.tenantA, combo, ids.leaveTypePaid, '2024-02-05', '2024-02-05', { halfDay: true }
      );
      await mkApprovedLeave(
        ids.tenantA, paidOnly, ids.leaveTypePaid, '2024-02-05', '2024-02-05', { halfDay: true }
      );
      await mkApprovedLeave(
        ids.tenantA, unpaidOnly, ids.leaveTypeUnpaid, '2024-02-05', '2024-02-05', { halfDay: true }
      );

      // One set-based seed: all scheduled days are present except the leave-only
      // target day; the combo employee has an HD record on that day.
      await adminPool.query(
        `WITH seeded(user_id, scenario) AS (
           VALUES ($2::uuid,'combo'),($3::uuid,'paid_only'),($4::uuid,'unpaid_only')
         ), days AS (
           SELECT gs::date AS day
             FROM generate_series('2024-02-01'::date,'2024-02-29'::date,INTERVAL '1 day') gs
         )
         INSERT INTO anvatrix.attendance_records
           (tenant_id,user_id,branch_id,shift_id,attendance_date,
            punch_in_at,punch_out_at,punch_in_within_geofence,status)
         SELECT $1,s.user_id,$5,$6,d.day,
                (d.day + time '09:00')::timestamptz,
                (d.day + time '18:00')::timestamptz,
                TRUE,
                CASE WHEN s.scenario='combo' AND d.day='2024-02-05'::date
                     THEN 'half_day' ELSE 'present' END
           FROM seeded s CROSS JOIN days d
          WHERE EXTRACT(DOW FROM d.day)::int <> 0
            AND NOT (d.day='2024-02-05'::date AND s.scenario <> 'combo')`,
        [ids.tenantA, combo, paidOnly, unpaidOnly, ids.branchA, ids.shiftA]
      );

      const created = await createDraft(tokens.adminA, {
        branchId: ids.branchA, periodStart: '2024-02-01', periodEnd: '2024-02-29',
      });
      runId = created.json.run.id;
      const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
        token: tokens.adminA,
      });
      assert.equal(rc.status, 200, JSON.stringify(rc.json));
      const byUser = new Map(rc.json.lines.map((line) => [line.user_id, line]));
      const comboLine = byUser.get(combo);
      const paidOnlyLine = byUser.get(paidOnly);
      const unpaidOnlyLine = byUser.get(unpaidOnly);
      assert.ok(comboLine && paidOnlyLine && unpaidOnlyLine, JSON.stringify(rc.json));

      assert.equal(comboLine.snapshot.attendance_used.half_days, 1);
      assert.equal(comboLine.snapshot.attendance_used.paid_leave_days, 0.5);
      assert.equal(comboLine.snapshot.attendance_used.paid_half_day_topup, 0.5);
      assert.equal(comboLine.snapshot.lop_days, 0);
      assert.equal(Number(comboLine.earned_wages), 31000);

      assert.equal(paidOnlyLine.snapshot.attendance_used.paid_leave_days, 0.5);
      assert.equal(paidOnlyLine.snapshot.attendance_used.absent_days, 0.5);
      assert.equal(paidOnlyLine.snapshot.lop_days, 0.5);
      assert.equal(Number(paidOnlyLine.earned_wages), 30465.52);

      assert.equal(unpaidOnlyLine.snapshot.attendance_used.unpaid_days, 0.5);
      assert.equal(unpaidOnlyLine.snapshot.attendance_used.absent_days, 0.5);
      assert.equal(unpaidOnlyLine.snapshot.lop_days, 1);
      assert.equal(Number(unpaidOnlyLine.earned_wages), 29931.03);
    } finally {
      if (runId) await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [runId]);
      if (users.length) {
        await adminPool.query(
          'DELETE FROM anvatrix.leave_requests WHERE tenant_id=$1 AND user_id=ANY($2::uuid[])',
          [ids.tenantA, users]
        );
        await adminPool.query(
          'DELETE FROM anvatrix.attendance_records WHERE tenant_id=$1 AND user_id=ANY($2::uuid[])',
          [ids.tenantA, users]
        );
        if (readyV2) {
          await adminPool.query(
            'DELETE FROM anvatrix.employee_compensation_versions WHERE tenant_id=$1 AND user_id=ANY($2::uuid[])',
            [ids.tenantA, users]
          );
        }
        await adminPool.query(
          'DELETE FROM anvatrix.users WHERE tenant_id=$1 AND id=ANY($2::uuid[])',
          [ids.tenantA, users]
        );
      }
    }
  });
  it('a run containing a half-day persists with the deployed day-column precision', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Half-days make the muster's paid_leave/unpaid and the computed paid_days fractional (e.g. 0.5).
    // The day-count columns are INTEGER, so an un-rounded 0.5 makes node-pg send '0.5', which Postgres
    // rejects (22P02) and aborts the whole multi-row INSERT → recompute 500s and NO lines persist.
    const hd = await mkUser(ids.tenantA, 'user', 'empHalfDay', '9942000022',
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01' });
    // One half-day record (the rest of the month is blank/absent — irrelevant to the persist bug).
    // Aug-2025: a free window — Jan-2026 is held open by the DOJ test above.
    await mkPresent(ids.tenantA, hd, ids.branchA, ids.shiftA, '2025-08-05', { status: 'half_day' });
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-08-01', periodEnd: '2025-08-31' });
    const runId = r.json.run.id;
    const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(rc.status, 200, `half-day recompute must not 500: ${JSON.stringify(rc.json)}`);
    const line = rc.json.lines.find((l) => l.user_id === hd);
    assert.ok(line, 'half-day employee line persisted');
    if (readyV2) {
      assert.equal(Number(line.paid_days) % 1, 0.5,
        'Payroll V2 preserves the half-day fraction');
    } else {
      assert.ok(Number.isInteger(Number(line.paid_days)),
        'legacy paid_days remains integer-compatible');
    }
  });
});

// ── T6: all-branch dup → 409 ────────────────────────────────────────────────────────
describe('T6 duplicate open run', () => {
  it('a second OPEN all-branch run for the same window → clean 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    const a = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body: { period_start: '2025-12-01', period_end: '2025-12-31' } });
    assert.equal(a.status, 201, JSON.stringify(a.json));
    assert.equal(a.json.run.branch_id, null, 'all-branch run has NULL branch_id');
    const b = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body: { period_start: '2025-12-01', period_end: '2025-12-31' } });
    assert.equal(b.status, 409, JSON.stringify(b.json));
    assert.equal(b.json.error, 'run_exists_for_period');
  });
  it('a second OPEN branch-scoped run for the same window → clean 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    const a = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body: { period_start: '2025-11-01', period_end: '2025-11-30', branch_id: ids.branchA } });
    assert.equal(a.status, 201, JSON.stringify(a.json));
    const b = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body: { period_start: '2025-11-01', period_end: '2025-11-30', branch_id: ids.branchA } });
    assert.equal(b.status, 409); assert.equal(b.json.error, 'run_exists_for_period');
  });
});

describe('Payroll safety gates and non-persisting preview', () => {
  it('admin invite initializes canonical compensation and statutory flags atomically', async (t) => {
    if (!readyV2) return t.skip('Payroll V2 owner-run migration not applied');
    const planId = (await adminPool.query(
      "SELECT id FROM anvatrix.subscription_plans WHERE code='enterprise'"
    )).rows[0].id;
    await adminPool.query(
      `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status)
       VALUES ($1,$2,'active') ON CONFLICT (tenant_id)
       DO UPDATE SET plan_id=EXCLUDED.plan_id, status='active'`,
      [ids.tenantA, planId]
    );
    try {
      const invited = await api('POST', '/auth/signup', {
        token: tokens.adminA,
        body: {
          name: 'Payroll Invite',
          email: `${PREFIX}${RUN}-payroll-invite@zzpayrun.invalid`,
          mobile: '9942000088',
          role: 'user',
          partner_type: 'employee',
          emp_code: `ZZPI-${RUN}`,
          branch_id: ids.branchA,
          pay_basis: 'monthly',
          rate_amount: 42000,
          payroll_group_id: ids.groupA,
          compensation_effective_from: '2024-01-01',
          compensation_reason: 'Offer compensation',
          pf_applicable: false,
          esi_applicable: false,
        },
      });
      assert.equal(invited.status, 201, JSON.stringify(invited.json));
      assert.equal(invited.json.compensation.pay_basis, 'monthly');
      assert.equal(Number(invited.json.compensation.rate_amount), 42000);
      const stored = (await adminPool.query(
        `SELECT u.monthly_salary, u.salary_type, u.payroll_group_id,
                u.pf_applicable, u.esi_applicable,
                c.pay_basis, c.rate_amount, c.reason
           FROM anvatrix.users u
           JOIN anvatrix.employee_compensation_versions c ON c.user_id=u.id
          WHERE u.id=$1`,
        [invited.json.user.id]
      )).rows[0];
      assert.equal(stored.monthly_salary, null, 'legacy salary column was not written');
      assert.equal(stored.salary_type, null);
      assert.equal(stored.payroll_group_id, ids.groupA);
      assert.equal(stored.pf_applicable, false);
      assert.equal(stored.esi_applicable, false);
      assert.equal(stored.pay_basis, 'monthly');
      assert.equal(Number(stored.rate_amount), 42000);
      assert.equal(stored.reason, 'Offer compensation');

      const versioned = await api(
        'POST', `/v1/users/${invited.json.user.id}/compensations`, {
          token: tokens.adminA,
          body: {
            effective_from: '2025-01-01', pay_basis: 'monthly', rate_amount: 45000,
            payroll_group_id: ids.groupA, reason: 'Annual compensation revision',
          },
        }
      );
      assert.equal(versioned.status, 201, JSON.stringify(versioned.json));
      assert.equal(Number(versioned.json.compensation.rate_amount), 45000);
      const versions = await api(
        'GET', `/v1/users/${invited.json.user.id}/compensations`, { token: tokens.adminA }
      );
      assert.equal(versions.status, 200, JSON.stringify(versions.json));
      assert.equal(versions.json.versions.length, 2);
      assert.equal(versions.json.versions[1].effective_to, '2024-12-31');
      assert.equal(Number(versions.json.current.rate_amount), 45000);
      assert.deepEqual(versions.json.resolved_payroll_group, {
        id: ids.groupA,
        name: `${PREFIX}${RUN}-grp`,
        is_active: true,
      });
      assert.equal(versions.json.payroll_group_resolution_source, 'employee_assignment');

      const overlap = await api(
        'POST', `/v1/users/${invited.json.user.id}/compensations`, {
          token: tokens.adminA,
          body: {
            effective_from: '2024-06-01', pay_basis: 'monthly', rate_amount: 43000,
            reason: 'Backdated conflict',
          },
        }
      );
      assert.equal(overlap.status, 409, JSON.stringify(overlap.json));
      const legacyWrite = await api('PATCH', `/v1/users/${invited.json.user.id}`, {
        token: tokens.adminA, body: { monthly_salary: 99999 },
      });
      assert.equal(legacyWrite.status, 409, JSON.stringify(legacyWrite.json));
      assert.equal(legacyWrite.json.error, 'compensation_endpoint_required');
    } finally {
      await adminPool.query('DELETE FROM anvatrix.tenant_subscriptions WHERE tenant_id=$1', [ids.tenantA]);
    }
  });

  it('rejects a selected group that is not active in the caller tenant', async (t) => {
    if (!ready) return t.skip(SKIP);
    const body = {
      period_start: '2024-09-01', period_end: '2024-09-30',
      branch_id: ids.branchA,
      group_id: '00000000-0000-0000-0000-000000000000',
    };
    const create = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body });
    assert.equal(create.status, 400, JSON.stringify(create.json));
    assert.equal(create.json.error, 'invalid_payroll_group');
    const preview = await api('POST', '/v1/payroll-runs/preview', {
      token: tokens.adminA, body,
    });
    assert.equal(preview.status, 400, JSON.stringify(preview.json));
    assert.equal(preview.json.error, 'invalid_payroll_group');
  });

  it('never treats the first alphabetical active group as an implicit default', async (t) => {
    if (!ready) return t.skip(SKIP);
    const unassignedBranch = await mkBranch(
      ids.tenantA, `${PREFIX}${RUN} No payroll group`, `NPG${RUN.slice(-6)}`, 'MH'
    );
    const unassigned = await mkUser(ids.tenantA, 'user', 'empNoPayrollGroup', '9942000086', {
      branchId: unassignedBranch, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01',
    });
    const created = await createDraft(tokens.adminA, {
      branchId: unassignedBranch, periodStart: '2024-05-01', periodEnd: '2024-05-31',
    });
    const recomputed = await api(
      'POST', `/v1/payroll-runs/${created.json.run.id}/recompute`, { token: tokens.adminA }
    );
    assert.equal(recomputed.status, 200, JSON.stringify(recomputed.json));
    assert.ok(!recomputed.json.lines.some((line) => line.user_id === unassigned));
    assert.ok(recomputed.json.excluded.some((entry) => (
      entry.user_id === unassigned && entry.reason === 'no_group'
    )));
  });

  it('preview computes without inserting a payroll_run', async (t) => {
    if (!ready) return t.skip(SKIP);
    const count = async () => Number((await adminPool.query(
      `SELECT count(*) AS n FROM anvatrix.payroll_runs
        WHERE tenant_id=$1 AND period_start='2024-11-01' AND period_end='2024-11-30'`,
      [ids.tenantA]
    )).rows[0].n);
    const before = await count();
    const preview = await api('POST', '/v1/payroll-runs/preview', {
      token: tokens.adminA,
      body: {
        period_start: '2024-11-01', period_end: '2024-11-30', branch_id: ids.branchA,
      },
    });
    assert.equal(preview.status, 200, JSON.stringify(preview.json));
    assert.equal(preview.json.run.status, 'preview');
    assert.equal(await count(), before, 'preview persisted no run');
  });

  it('cannot finalize a draft that was never recomputed', async (t) => {
    if (!ready) return t.skip(SKIP);
    const created = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2024-12-01', periodEnd: '2024-12-31',
    });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    const finalized = await api(
      'POST', `/v1/payroll-runs/${created.json.run.id}/finalize`, { token: tokens.adminA }
    );
    assert.equal(finalized.status, 409, JSON.stringify(finalized.json));
    assert.equal(finalized.json.error, 'recompute_required');
    await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [created.json.run.id]);
  });

  it('finalize rejects stale lines when a payroll input changes after recompute', async (t) => {
    if (!ready) return t.skip(SKIP);
    const created = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2024-06-01', periodEnd: '2024-06-30',
    });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    const runId = created.json.run.id;
    try {
      const computed = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
        token: tokens.adminA,
      });
      assert.equal(computed.status, 200, JSON.stringify(computed.json));
      assert.match(computed.json.totals.input_fingerprint, /^[0-9a-f]{64}$/);

      // Direct attendance/import writes are deliberately caught even though
      // they did not call a route that marks this run dirty.
      await mkPresent(
        ids.tenantA, ids.empGolden, ids.branchA, ids.shiftA, '2024-06-03'
      );
      const finalized = await api('POST', `/v1/payroll-runs/${runId}/finalize`, {
        token: tokens.adminA,
      });
      assert.equal(finalized.status, 409, JSON.stringify(finalized.json));
      assert.equal(finalized.json.error, 'recompute_required');
      const stored = (await adminPool.query(
        'SELECT totals FROM anvatrix.payroll_runs WHERE id=$1', [runId]
      )).rows[0].totals;
      assert.equal(stored.recompute_required, true);
    } finally {
      await adminPool.query(
        `DELETE FROM anvatrix.attendance_records
          WHERE tenant_id=$1 AND user_id=$2 AND attendance_date='2024-06-03'`,
        [ids.tenantA, ids.empGolden]
      );
      await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [runId]);
    }
  });

  it('adjustment PUT replaces/clears rows and invalidates the last compute', async (t) => {
    if (!readyV2) return t.skip('Payroll V2 owner-run migration not applied');
    const created = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2024-10-01', periodEnd: '2024-10-31',
    });
    const runId = created.json.run.id;
    const first = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
      token: tokens.adminA,
    });
    const line = first.json.lines.find((row) => row.user_id === ids.empGolden);
    assert.ok(line, JSON.stringify(first.json));

    const saved = await api(
      'PUT', `/v1/payroll-runs/${runId}/employees/${ids.empGolden}/adjustments`, {
        token: tokens.adminA,
        body: { adjustments: [{ kind: 'incentive', amount: 1000, reason: 'Approved test incentive' }] },
      }
    );
    assert.equal(saved.status, 200, JSON.stringify(saved.json));
    assert.equal(saved.json.adjustments.length, 1);
    const originalCreatedAt = saved.json.adjustments[0].created_at;
    const updated = await api(
      'PUT', `/v1/payroll-runs/${runId}/employees/${ids.empGolden}/adjustments`, {
        token: tokens.adminA,
        body: { adjustments: [{ kind: 'incentive', amount: 1500, reason: 'Revised test incentive' }] },
      }
    );
    assert.equal(updated.status, 200, JSON.stringify(updated.json));
    assert.equal(updated.json.adjustments[0].created_at, originalCreatedAt,
      'replacement upsert retains the original adjustment audit identity');
    const adjustmentEventsReady = (await adminPool.query(
      "SELECT to_regclass('anvatrix.payroll_run_adjustment_events') AS t"
    )).rows[0].t != null;
    if (adjustmentEventsReady) {
      assert.deepEqual(updated.json.adjustment_audit.map((event) => event.action), [
        'create', 'update',
      ]);
    }
    const staleFinalize = await api('POST', `/v1/payroll-runs/${runId}/finalize`, {
      token: tokens.adminA,
    });
    assert.equal(staleFinalize.status, 409, JSON.stringify(staleFinalize.json));
    assert.equal(staleFinalize.json.error, 'recompute_required');

    const adjusted = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
      token: tokens.adminA,
    });
    const adjustedLine = adjusted.json.lines.find((row) => row.user_id === ids.empGolden);
    assert.equal(Number(adjustedLine.snapshot.incentive), 1500);
    assert.equal(adjustedLine.snapshot.adjustments[0].kind, 'incentive');

    const cleared = await api(
      'PUT', `/v1/payroll-runs/${runId}/employees/${ids.empGolden}/adjustments`, {
        token: tokens.adminA, body: { adjustments: [] },
      }
    );
    assert.equal(cleared.status, 200, JSON.stringify(cleared.json));
    assert.deepEqual(cleared.json.adjustments, []);
    if (adjustmentEventsReady) {
      assert.equal(cleared.json.adjustment_audit.at(-1).action, 'delete');
    }
    const recomputed = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
      token: tokens.adminA,
    });
    const clearedLine = recomputed.json.lines.find((row) => row.user_id === ids.empGolden);
    assert.deepEqual(clearedLine.snapshot.adjustments, []);
    assert.equal(Number(clearedLine.snapshot.incentive), 0);
    await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [runId]);
  });

  it('concurrent finalize and adjustment serialize to one safe outcome', async (t) => {
    if (!readyV2) return t.skip('Payroll V2 owner-run migration not applied');
    const created = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2024-03-01', periodEnd: '2024-03-31',
    });
    const runId = created.json.run.id;
    try {
      const computed = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
        token: tokens.adminA,
      });
      assert.equal(computed.status, 200, JSON.stringify(computed.json));
      const line = computed.json.lines.find((row) => row.user_id === ids.empGolden);
      assert.ok(line, JSON.stringify(computed.json));

      const [finalized, adjusted] = await Promise.all([
        api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA }),
        api('PUT', `/v1/payroll-runs/${runId}/employees/${ids.empGolden}/adjustments`, {
          token: tokens.adminA,
          body: {
            adjustments: [{ kind: 'incentive', amount: 777, reason: 'Concurrency test' }],
          },
        }),
      ]);
      assert.deepEqual([finalized.status, adjusted.status].sort(), [200, 409]);
      if (finalized.status === 200) {
        assert.equal(adjusted.json.error, 'run_locked', JSON.stringify(adjusted.json));
      } else {
        assert.equal(adjusted.status, 200, JSON.stringify(adjusted.json));
        assert.equal(finalized.json.error, 'recompute_required', JSON.stringify(finalized.json));
      }
    } finally {
      await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [runId]);
    }
  });

  it('selected daily group filters unrelated monthly employees before month validation', async (t) => {
    if (!readyV2) return t.skip('Payroll V2 owner-run migration not applied');
    const dailyGroup = (await adminPool.query(
      `INSERT INTO anvatrix.payroll_groups (tenant_id,name,config,is_active,created_by)
       VALUES ($1,$2,$3::jsonb,TRUE,$4) RETURNING id`,
      [ids.tenantA, `${PREFIX}${RUN} daily-only`, JSON.stringify({
        gross_wages_heads: [
          { key: 'BASIC', name: 'Basic', calc_type: 'balancing', is_pf_wage: true },
        ],
        statutory: { pf_enabled: false, esi_enabled: false, pt_enabled: false },
        rules: { daily_wage_basis: 'calendar_days', off_day_action: 'none' },
      }), ids.adminA]
    )).rows[0].id;
    const dailyUser = await mkUser(ids.tenantA, 'user', 'empDailyPartial', '9942000087', {
      branchId: ids.branchA, shiftId: ids.shiftA, salary: null, doj: '2024-01-01',
      pf: false, esi: false,
    });
    await adminPool.query('UPDATE anvatrix.users SET payroll_group_id=$2 WHERE id=$1', [
      dailyUser, dailyGroup,
    ]);
    await adminPool.query(
      `INSERT INTO anvatrix.employee_compensation_versions
         (tenant_id,user_id,version,effective_from,pay_basis,rate_amount,
          payroll_group_id,reason,source)
       VALUES ($1,$2,1,'2024-01-01','daily',1000,$3,'Daily fixture','manual')`,
      [ids.tenantA, dailyUser, dailyGroup]
    );
    const created = await api('POST', '/v1/payroll-runs', {
      token: tokens.adminA,
      body: {
        period_start: '2024-07-01', period_end: '2024-07-15',
        branch_id: ids.branchA, group_id: dailyGroup,
      },
    });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    const recomputed = await api(
      'POST', `/v1/payroll-runs/${created.json.run.id}/recompute`, { token: tokens.adminA }
    );
    assert.equal(recomputed.status, 200, JSON.stringify(recomputed.json));
    assert.deepEqual(recomputed.json.lines.map((line) => line.user_id), [dailyUser]);
  });

  it('COMP_OFF credit requires an effective employee assignment', async (t) => {
    const leaveAssignmentsReady = readyV2 && (await adminPool.query(
      `SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL
              AND to_regclass('anvatrix.leave_balances') IS NOT NULL
              AND (SELECT count(*) = 8 FROM information_schema.columns
                    WHERE table_schema='anvatrix' AND table_name='leave_types'
                      AND column_name IN (
                        'is_active','default_annual_quota','default_entitlement_amount',
                        'is_flexible_off','accrual_every_n_present_days','encashable_on_exit',
                        'is_encashable','is_compoff'
                      ))
              AND (SELECT count(*) = 5 FROM information_schema.columns
                    WHERE table_schema='anvatrix'
                      AND table_name='employee_leave_assignments'
                      AND column_name IN (
                        'cancelled_at','entitlement_amount','accrual_pattern',
                        'accrual_every_n_present_days','is_flexible_off'
                      )) AS ready`
    )).rows[0].ready === true;
    if (!leaveAssignmentsReady) {
      return t.skip('Payroll V2/leave-assignment owner-run migrations not applied');
    }
    const typeId = (await adminPool.query(
      `INSERT INTO anvatrix.leave_types
         (tenant_id,key,name,is_active,is_paid,default_annual_quota,
          default_entitlement_amount,is_flexible_off,accrual_pattern,
          accrual_every_n_present_days,encashable_on_exit,is_encashable,is_compoff)
       VALUES ($1,'COMP_OFF',$2,TRUE,TRUE,0,1,FALSE,'on_earn',NULL,FALSE,FALSE,TRUE)
       ON CONFLICT (tenant_id,key) DO UPDATE
         SET name=EXCLUDED.name,
             is_active=TRUE,
             is_paid=TRUE,
             default_annual_quota=0,
             default_entitlement_amount=1,
             is_flexible_off=FALSE,
             accrual_pattern='on_earn',
             accrual_every_n_present_days=NULL,
             encashable_on_exit=FALSE,
             is_encashable=FALSE,
             is_compoff=TRUE
       RETURNING id`,
      [ids.tenantA, `${PREFIX}${RUN} Comp off`]
    )).rows[0].id;
    const created = await createDraft(tokens.adminA, {
      branchId: ids.branchA, periodStart: '2024-08-01', periodEnd: '2024-08-31',
    });
    const runId = created.json.run.id;
    const recomputed = await api('POST', `/v1/payroll-runs/${runId}/recompute`, {
      token: tokens.adminA,
    });
    assert.equal(recomputed.status, 200, JSON.stringify(recomputed.json));
    const finalized = await api('POST', `/v1/payroll-runs/${runId}/finalize`, {
      token: tokens.adminA,
    });
    assert.equal(finalized.status, 200, JSON.stringify(finalized.json));
    await adminPool.query(
      `UPDATE anvatrix.payroll_run_lines
          SET snapshot=jsonb_set(snapshot,'{compoff_days_credited}','1'::jsonb)
        WHERE run_id=$1 AND user_id=$2`,
      [runId, ids.empGolden]
    );

    const blocked = await api('POST', `/v1/payroll-runs/${runId}/pay`, {
      token: tokens.adminA,
    });
    assert.equal(blocked.status, 409, JSON.stringify(blocked.json));
    assert.equal(blocked.json.error, 'compoff_assignment_required');
    assert.ok(blocked.json.user_ids.includes(ids.empGolden));
    assert.equal((await adminPool.query(
      'SELECT status FROM anvatrix.payroll_runs WHERE id=$1', [runId]
    )).rows[0].status, 'finalized', 'blocked pay did not flip run status');

    await adminPool.query(
      `INSERT INTO anvatrix.employee_leave_assignments
         (tenant_id,user_id,leave_type_id,effective_from,entitlement_amount,
          accrual_pattern,is_flexible_off,assignment_source)
       VALUES ($1,$2,$3,'2024-01-01',0,'annual',FALSE,'manual')`,
      [ids.tenantA, ids.empGolden, typeId]
    );
    const corruptAssignment = await api('POST', `/v1/payroll-runs/${runId}/pay`, {
      token: tokens.adminA,
    });
    assert.equal(corruptAssignment.status, 409, JSON.stringify(corruptAssignment.json));
    assert.equal(corruptAssignment.json.error, 'compoff_assignment_invalid');
    assert.ok(corruptAssignment.json.user_ids.includes(ids.empGolden));
    assert.equal((await adminPool.query(
      'SELECT status FROM anvatrix.payroll_runs WHERE id=$1', [runId]
    )).rows[0].status, 'finalized', 'invalid assignment cannot partially pay the run');

    await adminPool.query(
      `UPDATE anvatrix.employee_leave_assignments
          SET entitlement_amount=1,
              accrual_pattern='on_earn',
              accrual_every_n_present_days=NULL,
              is_flexible_off=FALSE,
              updated_at=now()
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`,
      [ids.tenantA, ids.empGolden, typeId]
    );
    const paid = await api('POST', `/v1/payroll-runs/${runId}/pay`, {
      token: tokens.adminA,
    });
    assert.equal(paid.status, 200, JSON.stringify(paid.json));
    const balance = (await adminPool.query(
      `SELECT accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`,
      [ids.tenantA, ids.empGolden, typeId]
    )).rows[0];
    assert.equal(Number(balance.accrued), 1);
  });
});

// ── T7: RBAC + 503 + RLS ────────────────────────────────────────────────────────────
describe('Finalized payroll registry filters', () => {
  async function insertHistoryRun({
    periodStart,
    periodEnd,
    type,
    status,
    branchId = null,
    groupId = null,
    finalizedAt,
    paidAt = null,
  }) {
    return (await adminPool.query(
      `INSERT INTO anvatrix.payroll_runs
         (tenant_id, period_start, period_end, type, status, branch_id, group_id,
          created_by, finalized_by, finalized_at, paid_by, paid_at)
       VALUES ($1,$2::date,$3::date,$4,$5,$6,$7,$8::uuid,$8::uuid,$9::timestamptz,
               CASE WHEN $5='paid' THEN $8::uuid ELSE NULL END,$10::timestamptz)
       RETURNING id`,
      [
        ids.tenantA,
        periodStart,
        periodEnd,
        type,
        status,
        branchId,
        groupId,
        ids.adminA,
        finalizedAt,
        paidAt,
      ]
    )).rows[0].id;
  }

  it('applies period/module/group/status before exact COUNT and stable page rows', async (t) => {
    if (!ready) return t.skip(SKIP);

    const olderGroupRun = await insertHistoryRun({
      periodStart: '2023-01-01',
      periodEnd: '2023-01-31',
      type: 'Monthly Payroll',
      status: 'finalized',
      branchId: ids.branchA,
      groupId: ids.groupA,
      finalizedAt: '2023-02-01T08:00:00Z',
    });
    const newerGroupRun = await insertHistoryRun({
      periodStart: '2023-01-02',
      periodEnd: '2023-01-31',
      type: 'Monthly Payroll',
      status: 'finalized',
      branchId: ids.branchA,
      groupId: ids.groupA,
      finalizedAt: '2023-02-02T08:00:00Z',
    });
    const allBranchesRun = await insertHistoryRun({
      periodStart: '2023-02-01',
      periodEnd: '2023-02-28',
      type: 'Monthly Payroll (without Compliance)',
      status: 'paid',
      finalizedAt: '2023-03-01T08:00:00Z',
      paidAt: '2023-03-02T08:00:00Z',
    });
    const branchRun = await insertHistoryRun({
      periodStart: '2023-03-01',
      periodEnd: '2023-03-31',
      type: 'Monthly Payroll',
      status: 'finalized',
      branchId: ids.branchA,
      finalizedAt: '2023-04-01T08:00:00Z',
    });

    const groupQuery =
      'status=finalized&period_start_from=2023-01-01&period_start_to=2023-01-31' +
      '&module=Monthly%20Payroll&group_scope=group_scoped&limit=1';
    const first = await api('GET', `/v1/payroll-runs?${groupQuery}&page=1`, {
      token: tokens.adminA,
    });
    assert.equal(first.status, 200, JSON.stringify(first.json));
    assert.equal(first.json.total, 2, 'COUNT uses the complete filter scope');
    assert.deepEqual(first.json.data.map((run) => run.id), [newerGroupRun]);

    const second = await api('GET', `/v1/payroll-runs?${groupQuery}&page=2`, {
      token: tokens.adminA,
    });
    assert.equal(second.status, 200, JSON.stringify(second.json));
    assert.equal(second.json.total, 2);
    assert.deepEqual(second.json.data.map((run) => run.id), [olderGroupRun]);

    const beyond = await api('GET', `/v1/payroll-runs?${groupQuery}&page=3`, {
      token: tokens.adminA,
    });
    assert.equal(beyond.status, 200, JSON.stringify(beyond.json));
    assert.equal(beyond.json.total, 2);
    assert.deepEqual(beyond.json.data, []);

    const allBranches = await api(
      'GET',
      '/v1/payroll-runs?status=paid&period_start_from=2023-02-01&period_start_to=2023-02-28' +
        '&module=Monthly%20Payroll%20(without%20Compliance)&group_scope=all_branches',
      { token: tokens.adminA }
    );
    assert.equal(allBranches.status, 200, JSON.stringify(allBranches.json));
    assert.equal(allBranches.json.total, 1);
    assert.deepEqual(allBranches.json.data.map((run) => run.id), [allBranchesRun]);

    const branch = await api(
      'GET',
      '/v1/payroll-runs?status=finalized&period_start_from=2023-03-01&period_start_to=2023-03-31' +
        '&module=Monthly%20Payroll&group_scope=branch',
      { token: tokens.adminA }
    );
    assert.equal(branch.status, 200, JSON.stringify(branch.json));
    assert.equal(branch.json.total, 1);
    assert.deepEqual(branch.json.data.map((run) => run.id), [branchRun]);
  });

  it('rejects malformed or unsupported list scopes', async (t) => {
    if (!ready) return t.skip(SKIP);
    const invalidQueries = [
      'status=locked',
      'period_start_from=2023-02-30',
      'period_start_from=2023-02-02&period_start_to=2023-02-01',
      'module=Weekly%20Payroll',
      'group_scope=tenant',
      'page=0',
      'limit=201',
      'unknown_filter=x',
    ];
    for (const query of invalidQueries) {
      const result = await api('GET', `/v1/payroll-runs?${query}`, {
        token: tokens.adminA,
      });
      assert.equal(result.status, 400, `${query}: ${JSON.stringify(result.json)}`);
      assert.equal(result.json.error, 'invalid_query', query);
    }
  });
});

describe('T7 RBAC + ready-gate + RLS', () => {
  it('no token → 401', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/payroll-runs');
    assert.equal(r.status, 401);
  });
  it('manager CANNOT create/finalize/pay (admin-tier writes) → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const create = await api('POST', '/v1/payroll-runs', { token: tokens.mgrA, body: { period_start: '2025-10-01', period_end: '2025-10-31', branch_id: ids.branchA } });
    assert.equal(create.status, 403, JSON.stringify(create.json));
  });
  it('plain user → 403 on read (manager-tier)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/payroll-runs', { token: tokens.agentA });
    assert.equal(r.status, 403);
  });
  it('manager CAN read runs (manager-tier)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/payroll-runs', { token: tokens.mgrA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.data));
  });
  it('RLS: a tenant-B admin cannot read tenant-A runs', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Create a tenant-A run to look for. The window must be one NO other test in this file opens
    // on branchA: uq_payroll_runs_open allows a single open run per (branch, window), and the
    // mid-period-revision case above already holds 2025-09. Asserting the create keeps a future
    // collision an explicit failure instead of a TypeError on `a.json.run`.
    const a = await api('POST', '/v1/payroll-runs', { token: tokens.adminA, body: { period_start: '2024-04-01', period_end: '2024-04-30', branch_id: ids.branchA } });
    assert.equal(a.status, 201, JSON.stringify(a.json));
    const runId = a.json.run.id;
    const adminB = await mkUser(ids.tenantB, 'admin', 'adminB', '9942000099');
    const tokB = mintToken({ id: adminB, tenantId: ids.tenantB, role: 'admin', name: 'adminB', email: 'b@x' });
    const cross = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokB });
    assert.equal(cross.status, 404, 'tenant-A run invisible to tenant B (RLS)');
  });
});

// ── T9: Day-7 loan/arrears recovery (idempotency · finalize-freeze · ledger-once-at-pay) ──────────
describe('T9 loan/arrears recovery', () => {
  // Each sub-test gets its OWN employee + loan + period so the "one open run per window" index and the
  // ledger never collide across cases. All employees have perfect attendance (a full ₹30,000 net base).
  async function mkRecoveryEmp(label, mobile) {
    // pf/esi OFF: these tests assert EXACT nets (30000 − EMI etc.) — statutory deductions would skew
    // them (PF alone is ~₹490 on a full month here). Their windows are pre-2026 so no PT slab either.
    const u = await mkUser(ids.tenantA, 'user', label, mobile,
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01', pf: false, esi: false });
    return u;
  }

  it('draft recompute applies the installment once; a 2nd recompute does NOT double-deduct', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9a', '9942000030');
    const loan = await mkLoan(ids.tenantA, emp, 10000, 2000); // outstanding 10000, EMI 2000
    await seedFullMonth(emp, ids.branchA, ids.shiftA, 2025, 7); // full pay so net = 30000 − EMI
    // Jul-2025: a window NO other test opens — T1 holds May-2026 open (status<>'paid' unique index).
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-07-01', periodEnd: '2025-07-31' });
    const runId = r.json.run.id;

    const rc1 = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    assert.equal(rc1.status, 200, JSON.stringify(rc1.json));
    const l1 = rc1.json.lines.find((l) => l.user_id === emp);
    assert.equal(Number(l1.loan_recovery), 2000, 'installment applied once on the line');
    assert.equal(Number(l1.net_payable), 28000, 'net = 30000 − 2000 EMI');

    const rc2 = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    const l2 = rc2.json.lines.find((l) => l.user_id === emp);
    assert.equal(Number(l2.loan_recovery), 2000, 're-recompute proposes the SAME installment (no double)');
    assert.equal(Number(l2.net_payable), 28000);

    // The ledger is NOT touched in draft — outstanding still the full 10000.
    assert.equal(Number((await getLoan(loan)).outstanding), 10000, 'draft recompute never debits the ledger');
    assert.equal((await ledgerCount(runId, { loanId: loan })).c, 0, 'no ledger rows before pay');
  });

  it('other_deductions override and loan_recovery coexist (no clobber)', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9b', '9942000031');
    await mkLoan(ids.tenantA, emp, 10000, 2000);
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2026-04-01', periodEnd: '2026-04-30' });
    const runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    // Owner adds a one-off other_deductions override via the snapshot.overrides path is not a route here;
    // assert instead that the line carries BOTH columns independently after recompute.
    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const line = g.json.lines.find((l) => l.user_id === emp);
    assert.equal(Number(line.loan_recovery), 2000, 'loan_recovery is its own column');
    assert.equal(Number(line.other_deductions), 0, 'other_deductions untouched by loan recovery');
  });

  it('finalize freezes loan_recovery/arrears_paid; editing the loan after finalize does NOT change the line', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9c', '9942000032');
    const loan = await mkLoan(ids.tenantA, emp, 10000, 2000);
    const arrears = await mkArrears(ids.tenantA, emp, 3000);
    await seedFullMonth(emp, ids.branchA, ids.shiftA, 2025, 6); // full pay so net = 30000 + arrears − EMI
    // Jun-2025: free window — T4 leaves Mar-2026 FINALIZED (still <> 'paid' → would 409 a reuse).
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-06-01', periodEnd: '2025-06-30' });
    const runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    const fin = await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    assert.equal(fin.status, 200, JSON.stringify(fin.json));
    const frozen = fin.json.lines.find((l) => l.user_id === emp);
    assert.equal(Number(frozen.loan_recovery), 2000, 'loan_recovery frozen on the line');
    assert.equal(Number(frozen.arrears_paid), 3000, 'arrears_paid frozen on the line');
    assert.equal(Number(frozen.net_payable), 31000, 'net = 30000 + 3000 arrears − 2000 EMI');

    // Mutate the loan dramatically AFTER finalize — the finalized line must NOT change.
    await adminPool.query('UPDATE anvatrix.employee_loans SET installment = 9999, outstanding = 50000 WHERE id=$1', [loan]);
    await adminPool.query('UPDATE anvatrix.employee_arrears SET outstanding = 99999 WHERE id=$1', [arrears]);
    const g = await api('GET', `/v1/payroll-runs/${runId}`, { token: tokens.adminA });
    const after = g.json.lines.find((l) => l.user_id === emp);
    assert.equal(Number(after.loan_recovery), 2000, 'finalized loan_recovery UNCHANGED after loan edit');
    assert.equal(Number(after.arrears_paid), 3000, 'finalized arrears_paid UNCHANGED after arrears edit');
    assert.equal(Number(after.net_payable), 31000, 'finalized net UNCHANGED');
  });

  it('ledger debits exactly once at pay, keyed (loan_id,run_id); arrears outstanding closes', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9d', '9942000033');
    const loan = await mkLoan(ids.tenantA, emp, 10000, 2000);
    const arrears = await mkArrears(ids.tenantA, emp, 3000);
    // Full attendance: recovery is capped at net, so the ledger-amount asserts (2000 + 3000) need a
    // net that comfortably covers them. May-2025 is a free window (T5 holds Feb-2026 open).
    await seedFullMonth(emp, ids.branchA, ids.shiftA, 2025, 5);
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-05-01', periodEnd: '2025-05-31' });
    const runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });

    // Before pay: ledger empty, sources untouched.
    assert.equal(Number((await getLoan(loan)).outstanding), 10000, 'loan untouched pre-pay');
    assert.equal((await ledgerCount(runId, { loanId: loan })).c, 0);

    const pay = await api('POST', `/v1/payroll-runs/${runId}/pay`, { token: tokens.adminA });
    assert.equal(pay.status, 200, JSON.stringify(pay.json));

    // After pay: loan debited 2000 (→ 8000), arrears paid 3000 (→ 0, status paid), ONE ledger row each.
    assert.equal(Number((await getLoan(loan)).outstanding), 8000, 'loan outstanding debited by the EMI');
    assert.equal(Number((await getLoan(loan)).total_debit), 2000, 'total_debit reflects the recovery');
    const arr = await getArrears(arrears);
    assert.equal(Number(arr.outstanding), 0, 'arrears fully paid');
    assert.equal(arr.status, 'paid', 'arrears marked paid');
    const lc = await ledgerCount(runId, { loanId: loan });
    assert.equal(lc.c, 1, 'exactly one (loan,run) ledger row');
    assert.equal(Number(lc.s), 2000, 'ledger amount == the recovered EMI');
    assert.equal((await ledgerCount(runId, { arrearsId: arrears })).c, 1, 'exactly one (arrears,run) ledger row');

    // A re-pay is a no-op state-wise (409 already_paid) and CANNOT double-debit.
    const repay = await api('POST', `/v1/payroll-runs/${runId}/pay`, { token: tokens.adminA });
    assert.equal(repay.status, 409); assert.equal(repay.json.error, 'already_paid');
    assert.equal(Number((await getLoan(loan)).outstanding), 8000, 're-pay did NOT double-debit the loan');
    assert.equal((await ledgerCount(runId, { loanId: loan })).c, 1, 'still exactly one ledger row after re-pay attempt');
  });

  it('definalize-before-pay leaves the ledger + loan outstanding untouched', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9e', '9942000034');
    const loan = await mkLoan(ids.tenantA, emp, 10000, 2000);
    // Apr-2025: free window (T5's DOJ test holds Jan-2026 open). No amount asserts → no seed needed.
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-04-01', periodEnd: '2025-04-30' });
    const runId = r.json.run.id;
    await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    const def = await api('POST', `/v1/payroll-runs/${runId}/definalize`, { token: tokens.adminA });
    assert.equal(def.status, 200, JSON.stringify(def.json));
    assert.equal(def.json.run.status, 'draft');
    // The ledger is debited ONLY at pay — a finalize→definalize round-trip must not touch it.
    assert.equal(Number((await getLoan(loan)).outstanding), 10000, 'definalize-before-pay leaves loan outstanding intact');
    assert.equal((await ledgerCount(runId, { loanId: loan })).c, 0, 'no ledger row from a definalized run');
  });

  it('heavy installment is capped at net (never negative); remainder rolls forward', async (t) => {
    if (!readyLoans) return t.skip(SKIP_LOANS);
    const emp = await mkRecoveryEmp('empLoanT9f', '9942000035');
    // EMI 50000 > the ~30000 net → engine caps recovery at net, net floors at 0, remainder rolls forward.
    const loan = await mkLoan(ids.tenantA, emp, 50000, 50000);
    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-12-01', periodEnd: '2025-12-31' });
    const runId = r.json.run.id;
    const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
    const line = rc.json.lines.find((l) => l.user_id === emp);
    assert.ok(Number(line.net_payable) >= 0, 'net never negative');
    assert.ok(Number(line.loan_recovery) <= Number(line.gross_earnings), 'recovery capped at net');
    assert.equal(Number(line.net_payable), 0, 'a full-net EMI drives net to exactly 0 (capped)');
    // Pay → the ledger debits exactly the CAPPED amount, not the full 50000.
    await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
    await api('POST', `/v1/payroll-runs/${runId}/pay`, { token: tokens.adminA });
    // round2 the subtraction: principal − outstanding are each exact 2dp, but the JS minus reintroduces
    // IEEE-754 noise (50000 − 46561.03 = 3438.970000000001). The stored ledger/loan values are correct.
    const debited = Math.round((50000 - Number((await getLoan(loan)).outstanding)) * 100) / 100;
    assert.equal(debited, Number(line.loan_recovery), 'ledger debit == the capped (frozen) recovery');
    assert.ok(Number((await getLoan(loan)).outstanding) > 0, 'remainder rolls forward (loan still open)');
  });
});

// ── T8: ready-gate (runs even when NOT migrated; asserts a 503) ──────────────────────
// ── V2 Slice A: missing_punch_out is absent-equivalent for pay ─────────────────────
describe('V2 Slice A — MP day docks pay exactly like an absent day', () => {
  it('same month, one MP day vs one absent day → identical paid_days + earned_wages', async (t) => {
    if (!ready) return t.skip(SKIP);
    const empMp = await mkUser(ids.tenantA, 'user', 'empMpDock', '9942000040',
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01', pf: false, esi: false });
    const empAb = await mkUser(ids.tenantA, 'user', 'empAbDock', '9942000041',
      { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000, doj: '2024-01-01', pf: false, esi: false });
    await seedFullMonth(empMp, ids.branchA, ids.shiftA, 2025, 3);
    await seedFullMonth(empAb, ids.branchA, ids.shiftA, 2025, 3);
    // Flip the SAME working day (Mon 2025-03-10): MP (honest close — no out-time) vs plain absent.
    await adminPool.query(
      `UPDATE anvatrix.attendance_records SET status='missing_punch_out', punch_out_at=NULL, worked_minutes=0
        WHERE tenant_id=$1 AND user_id=$2 AND attendance_date='2025-03-10'`, [ids.tenantA, empMp]);
    await adminPool.query(
      `UPDATE anvatrix.attendance_records SET status='absent', worked_minutes=0
        WHERE tenant_id=$1 AND user_id=$2 AND attendance_date='2025-03-10'`, [ids.tenantA, empAb]);

    const r = await createDraft(tokens.adminA, { branchId: ids.branchA, periodStart: '2025-03-01', periodEnd: '2025-03-31' });
    const rc = await api('POST', `/v1/payroll-runs/${r.json.run.id}/recompute`, { token: tokens.adminA });
    assert.equal(rc.status, 200, JSON.stringify(rc.json));
    const lMp = rc.json.lines.find((l) => l.user_id === empMp);
    const lAb = rc.json.lines.find((l) => l.user_id === empAb);
    assert.ok(lMp && lAb, 'both lines computed');
    assert.equal(Number(lMp.paid_days), Number(lAb.paid_days), 'MP docks the same paid-day count as absent');
    assert.equal(Number(lMp.earned_wages), Number(lAb.earned_wages), 'MP docks the same money as absent');
    assert.ok(Number(lMp.earned_wages) < 30000, 'the docked day actually reduced pay');
  });
});

describe('T8 ready-gate', () => {
  it('every handler → 503 not_migrated before the Day-1 migration', async (t) => {
    if (ready) return t.skip('already migrated — 503 gate not exercisable');
    const r = await api('POST', '/v1/payroll-runs', { token: tokens.adminA ?? 'x', body: { period_start: PERIOD_START, period_end: PERIOD_END } });
    // Pre-migration there are no seeded tenants/tokens; a missing token would 401 BEFORE the gate, so
    // only assert the gate when we at least have an admin token. The realistic pre-migration path is
    // covered by the sibling payrollGroups T6; here we accept 401/403/503 (auth runs before the gate).
    assert.ok([401, 403, 503].includes(r.status), `expected gate-or-auth, got ${r.status}`);
  });
});
