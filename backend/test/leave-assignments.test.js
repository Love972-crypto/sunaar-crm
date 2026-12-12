// Effective-dated leave assignments: API ownership + direct monthly entitlement accrual.
// Live Neon; self-skips until the owner runs migrate-leave-assignments.sql + migrate:rls.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { runAccrual } = require('../src/jobs/leaveAccrualSweeper');

const PREFIX = 'zzla-test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 7);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'leave assignments not migrated -- run migrate-leave-assignments.sql + migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = {
  tenant: null, branch: null, admin: null,
  emp4: null, emp2: null, ended: null, unassigned: null,
  scheduled: null, catchup: null, backdated: null, reversal: null, flexRace: null,
  otherTenant: null, otherBranch: null, otherEmp: null,
  type: null, secondFlexType: null, catchupType: null, earnedType: null,
};
let adminToken;
let unassignedToken;
let today;

async function api(method, path, { token = adminToken, body } = {}) {
  const headers = { 'content-type': 'application/json' };
  if (token) headers.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  return {
    status: res.status,
    json: text ? JSON.parse(text) : null,
  };
}

function token(userId, tenantId, role = 'user', branchId = null) {
  return signAccessToken({
    id: userId, tenant_id: tenantId, branch_id: branchId,
    role, name: 'test', email: `${userId}@zzla.invalid`, token_version: 1,
  });
}

function dateShift(ymd, { days = 0, months = 0, monthStart = false } = {}) {
  const [year, month, day] = ymd.split('-').map(Number);
  const value = new Date(Date.UTC(year, month - 1 + months, monthStart ? 1 : day + days));
  return value.toISOString().slice(0, 10);
}

function firstOfMonth(ymd, offset = 0) {
  return dateShift(ymd, { months: offset, monthStart: true });
}

async function mkTenant(suffix) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug,name,billing_email,settings)
     VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [`${SLUG}-${suffix}`, `ZZ Leave Assignment ${suffix}`, `${SLUG}-${suffix}@zzla.invalid`]
  )).rows[0].id;
}

async function mkBranch(tenantId, suffix) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id,name,code,timezone)
     VALUES ($1,$2,$3,'Asia/Kolkata') RETURNING id`,
    [tenantId, `${SLUG}-${suffix}`, suffix.toUpperCase()]
  )).rows[0].id;
}

async function mkUser(tenantId, branchId, role = 'user') {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id,branch_id,role,name,mobile,email,password_hash,
        is_email_verified,is_active,date_of_joining)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE,'2024-01-01') RETURNING id`,
    [tenantId, branchId, role, `${SLUG}-u${seq}`,
      `9630${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zzla.invalid`, FAKE_HASH]
  )).rows[0].id;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const table of ['leave_requests', 'leave_balances',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${table} WHERE ${inT}`, like); } catch { /* optional pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  ready = (await adminPool.query(
    `SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL
              AND to_regclass('anvatrix.leave_assignment_monthly_credits') IS NOT NULL AS ready`
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = await mkTenant('a');
  ids.branch = await mkBranch(ids.tenant, 'a');
  ids.admin = await mkUser(ids.tenant, ids.branch, 'admin');
  ids.emp4 = await mkUser(ids.tenant, ids.branch);
  ids.emp2 = await mkUser(ids.tenant, ids.branch);
  ids.ended = await mkUser(ids.tenant, ids.branch);
  ids.unassigned = await mkUser(ids.tenant, ids.branch);
  ids.scheduled = await mkUser(ids.tenant, ids.branch);
  ids.catchup = await mkUser(ids.tenant, ids.branch);
  ids.backdated = await mkUser(ids.tenant, ids.branch);
  ids.reversal = await mkUser(ids.tenant, ids.branch);
  ids.flexRace = await mkUser(ids.tenant, ids.branch);
  ids.otherTenant = await mkTenant('b');
  ids.otherBranch = await mkBranch(ids.otherTenant, 'b');
  ids.otherEmp = await mkUser(ids.otherTenant, ids.otherBranch);
  adminToken = token(ids.admin, ids.tenant, 'admin', ids.branch);
  unassignedToken = token(ids.unassigned, ids.tenant, 'user', ids.branch);
  today = (await adminPool.query(
    "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date,'YYYY-MM-DD') AS d"
  )).rows[0].d;
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); } finally {
    if (server) await new Promise((resolve) => server.close(resolve));
    await adminPool.end();
  }
});

describe('effective-dated employee leave assignments', () => {
  it('creates a direct 4/month flexible-off type and rejects an invalid flexible policy', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bad = await api('POST', '/v1/leave/types', { body: {
      key: 'BADFLEX', name: 'Bad flexible leave', is_paid: false,
      default_entitlement_amount: 4, accrual_pattern: 'monthly', is_flexible_off: true,
    } });
    assert.equal(bad.status, 400);

    const tooManyMonthlyDays = await api('POST', '/v1/leave/types', { body: {
      key: 'BADMONTH', name: 'Impossible monthly leave', is_paid: true,
      default_entitlement_amount: 32, accrual_pattern: 'monthly', is_flexible_off: false,
    } });
    assert.equal(tooManyMonthlyDays.status, 400);

    const made = await api('POST', '/v1/leave/types', { body: {
      key: 'FLEXOFF', name: 'Flexible monthly off', is_paid: true,
      default_entitlement_amount: 4, accrual_pattern: 'monthly', is_flexible_off: true,
    } });
    assert.equal(made.status, 201, JSON.stringify(made.json));
    ids.type = made.json.leave_type.id;
    assert.equal(Number(made.json.leave_type.default_entitlement_amount), 4);
    assert.equal(Number(made.json.leave_type.default_annual_quota), 48,
      'legacy annual field is synchronized, not used by assigned accrual');
    assert.equal(made.json.leave_type.is_flexible_off, true);
    assert.equal(made.json.leave_type.assigned_count, 0);

    const second = await api('POST', '/v1/leave/types', { body: {
      key: 'FLEXTWO', name: 'Second flexible monthly off', is_paid: true,
      default_entitlement_amount: 2, accrual_pattern: 'monthly', is_flexible_off: true,
    } });
    assert.equal(second.status, 201, JSON.stringify(second.json));
    ids.secondFlexType = second.json.leave_type.id;

    const catchup = await api('POST', '/v1/leave/types', { body: {
      key: 'MONTHLY4', name: 'Monthly four-day leave', is_paid: true,
      default_entitlement_amount: 4, accrual_pattern: 'monthly', is_flexible_off: false,
    } });
    assert.equal(catchup.status, 201, JSON.stringify(catchup.json));
    ids.catchupType = catchup.json.leave_type.id;

    const badEarned = await api('POST', '/v1/leave/types', { body: {
      key: 'BADUNIT', name: 'Bad earned unit', is_paid: true,
      default_entitlement_amount: 2, accrual_pattern: 'per_present_days',
      accrual_every_n_present_days: 20,
    } });
    assert.equal(badEarned.status, 400);
    const earned = await api('POST', '/v1/leave/types', { body: {
      key: 'EARNONE', name: 'Earn one day', is_paid: true,
      default_entitlement_amount: 1, accrual_pattern: 'per_present_days',
      accrual_every_n_present_days: 20,
    } });
    assert.equal(earned.status, 201, JSON.stringify(earned.json));
    ids.earnedType = earned.json.leave_type.id;
  });

  it('supports single + bulk assignment, list contract, effective end, and tenant isolation', async (t) => {
    if (!ready) return t.skip(SKIP);
    const one = await api('POST', `/v1/leave/types/${ids.type}/assignments`, { body: {
      user_ids: [ids.emp4], entitlement_amount: 4,
      effective_from: '2025-01-01',
    } });
    assert.equal(one.status, 201, JSON.stringify(one.json));
    assert.equal(one.json.assigned, 1);
    assert.equal(Number(one.json.assignments[0].entitlement_amount), 4);

    const duplicateFlexiblePolicy = await api(
      'POST', `/v1/leave/types/${ids.secondFlexType}/assignments`, { body: {
        user_ids: [ids.emp4], entitlement_amount: 2,
        effective_from: '2025-01-01',
      } }
    );
    assert.equal(duplicateFlexiblePolicy.status, 409, JSON.stringify(duplicateFlexiblePolicy.json));
    assert.equal(duplicateFlexiblePolicy.json.error, 'flexible_off_assignment_overlap');

    const bulk = await api('POST', `/v1/leave/types/${ids.type}/assignments`, { body: {
      user_ids: [ids.emp2, ids.ended], entitlement_amount: 2,
      effective_from: '2025-01-01',
    } });
    assert.equal(bulk.status, 201, JSON.stringify(bulk.json));
    assert.equal(bulk.json.assigned, 2);

    const crossTenant = await api('POST', `/v1/leave/types/${ids.type}/assignments`, { body: {
      user_ids: [ids.otherEmp], entitlement_amount: 4,
      effective_from: '2025-01-01',
    } });
    assert.equal(crossTenant.status, 404, 'another tenant employee is never assignable');

    const ended = await api('DELETE', `/v1/leave/types/${ids.type}/assignments`, { body: {
      user_ids: [ids.ended], effective_to: '2025-12-31',
    } });
    assert.equal(ended.status, 200, JSON.stringify(ended.json));
    assert.equal(ended.json.ended, 1);

    const list = await api('GET', `/v1/leave/types/${ids.type}/assignments?page=1&limit=20`);
    assert.equal(list.status, 200, JSON.stringify(list.json));
    assert.equal(list.json.total, 3);
    assert.equal(list.json.assignments.length, 3);
    for (const row of list.json.assignments) {
      assert.ok(Object.hasOwn(row, 'employee_name'));
      assert.ok(Object.hasOwn(row, 'employee_code'));
      assert.ok(Object.hasOwn(row, 'branch_name'));
      assert.ok(Object.hasOwn(row, 'effective_from'));
      assert.ok(Object.hasOwn(row, 'effective_to'));
      assert.ok(Object.hasOwn(row, 'accrual_pattern'));
      assert.ok(Object.hasOwn(row, 'is_flexible_off'));
      assert.ok(Object.hasOwn(row, 'cancelled_at'));
    }

    const types = await api('GET', '/v1/leave/types');
    const type = types.json.leave_types.find((x) => x.id === ids.type);
    assert.equal(type.assigned_count, 2, 'ended historical assignment is not current');
  });

  it('uses resolved snapshots, forces earned amount one, and soft-cancels future rows', async (t) => {
    if (!ready) return t.skip(SKIP);
    const futureFrom = firstOfMonth(today, 1);
    const futureTo = dateShift(futureFrom, { days: 14 });
    const scheduled = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.scheduled], entitlement_amount: 4,
        effective_from: futureFrom, effective_to: futureTo,
      } }
    );
    assert.equal(scheduled.status, 201, JSON.stringify(scheduled.json));
    const row = scheduled.json.assignments[0];
    assert.equal(row.accrual_pattern, 'monthly');
    assert.equal(row.is_flexible_off, false);
    assert.equal(row.cancelled_at, null);

    const cancelled = await api(
      'DELETE', `/v1/leave/types/${ids.catchupType}/assignments/${row.id}`
    );
    assert.equal(cancelled.status, 200, JSON.stringify(cancelled.json));
    assert.equal(cancelled.json.cancelled, 1);
    const listed = await api(
      'GET', `/v1/leave/types/${ids.catchupType}/assignments?page=1&limit=20`
    );
    const cancelledRow = listed.json.assignments.find((x) => x.id === row.id);
    assert.ok(cancelledRow.cancelled_at, 'cancel remains visible as an audit row');

    const corrected = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.scheduled], entitlement_amount: 4,
        effective_from: futureFrom, effective_to: futureTo,
      } }
    );
    assert.equal(corrected.status, 201, JSON.stringify(corrected.json));
    const cancelledAgain = await api(
      'DELETE',
      `/v1/leave/types/${ids.catchupType}/assignments/${corrected.json.assignments[0].id}`
    );
    assert.equal(cancelledAgain.status, 200);

    const invalidEarned = await api(
      'POST', `/v1/leave/types/${ids.earnedType}/assignments`, { body: {
        user_ids: [ids.scheduled], entitlement_amount: 0,
        effective_from: '2025-01-01',
      } }
    );
    assert.equal(invalidEarned.status, 400);
    const validEarned = await api(
      'POST', `/v1/leave/types/${ids.earnedType}/assignments`, { body: {
        user_ids: [ids.scheduled], entitlement_amount: 1,
        effective_from: '2025-01-01',
      } }
    );
    assert.equal(validEarned.status, 201, JSON.stringify(validEarned.json));
    const cannotCancelStarted = await api(
      'DELETE',
      `/v1/leave/types/${ids.earnedType}/assignments/${validEarned.json.assignments[0].id}`
    );
    assert.equal(cannotCancelStarted.status, 409);
    assert.equal(cannotCancelStarted.json.error, 'assignment_already_effective');
  });

  it('serializes cross-type flexible assignment and keeps the DB exclusion fence', async (t) => {
    if (!ready) return t.skip(SKIP);
    const body = {
      user_ids: [ids.flexRace], entitlement_amount: 2, effective_from: '2025-01-01',
    };
    const results = await Promise.all([
      api('POST', `/v1/leave/types/${ids.type}/assignments`, { body }),
      api('POST', `/v1/leave/types/${ids.secondFlexType}/assignments`, { body }),
    ]);
    assert.deepEqual(results.map((r) => r.status).sort(), [201, 409]);
    const count = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.employee_leave_assignments
        WHERE tenant_id=$1 AND user_id=$2 AND is_flexible_off AND cancelled_at IS NULL`,
      [ids.tenant, ids.flexRace]
    );
    assert.equal(count.rows[0].n, 1);
    const fence = await adminPool.query(
      `SELECT 1 FROM pg_constraint
        WHERE conrelid='anvatrix.employee_leave_assignments'::regclass
          AND conname='ex_employee_flexible_off_assignment_dates'`
    );
    assert.equal(fence.rowCount, 1);
  });

  it('hides an unassigned new type and rejects an unassigned leave request', async (t) => {
    if (!ready) return t.skip(SKIP);
    const balance = await api('GET', '/v1/leave/balance', { token: unassignedToken });
    assert.equal(balance.status, 200, JSON.stringify(balance.json));
    assert.equal(balance.json.balances.some((x) => x.leave_type_id === ids.type), false);

    const request = await api('POST', '/v1/leave/requests', {
      token: unassignedToken,
      body: {
        leave_type_id: ids.type, from_date: '2032-06-07', to_date: '2032-06-07',
        is_half_day: false, reason: 'not assigned',
      },
    });
    assert.equal(request.status, 422, JSON.stringify(request.json));
    assert.equal(request.json.error, 'leave_not_assigned');
  });

  it('posts a late current-month assignment once through the credit ledger', async (t) => {
    if (!ready) return t.skip(SKIP);
    const month = firstOfMonth(today);
    assert.equal(await runAccrual({
      tenantId: ids.tenant, asOfDate: month, settings: {},
    }), 'credited');
    const assigned = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.catchup], entitlement_amount: 4, effective_from: month,
      } }
    );
    assert.equal(assigned.status, 201, JSON.stringify(assigned.json));
    const assignmentId = assigned.json.assignments[0].id;
    const ledger = await adminPool.query(
      `SELECT credited_amount, source FROM anvatrix.leave_assignment_monthly_credits
        WHERE tenant_id=$1 AND assignment_id=$2`,
      [ids.tenant, assignmentId]
    );
    assert.equal(ledger.rowCount, 1);
    assert.equal(Number(ledger.rows[0].credited_amount), 4);
    assert.equal(ledger.rows[0].source, 'assignment_catchup');

    const retry = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.catchup], entitlement_amount: 4, effective_from: month,
      } }
    );
    assert.equal(retry.status, 409);
    assert.equal(await runAccrual({
      tenantId: ids.tenant, asOfDate: month, settings: {},
    }), 'already-ran');
    const unchanged = await adminPool.query(
      `SELECT count(*)::int AS n, SUM(credited_amount)::numeric AS amount
         FROM anvatrix.leave_assignment_monthly_credits
        WHERE tenant_id=$1 AND assignment_id=$2`,
      [ids.tenant, assignmentId]
    );
    assert.equal(unchanged.rows[0].n, 1);
    assert.equal(Number(unchanged.rows[0].amount), 4);
  });

  it('catches up every already-claimed backdated month using each stored run', async (t) => {
    if (!ready) return t.skip(SKIP);
    const from = firstOfMonth(today, -2);
    const middle = firstOfMonth(today, -1);
    const current = firstOfMonth(today);
    for (const month of [from, middle, current]) {
      // eslint-disable-next-line no-await-in-loop
      const result = await runAccrual({
        tenantId: ids.tenant, asOfDate: month, settings: {},
      });
      assert.ok(['credited', 'already-ran'].includes(result));
    }
    const assigned = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.backdated], entitlement_amount: 4, effective_from: from,
      } }
    );
    assert.equal(assigned.status, 201, JSON.stringify(assigned.json));
    const ledger = await adminPool.query(
      `SELECT count(*)::int AS n, SUM(credited_amount)::numeric AS amount,
              count(DISTINCT accrual_run_id)::int AS runs
         FROM anvatrix.leave_assignment_monthly_credits
        WHERE tenant_id=$1 AND assignment_id=$2`,
      [ids.tenant, assigned.json.assignments[0].id]
    );
    assert.equal(ledger.rows[0].n, 3);
    assert.equal(ledger.rows[0].runs, 3);
    assert.equal(Number(ledger.rows[0].amount), 12);
  });

  it('future cancellation reverses only available posted credit and records retained usage', async (t) => {
    if (!ready) return t.skip(SKIP);
    const month = firstOfMonth(today);
    const run = await runAccrual({
      tenantId: ids.tenant, asOfDate: month, settings: {},
    });
    assert.ok(['credited', 'already-ran'].includes(run));
    const futureFrom = dateShift(today, { days: 2 });
    if (firstOfMonth(futureFrom) !== month) {
      return t.skip('requires at least two days remaining in the tenant-local month');
    }
    const assigned = await api(
      'POST', `/v1/leave/types/${ids.catchupType}/assignments`, { body: {
        user_ids: [ids.reversal], entitlement_amount: 4, effective_from: futureFrom,
      } }
    );
    assert.equal(assigned.status, 201, JSON.stringify(assigned.json));
    const assignmentId = assigned.json.assignments[0].id;
    const credit = (await adminPool.query(
      `SELECT c.credited_amount, c.fy_start_date
         FROM anvatrix.leave_assignment_monthly_credits c
        WHERE c.tenant_id=$1 AND c.assignment_id=$2`,
      [ids.tenant, assignmentId]
    )).rows[0];
    const creditAmount = Number(credit.credited_amount);
    const consumed = 0.1;
    assert.ok(creditAmount > consumed);
    await adminPool.query(
      `UPDATE anvatrix.leave_balances SET used=$1
        WHERE tenant_id=$2 AND user_id=$3 AND leave_type_id=$4
          AND fy_start_date=$5`,
      [consumed, ids.tenant, ids.reversal, ids.catchupType, credit.fy_start_date]
    );
    const cancelled = await api(
      'DELETE', `/v1/leave/types/${ids.catchupType}/assignments/${assignmentId}`
    );
    assert.equal(cancelled.status, 200, JSON.stringify(cancelled.json));
    assert.equal(cancelled.json.cancelled, 1);
    assert.equal(Number(cancelled.json.retained_consumed_amount), consumed);
    // The ledger is NUMERIC(_,2), so the API answers at two decimals. The expectation has to be
    // computed at the same precision - a raw JS subtraction here yields 0.29000000000000004 and
    // would fail against a perfectly correct 0.29.
    assert.equal(
      Number(cancelled.json.reversed_amount),
      Math.round((creditAmount - consumed) * 100) / 100
    );
    const audit = (await adminPool.query(
      `SELECT reversed_amount, retained_consumed_amount, reversed_at
         FROM anvatrix.leave_assignment_monthly_credits
        WHERE tenant_id=$1 AND assignment_id=$2`,
      [ids.tenant, assignmentId]
    )).rows[0];
    assert.ok(audit.reversed_at);
    assert.equal(Number(audit.retained_consumed_amount), consumed);
    const balance = (await adminPool.query(
      `SELECT accrued, closing FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3
          AND fy_start_date=$4`,
      [ids.tenant, ids.reversal, ids.catchupType, credit.fy_start_date]
    )).rows[0];
    assert.equal(Number(balance.accrued), consumed);
    assert.equal(Number(balance.closing), 0);
  });

  it('serializes assignment creation with the monthly sweeper in either race order', async (t) => {
    if (!ready) return t.skip(SKIP);
    const raceTenant = await mkTenant('race');
    const raceBranch = await mkBranch(raceTenant, 'race');
    const raceAdmin = await mkUser(raceTenant, raceBranch, 'admin');
    const raceEmployee = await mkUser(raceTenant, raceBranch);
    const raceToken = token(raceAdmin, raceTenant, 'admin', raceBranch);
    const type = await api('POST', '/v1/leave/types', {
      token: raceToken,
      body: {
        key: 'RACEMONTH', name: 'Race monthly leave', is_paid: true,
        default_entitlement_amount: 3, accrual_pattern: 'monthly',
      },
    });
    assert.equal(type.status, 201, JSON.stringify(type.json));
    const month = firstOfMonth(today);
    const [run, assignment] = await Promise.all([
      runAccrual({ tenantId: raceTenant, asOfDate: month, settings: {} }),
      api('POST', `/v1/leave/types/${type.json.leave_type.id}/assignments`, {
        token: raceToken,
        body: {
          user_ids: [raceEmployee], entitlement_amount: 3, effective_from: month,
        },
      }),
    ]);
    assert.equal(run, 'credited');
    assert.equal(assignment.status, 201, JSON.stringify(assignment.json));
    const ledger = await adminPool.query(
      `SELECT count(*)::int AS n, SUM(credited_amount)::numeric AS amount
         FROM anvatrix.leave_assignment_monthly_credits
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`,
      [raceTenant, raceEmployee, type.json.leave_type.id]
    );
    assert.equal(ledger.rows[0].n, 1);
    assert.equal(Number(ledger.rows[0].amount), 3);
    const balance = await adminPool.query(
      `SELECT accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3`,
      [raceTenant, raceEmployee, type.json.leave_type.id]
    );
    assert.equal(Number(balance.rows[0].accrued), 3);
  });

  it('credits direct 4/month vs 2/month exactly once', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal(await runAccrual({
      tenantId: ids.tenant, asOfDate: '2032-06-01', settings: {},
    }), 'credited');
    const balances = await adminPool.query(
      `SELECT user_id, accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND leave_type_id=$2 AND fy_start_date='2032-04-01'`,
      [ids.tenant, ids.type]
    );
    const byUser = new Map(balances.rows.map((r) => [r.user_id, Number(r.accrued)]));
    assert.equal(byUser.get(ids.emp4), 4);
    assert.equal(byUser.get(ids.emp2), 2);
    assert.equal(byUser.has(ids.ended), false);
    assert.equal(byUser.has(ids.unassigned), false);
    assert.equal(await runAccrual({
      tenantId: ids.tenant, asOfDate: '2032-06-01', settings: {},
    }), 'already-ran');
    const after = await adminPool.query(
      `SELECT user_id, accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND leave_type_id=$2 AND fy_start_date='2032-04-01'`,
      [ids.tenant, ids.type]
    );
    assert.deepEqual(
      new Map(after.rows.map((r) => [r.user_id, Number(r.accrued)])), byUser,
      'retry cannot double-credit either assignment'
    );
  });
});
