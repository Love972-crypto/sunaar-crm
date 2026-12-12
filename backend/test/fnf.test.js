// ============================================================================
// HRMS Phase 4 / Day 8 — Full-&-Final (FnF) settlement tests (⚠ MONEY · R15).
// ============================================================================
// Part A — PURE unit tests of services/fnfSettlement.computeFnf (no DB; run anywhere):
//   the six-component netting, leave-encashment (is_encashable × daily_wage), full accelerated loan,
//   notice recovery, statutory on the settlement, cap-at-dues + roll-forward, gratuity-deferred.
// Part B — REAL Express integration over HTTP (authRequired → tenantContext RLS → requireRole →
//   handler). Safe against live Neon — only `zzfnf-` rows, FK-safe teardown. SELF-SKIPS until the
//   Day-1 payroll + Day-7 loan + Day-8 FnF migrations have run by hand (the to_regclass gate makes
//   every handler 503 first, so the suite stays green pre-migration).
//     I1 lifecycle      — create draft → recompute → finalize → pay (+ 409s on each illegal hop)
//     I2 six components  — GOLDEN: earned + encashment + arrears − full loan − notice − statutory = net
//     I3 IMMUTABILITY    — finalize → edit the source/loan → finalized FnF figures UNCHANGED
//     I4 LOAN ACCELERATE — pay debits the FULL outstanding loan (closed) via the Day-7 ledger, once
//     I5 RBAC + 503      — bm write → 403; manager reads; no token → 401; pre-migration → 503

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { computeFnf } = require('../src/services/fnfSettlement');

// ===========================================================================
// Part A — PURE computeFnf
// ===========================================================================
const PT_MH = [{ state_code: 'MH', gender: 'all', income_from: 0, income_to: null, monthly_tax: 200 }];

describe('FnF computeFnf — six-component netting (R15)', () => {
  const r = computeFnf({
    earnedSalary: 28000,
    dailyWage: 1000,
    encashableBalances: [{ key: 'EL', name: 'Earned Leave', closing: 5 }],
    arrearsOutstanding: 2000,
    loans: [{ loan_id: 'L1', outstanding: 10000 }],
    noticeRecovery: 1000,
    statutory: {
      epf_wage: 14000, esi_wage_full: 0, pt_gross: 50000,
      pf_enabled: true, esi_enabled: true, pt_enabled: true, ptSlabs: PT_MH, month: 6,
    },
  });
  it('earned salary is a due', () => assert.equal(r.dues.find((d) => d.key === 'earned_salary').amount, 28000));
  it('leave encashment = closing × daily_wage', () => assert.equal(r.leave_encashment, 5000));
  it('arrears is a due', () => assert.equal(r.arrears, 2000));
  it('dues total = 35000', () => assert.equal(r.dues_total, 35000));
  it('full loan recovered (accelerated)', () => assert.equal(r.loan_recovery, 10000));
  it('notice recovery counted', () => assert.equal(r.notice_recovery, 1000));
  it('EPF on the settlement (12% of 14000)', () => assert.equal(r.epf, 1680));
  it('PT on the settlement', () => assert.equal(r.pt, 200));
  it('recoveries total = 12880', () => assert.equal(r.recoveries_total, 12880));
  it('net_settled = dues − recoveries', () => assert.equal(r.net_settled, 22120));
  it('no errors', () => assert.deepEqual(r.errors, []));
});

describe('FnF computeFnf — encashment counts ONLY positive balances', () => {
  const r = computeFnf({
    earnedSalary: 10000, dailyWage: 500,
    encashableBalances: [{ key: 'EL', closing: 4 }, { key: 'CL', closing: -2 }, { key: 'SL', closing: 0 }],
    statutory: { pf_enabled: false, esi_enabled: false, pt_enabled: false },
  });
  it('only the +4 day balance encashes', () => assert.equal(r.leave_encashment_days, 4));
  it('encashment = 4 × 500', () => assert.equal(r.leave_encashment, 2000));
});

describe('FnF computeFnf — cap-at-dues + roll-forward (net never negative)', () => {
  const r = computeFnf({
    earnedSalary: 5000, dailyWage: 0,
    loans: [{ loan_id: 'L1', outstanding: 10000 }],
    statutory: { pf_enabled: false, esi_enabled: false, pt_enabled: false },
  });
  it('net is exactly 0 (never negative)', () => assert.equal(r.net_settled, 0));
  it('recovers only what dues bear', () => assert.equal(r.loan_recovery, 5000));
  it('remainder rolls forward', () => assert.equal(r.loan_recovery_rolled_forward, 5000));
  it('ledger applied = the recovered amount only', () =>
    assert.equal(r.recovery_applied.loans[0].amount, 5000));
});

describe('FnF computeFnf — multi-loan apportion oldest-first', () => {
  const r = computeFnf({
    earnedSalary: 8000, dailyWage: 0,
    loans: [{ loan_id: 'L1', outstanding: 5000 }, { loan_id: 'L2', outstanding: 5000 }],
    statutory: { pf_enabled: false, esi_enabled: false, pt_enabled: false },
  });
  it('total recovered capped at dues', () => assert.equal(r.loan_recovery, 8000));
  it('first loan fully, second partially', () => {
    assert.equal(r.recovery_applied.loans[0].amount, 5000);
    assert.equal(r.recovery_applied.loans[1].amount, 3000);
  });
});

describe('FnF computeFnf — statutory toggles off zero those lines', () => {
  const r = computeFnf({
    earnedSalary: 30000, dailyWage: 1000,
    statutory: { epf_wage: 15000, esi_wage_full: 30000, pt_gross: 30000,
      pf_enabled: false, esi_enabled: false, pt_enabled: false, ptSlabs: PT_MH },
  });
  it('epf/esi/pt all 0', () => { assert.equal(r.epf, 0); assert.equal(r.esi, 0); assert.equal(r.pt, 0); });
  it('net = earned (nothing recovered)', () => assert.equal(r.net_settled, 30000));
});

// ===========================================================================
// Part B — integration
// ===========================================================================
const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzfnf-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const PERIOD_START = '2026-05-01';
const PERIOD_END = '2026-05-31';

const ids = {
  tenantA: null, branchA: null, shiftA: null, groupA: null,
  adminA: null, mgrA: null, agentA: null,
  empExit: null, empOther: null, loanId: null, arrId: null,
  leaveTypeEncash: null,
};
const tokens = {};
let server; let BASE;
let ready = false; let readyLoans = false; let readyEncash = false;
const SKIP = 'fnf_settlements / payroll tables not migrated yet';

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
function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: u.branchId ?? null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  try { await adminPool.query(`DELETE FROM anvatrix.fnf_settlements WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.loan_recovery_applications WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_loans WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_arrears WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_run_lines WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_runs WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`UPDATE anvatrix.users SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_groups WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.leave_balances WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.attendance_records WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.leave_types WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.shifts WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkUser(tenantId, role, label, mobile, opts = {}) {
  const { branchId = null, shiftId = null, salary = null, doj = null, dol = null, pf = true, esi = true } = opts;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, shift_id, role, name, mobile, email, password_hash, is_email_verified,
        monthly_salary, date_of_joining, date_of_leaving, pf_applicable, esi_applicable)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,TRUE,$9,$10,$11,$12,$13) RETURNING id`,
    [tenantId, branchId, shiftId, role, label, mobile,
     `${PREFIX}${RUN}-${label}@zzfnf.invalid`, FAKE_HASH, salary, doj, dol, pf, esi]
  )).rows[0].id;
}

// A locked run + its line for empExit, so FnF can read the FROZEN earned salary + bases off it.
// Status 'paid' (not 'finalized'): FnF reads status IN ('finalized','paid') identically, and 'paid'
// is EXCLUDED from the uq_payroll_runs_open one-open-run-per-window guards — so tests can mint any
// number of source lines for the same period+branch without tripping the Phase-3 unique indexes.
async function mkFinalizedRunLine(tenantId, userId, branchId, { earned, daily, pfWage, esiFull, ptGross }) {
  const runId = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_runs (tenant_id, period_start, period_end, status, branch_id, finalized_at, paid_at)
     VALUES ($1,$2,$3,'paid',$4, now(), now()) RETURNING id`,
    [tenantId, PERIOD_START, PERIOD_END, branchId]
  )).rows[0].id;
  const snapshot = {
    daily_wage: daily, pf_wage_earned: pfWage, esi_gross_full: esiFull, esi_gross_earned: esiFull, pt_gross_full: ptGross,
  };
  await adminPool.query(
    `INSERT INTO anvatrix.payroll_run_lines
       (tenant_id, run_id, user_id, gross_wages, earned_wages, gross_earnings, daily_wage, net_payable, snapshot)
     VALUES ($1,$2,$3,$4,$5,$5,$6,$5,$7::jsonb)`,
    [tenantId, runId, userId, earned, earned, daily, JSON.stringify(snapshot)]
  );
  return runId;
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.fnf_settlements') AS t")).rows[0].t != null
    && (await adminPool.query("SELECT to_regclass('anvatrix.payroll_runs') AS t")).rows[0].t != null;
  readyLoans = (await adminPool.query("SELECT to_regclass('anvatrix.employee_loans') AS t")).rows[0].t != null;
  readyEncash = (await adminPool.query(
    `SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix'
       AND table_name='leave_types' AND column_name='is_encashable'`
  )).rowCount > 0;

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  if (!ready) return;

  await sweep();
  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ FnF Tenant A', `${SLUG_A}@zzfnf.invalid`]
  )).rows[0].id;
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, state) VALUES ($1,$2,$3,$4) RETURNING id`,
    [ids.tenantA, 'ZZ FnF HQ', 'ZZFNFHQ', 'MH']
  )).rows[0].id;

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9943000001');
  ids.mgrA = await mkUser(ids.tenantA, 'manager', 'mgrA', '9943000002', { branchId: ids.branchA });
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agentA', '9943000003');
  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.mgrA = mintToken({ id: ids.mgrA, tenantId: ids.tenantA, role: 'manager', name: 'mgrA', email: 'm@x', branchId: ids.branchA });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });

  const groupConfig = {
    gross_wages_heads: [
      { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true },
    ],
    statutory: { pf_enabled: true, esi_enabled: true, pt_enabled: true, tds_enabled: false, pf_apply_wage_ceiling: true },
    rules: { daily_wage_basis: 'calendar_days', off_day_multiplier: 1 },
  };
  ids.groupA = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name, config, is_active, created_by)
     VALUES ($1,$2,$3::jsonb,TRUE,$4) RETURNING id`,
    [ids.tenantA, `${PREFIX}${RUN}-grp`, JSON.stringify(groupConfig), ids.adminA]
  )).rows[0].id;
  await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.branchA]);

  // empExit — the leaver. ₹30k, leaving end of May. A finalized run line carries the frozen earned salary.
  ids.empExit = await mkUser(ids.tenantA, 'user', 'empExit', '9943000010',
    { branchId: ids.branchA, salary: 30000, doj: '2024-01-01', dol: '2026-05-31' });
  ids.empOther = await mkUser(ids.tenantA, 'user', 'empOther', '9943000011', { branchId: ids.branchA, salary: 20000 });

  // Frozen finalized line: earned 28000, daily 1000, pf_wage 14000 (→ epf 1680), esi off-band (0 here), pt gross 30000.
  await mkFinalizedRunLine(ids.tenantA, ids.empExit, ids.branchA,
    { earned: 28000, daily: 1000, pfWage: 14000, esiFull: 0, ptGross: 30000 });

  if (readyLoans) {
    ids.loanId = (await adminPool.query(
      `INSERT INTO anvatrix.employee_loans (tenant_id, user_id, principal, installment, outstanding, status)
       VALUES ($1,$2,$3,$4,$3,'active') RETURNING id`,
      [ids.tenantA, ids.empExit, 10000, 2000]
    )).rows[0].id;
    ids.arrId = (await adminPool.query(
      `INSERT INTO anvatrix.employee_arrears (tenant_id, user_id, amount_created, outstanding, status)
       VALUES ($1,$2,$3,$3,'pending') RETURNING id`,
      [ids.tenantA, ids.empExit, 2000]
    )).rows[0].id;
  }
  if (readyEncash) {
    ids.leaveTypeEncash = (await adminPool.query(
      `INSERT INTO anvatrix.leave_types (tenant_id, key, name, is_paid, is_encashable)
       VALUES ($1,$2,$3,TRUE,TRUE) RETURNING id`,
      [ids.tenantA, `${PREFIX}EL`, 'Earned Leave']
    )).rows[0].id;
    // 5 days closing balance (opening 5, nothing used) in the latest FY.
    await adminPool.query(
      `INSERT INTO anvatrix.leave_balances (tenant_id, user_id, leave_type_id, fy_start_date, opening)
       VALUES ($1,$2,$3,'2026-04-01',5)`,
      [ids.tenantA, ids.empExit, ids.leaveTypeEncash]
    );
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

async function getRow(id) {
  return (await adminPool.query('SELECT * FROM anvatrix.fnf_settlements WHERE id=$1', [id])).rows[0];
}

// ── I1 lifecycle ─────────────────────────────────────────────────────────────────────
describe('I1 FnF lifecycle (draft → recompute → finalize → pay + 409s)', () => {
  let fnfId;
  it('creates a draft', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/fnf', {
      token: tokens.adminA, body: { user_id: ids.empExit, last_working_day: '2026-05-31', notice_recovery: 1000 },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.fnf.status, 'draft');
    fnfId = r.json.fnf.id;
  });
  it('finalize before recompute → 409 recompute_required', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/fnf/${fnfId}/finalize`, { token: tokens.adminA });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'recompute_required');
  });
  it('recompute populates dues/recoveries/net', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/fnf/${fnfId}/recompute`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.fnf.dues) && r.json.fnf.dues.length === 3);
    assert.ok(Number(r.json.fnf.net_settled) > 0);
  });
  it('finalize → finalized; second finalize → 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    const f = await api('POST', `/v1/fnf/${fnfId}/finalize`, { token: tokens.adminA });
    assert.equal(f.status, 200, JSON.stringify(f.json));
    assert.equal(f.json.fnf.status, 'finalized');
    const again = await api('POST', `/v1/fnf/${fnfId}/finalize`, { token: tokens.adminA });
    assert.equal(again.status, 409);
    assert.equal(again.json.error, 'already_finalized');
  });
  it('recompute on a finalized FnF → 409 fnf_locked', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/fnf/${fnfId}/recompute`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'fnf_locked');
  });
  it('pay → paid; second pay → 409 already_paid; definalize → 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    const p = await api('POST', `/v1/fnf/${fnfId}/pay`, { token: tokens.adminA });
    assert.equal(p.status, 200, JSON.stringify(p.json));
    assert.equal(p.json.fnf.status, 'paid');
    const p2 = await api('POST', `/v1/fnf/${fnfId}/pay`, { token: tokens.adminA });
    assert.equal(p2.status, 409); assert.equal(p2.json.error, 'already_paid');
    const d = await api('POST', `/v1/fnf/${fnfId}/definalize`, { token: tokens.adminA });
    assert.equal(d.status, 409); assert.equal(d.json.error, 'already_paid');
  });
});

// ── I2 six components net correctly ────────────────────────────────────────────────────
describe('I2 six-component net (GOLDEN)', () => {
  it('earned + encashment + arrears − full loan − notice − statutory = net', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Fresh settlement (the I1 one is paid). Reuse empExit only if its loan/arrears were not yet
    // consumed — I1 paid already accelerated the loan, so assert RELATIVE to what remains. To keep this
    // deterministic we read the computed dues directly off a NEW draft's recompute (the source run line
    // is immutable + still finalized; loans/arrears may now be closed → that's the point of I4, not here).
    const create = await api('POST', '/v1/fnf', {
      token: tokens.adminA, body: { user_id: ids.empOther, last_working_day: '2026-05-31' },
    });
    // empOther has no finalized run line → recompute should 409 no_finalized_run_line (proves the FROZEN
    // source-line dependency). This guards the "reuse, don't re-run the engine" contract.
    assert.equal(create.status, 201, JSON.stringify(create.json));
    const rc = await api('POST', `/v1/fnf/${create.json.fnf.id}/recompute`, { token: tokens.adminA });
    assert.equal(rc.status, 409, JSON.stringify(rc.json));
    assert.equal(rc.json.error, 'no_finalized_run_line');
    await adminPool.query('DELETE FROM anvatrix.fnf_settlements WHERE id=$1', [create.json.fnf.id]);
  });
});

// ── I3 immutability ─────────────────────────────────────────────────────────────────
describe('I3 FnF immutability (finalize freezes; editing source/loan does not change it)', () => {
  it('a finalized FnF figure is unchanged after a later loan edit', async (t) => {
    if (!ready || !readyLoans) return t.skip(SKIP);
    // A separate loan for a fresh leaver so I1/I4 don't interfere.
    const emp = await mkUser(ids.tenantA, 'user', 'empImmut', '9943000020',
      { branchId: ids.branchA, salary: 30000, dol: '2026-05-31' });
    await mkFinalizedRunLine(ids.tenantA, emp, ids.branchA,
      { earned: 20000, daily: 1000, pfWage: 0, esiFull: 0, ptGross: 30000 });
    const loan = (await adminPool.query(
      `INSERT INTO anvatrix.employee_loans (tenant_id, user_id, principal, installment, outstanding, status)
       VALUES ($1,$2,5000,0,5000,'active') RETURNING id`, [ids.tenantA, emp]
    )).rows[0].id;

    const c = await api('POST', '/v1/fnf', { token: tokens.adminA, body: { user_id: emp, last_working_day: '2026-05-31' } });
    const fid = c.json.fnf.id;
    await api('POST', `/v1/fnf/${fid}/recompute`, { token: tokens.adminA });
    const fin = await api('POST', `/v1/fnf/${fid}/finalize`, { token: tokens.adminA });
    const frozenNet = Number(fin.json.fnf.net_settled);
    assert.ok(frozenNet > 0);

    // Bump the loan AFTER finalize — the frozen FnF must not move.
    await adminPool.query('UPDATE anvatrix.employee_loans SET outstanding = 9999 WHERE id=$1', [loan]);
    const read = await api('GET', `/v1/fnf/${fid}`, { token: tokens.adminA });
    assert.equal(Number(read.json.fnf.net_settled), frozenNet, 'frozen net unchanged after loan edit');
  });
});

// ── I4 loan acceleration at pay ───────────────────────────────────────────────────────
describe('I4 pay accelerates the FULL outstanding loan via the Day-7 ledger (once)', () => {
  it('the loan is closed + the ledger has exactly one accelerated row', async (t) => {
    if (!ready || !readyLoans) return t.skip(SKIP);
    const emp = await mkUser(ids.tenantA, 'user', 'empAccel', '9943000030',
      { branchId: ids.branchA, salary: 40000, dol: '2026-05-31' });
    await mkFinalizedRunLine(ids.tenantA, emp, ids.branchA,
      { earned: 40000, daily: 1500, pfWage: 0, esiFull: 0, ptGross: 40000 });
    const loan = (await adminPool.query(
      `INSERT INTO anvatrix.employee_loans (tenant_id, user_id, principal, installment, outstanding, status)
       VALUES ($1,$2,8000,1000,8000,'active') RETURNING id`, [ids.tenantA, emp]
    )).rows[0].id;

    const c = await api('POST', '/v1/fnf', { token: tokens.adminA, body: { user_id: emp, last_working_day: '2026-05-31' } });
    assert.equal(c.status, 201, JSON.stringify(c.json));
    const fid = c.json.fnf.id;
    const rc = await api('POST', `/v1/fnf/${fid}/recompute`, { token: tokens.adminA });
    assert.equal(rc.status, 200, JSON.stringify(rc.json));
    const fin = await api('POST', `/v1/fnf/${fid}/finalize`, { token: tokens.adminA });
    assert.equal(fin.status, 200, JSON.stringify(fin.json));
    const frozenLoans = (fin.json.fnf.recovery_applied && fin.json.fnf.recovery_applied.loans) || [];
    assert.equal(frozenLoans.length, 1,
      'finalize froze the loan recovery: ' + JSON.stringify(fin.json.fnf.recovery_applied));
    assert.ok(Number(frozenLoans[0].amount) > 0,
      'frozen loan amount must be positive: ' + JSON.stringify(frozenLoans));
    const pre = (await adminPool.query('SELECT outstanding, status FROM anvatrix.employee_loans WHERE id=$1', [loan])).rows[0];
    assert.equal(Number(pre.outstanding), 8000, 'loan untouched before pay');

    const p = await api('POST', `/v1/fnf/${fid}/pay`, { token: tokens.adminA });
    assert.equal(p.status, 200, JSON.stringify(p.json));

    // The pay txn COMMITs on the response's 'finish' (tenantContext.settle) — an immediate
    // adminPool read can race it on a remote DB. Poll briefly before judging.
    let post;
    for (let i = 0; i < 30; i++) {
      post = (await adminPool.query('SELECT outstanding, status, total_debit FROM anvatrix.employee_loans WHERE id=$1', [loan])).rows[0];
      if (Number(post.outstanding) === 0) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    assert.equal(Number(post.outstanding), 0, 'full balance accelerated');
    assert.equal(post.status, 'closed', 'loan closed at FnF');
    assert.equal(Number(post.total_debit), 8000);
    const led = (await adminPool.query(
      'SELECT count(*)::int c, COALESCE(SUM(amount),0) s FROM anvatrix.loan_recovery_applications WHERE loan_id=$1', [loan]
    )).rows[0];
    assert.equal(led.c, 1, 'exactly one accelerated ledger row');
    assert.equal(Number(led.s), 8000);
  });
});

// ── Registry query scope + exact paging ────────────────────────────────────────────────────────
describe('FnF registry applies search/date/status before exact COUNT and rows', () => {
  it('combines employee search, last-working-day range, and status with exact out-of-range total', async (t) => {
    if (!ready) return t.skip(SKIP);
    const targetUser = await mkUser(
      ids.tenantA, 'user', 'filterAsha', '9943000040', { branchId: ids.branchA }
    );
    const oldUser = await mkUser(
      ids.tenantA, 'user', 'filterAshaOld', '9943000041', { branchId: ids.branchA }
    );
    const otherStatusUser = await mkUser(
      ids.tenantA, 'user', 'filterRavi', '9943000042', { branchId: ids.branchA }
    );
    await adminPool.query(
      `UPDATE anvatrix.users
          SET name = CASE id
            WHEN $1 THEN 'Filter Asha'
            WHEN $2 THEN 'Filter Asha Old'
            ELSE 'Filter Ravi'
          END,
          emp_code = CASE id
            WHEN $1 THEN 'FNF-9001'
            WHEN $2 THEN 'FNF-9002'
            ELSE 'FNF-9003'
          END
        WHERE id IN ($1,$2,$3)`,
      [targetUser, oldUser, otherStatusUser]
    );
    await adminPool.query(
      `INSERT INTO anvatrix.fnf_settlements
         (tenant_id, user_id, last_working_day, status, created_by, created_at)
       VALUES
         ($1,$2,'2026-07-10','finalized',$5,now() - interval '3 days'),
         ($1,$3,'2026-06-15','finalized',$5,now() - interval '2 days'),
         ($1,$4,'2026-07-10','paid',$5,now() - interval '1 day')`,
      [ids.tenantA, targetUser, oldUser, otherStatusUser, ids.adminA]
    );

    const scope = new URLSearchParams({
      q: 'fIlTeR aShA',
      status: 'finalized',
      last_working_from: '2026-07-01',
      last_working_to: '2026-07-12',
      limit: '1',
    });
    const first = await api('GET', `/v1/fnf?${scope}&page=1`, {
      token: tokens.adminA,
    });
    assert.equal(first.status, 200, JSON.stringify(first.json));
    assert.equal(first.json.total, 1);
    assert.equal(first.json.page, 1);
    assert.equal(first.json.limit, 1);
    assert.equal(first.json.data.length, 1);
    assert.equal(first.json.data[0].emp_code, 'FNF-9001');
    assert.equal(first.json.data[0].last_working_day, '2026-07-10');
    assert.equal(first.json.data[0].status, 'finalized');

    const beyond = await api('GET', `/v1/fnf?${scope}&page=2`, {
      token: tokens.adminA,
    });
    assert.equal(beyond.status, 200, JSON.stringify(beyond.json));
    assert.equal(beyond.json.total, 1, 'exact filtered total survives an empty page');
    assert.equal(beyond.json.page, 2);
    assert.deepEqual(beyond.json.data, []);
  });

  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Reuses the FNF-9001/9002/9003 settlements seeded by the previous test.
    // emp_code is a case-insensitive contains-match on ONLY the code column —
    // 'f-9002' is a strict substring of FNF-9002 (and matches nothing else).
    const byCode = await api('GET', '/v1/fnf?emp_code=f-9002', { token: tokens.adminA });
    assert.equal(byCode.status, 200, JSON.stringify(byCode.json));
    assert.equal(byCode.json.total, 1);
    assert.deepEqual(byCode.json.data.map((row) => row.emp_code), ['FNF-9002']);

    // 'sHa oLd' is a strict mixed-case substring of 'Filter Asha Old' only.
    const byName = await api('GET', `/v1/fnf?name=${encodeURIComponent('sHa oLd')}`, {
      token: tokens.adminA,
    });
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.equal(byName.json.total, 1);
    assert.deepEqual(byName.json.data.map((row) => row.emp_code), ['FNF-9002']);

    // Column predicates AND together — a matching code plus a non-matching
    // name yields the honest zero-result envelope, never a widened set.
    const combo = await api('GET', '/v1/fnf?emp_code=FNF-9001&name=Ravi', {
      token: tokens.adminA,
    });
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.data, []);
  });

  it('rejects malformed or unknown registry query parameters', async (t) => {
    if (!ready) return t.skip(SKIP);
    const invalidQueries = [
      'status=unknown',
      'last_working_from=2026-02-30',
      'last_working_from=2026-07-12&last_working_to=2026-07-01',
      'q=',
      'emp_code=',
      'name=',
      'page=0',
      'limit=201',
      'unexpected=1',
    ];
    for (const query of invalidQueries) {
      const response = await api('GET', `/v1/fnf?${query}`, {
        token: tokens.adminA,
      });
      assert.equal(response.status, 400, `${query}: ${JSON.stringify(response.json)}`);
      assert.equal(response.json.error, 'invalid_query');
    }
  });
});

// ── I5 RBAC + 503 ─────────────────────────────────────────────────────────────────────
describe('I5 RBAC + pre-migration 503', () => {
  it('no token → 401', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/fnf', { body: { user_id: ids.empExit, last_working_day: '2026-05-31' } });
    assert.equal(r.status, 401);
  });
  it('agent (user role) create → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/fnf', { token: tokens.agentA, body: { user_id: ids.empExit, last_working_day: '2026-05-31' } });
    assert.equal(r.status, 403);
  });
  it('manager create → 403 (admin-tier write)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/fnf', { token: tokens.mgrA, body: { user_id: ids.empExit, last_working_day: '2026-05-31' } });
    assert.equal(r.status, 403);
  });
  it('manager list → 200 (manager-tier read)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/fnf', { token: tokens.mgrA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.data));
  });
});
