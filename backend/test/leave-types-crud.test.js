// ============================================================================
// Leave Policy — /v1/leave/types CRUD + visibility/no-cap wiring in /v1/leave.
// Live Neon, zzltc-test- prefix, FK-safe teardown, HTTP-driven (mirrors leave-requests.test.js).
// SELF-SKIPS until migrate-leave-policy.sql has run (needs leave_types.is_active).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzltc-test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'leave policy not migrated — run: node db/run-sql.js migrate-leave-policy.sql';

let ready = false;
let assignmentsReady = false;
let deleteSafetyReady = false;
let server;
let BASE;
let seq = 0;
const ids = {
  tenant: null, branch: null, admin: null, manager: null, emp: null,
  sysType: null, ulType: null,
};
const tok = {};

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
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['notifications', 'leave_requests', 'leave_balances',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active, date_of_joining)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE,'2024-01-01') RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9640${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zzltc.invalid`, FAKE_HASH]
  )).rows[0].id;
}
function token(id, { role = 'user', branchId } = {}) {
  return signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: 'u', email: 'u@zzltc.invalid', token_version: 1 });
}

async function assignType(userId, leaveTypeId) {
  if (!assignmentsReady) return;
  await adminPool.query(
    `INSERT INTO anvatrix.employee_leave_assignments
       (tenant_id,user_id,leave_type_id,effective_from,entitlement_amount,
        accrual_pattern,accrual_every_n_present_days,is_flexible_off,assignment_source)
     SELECT $1,$2,lt.id,'1900-01-01',lt.default_entitlement_amount,
            lt.accrual_pattern,lt.accrual_every_n_present_days,lt.is_flexible_off,'system'
       FROM anvatrix.leave_types lt WHERE lt.tenant_id=$1 AND lt.id=$3`,
    [ids.tenant, userId, leaveTypeId]
  );
}

before(async () => {
  ready = (await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types' AND column_name='is_active'`
  )).rows.length > 0;
  assignmentsReady = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS ready"
  )).rows[0].ready === true;
  deleteSafetyReady = (await adminPool.query(
    `SELECT count(*) = 4 AS ready
       FROM (VALUES
         ('leave_requests', 'leave_requests_tenant_leave_type_fk'),
         ('leave_balances', 'leave_balances_tenant_leave_type_fk'),
         ('employee_leave_assignments', 'ela_tenant_leave_type_fk'),
         ('leave_assignment_monthly_credits', 'lamc_tenant_leave_type_fk')
       ) AS expected(table_name, constraint_name)
      WHERE EXISTS (
        SELECT 1
          FROM pg_constraint AS fk
         WHERE fk.conrelid=to_regclass(format('anvatrix.%I', expected.table_name))
           AND fk.conname=expected.constraint_name
           AND fk.contype='f'
           AND fk.confrelid='anvatrix.leave_types'::regclass
           AND fk.confdeltype='r'
           AND fk.confupdtype='a'
           AND fk.confmatchtype='s'
           AND NOT fk.condeferrable
           AND NOT fk.condeferred
           AND fk.convalidated
           AND fk.conkey=ARRAY[
             (SELECT a.attnum FROM pg_attribute AS a
               WHERE a.attrelid=fk.conrelid AND a.attname='tenant_id'
                 AND a.attnum>0 AND NOT a.attisdropped),
             (SELECT a.attnum FROM pg_attribute AS a
               WHERE a.attrelid=fk.conrelid AND a.attname='leave_type_id'
                 AND a.attnum>0 AND NOT a.attisdropped)
           ]::SMALLINT[]
           AND fk.confkey=ARRAY[
             (SELECT a.attnum FROM pg_attribute AS a
               WHERE a.attrelid=fk.confrelid AND a.attname='tenant_id'
                 AND a.attnum>0 AND NOT a.attisdropped),
             (SELECT a.attnum FROM pg_attribute AS a
               WHERE a.attrelid=fk.confrelid AND a.attname='id'
                 AND a.attnum>0 AND NOT a.attisdropped)
           ]::SMALLINT[]
      )`
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings) VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [SLUG, 'ZZLTC Policy', `${SLUG}@zzltc.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ','Asia/Kolkata') RETURNING id`,
    [ids.tenant, `${SLUG}-hq`]
  )).rows[0].id;
  ids.admin = await mkUser({ role: 'admin' });
  ids.manager = await mkUser({ role: 'manager', branchId: ids.branch });
  ids.emp = await mkUser({ role: 'user', branchId: ids.branch });
  tok.admin = token(ids.admin, { role: 'admin' });
  tok.manager = token(ids.manager, { role: 'manager', branchId: ids.branch });
  tok.emp = token(ids.emp, { role: 'user', branchId: ids.branch });
  // A bulk-adjust system marker row, exactly as attendance.js ensureSystemLeaveType writes it.
  ids.sysType = (await adminPool.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, is_paid)
     VALUES ($1,'SYS_ADJ_PL','Adjusted Paid Leave',0,TRUE) RETURNING id`,
    [ids.tenant]
  )).rows[0].id;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (ready) await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('Leave Policy — /v1/leave/types CRUD', () => {
  it('create: earned type with N; duplicate key 409; SYS_ prefix 400; missing N 400; RBAC', async (t) => {
    if (!ready) return t.skip(SKIP);
    const create = (body, token = tok.admin) => api('POST', '/v1/leave/types', { token, body });

    const ok = await create({ key: 'EARN', name: 'Attendance Earned', default_annual_quota: 0, accrual_pattern: 'per_present_days', accrual_every_n_present_days: 20 });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
    assert.equal(ok.json.leave_type.accrual_every_n_present_days, 20);
    assert.equal(ok.json.leave_type.is_paid, true, 'is_paid defaults true');
    assert.equal(ok.json.leave_type.is_active, true, 'is_active defaults true');

    assert.equal((await create({ key: 'EARN', name: 'Dup', default_annual_quota: 0, accrual_pattern: 'annual' })).status, 409, 'duplicate key');
    const sys = await create({ key: 'SYS_FOO', name: 'Nope', default_annual_quota: 0, accrual_pattern: 'annual' });
    assert.equal(sys.status, 400);
    assert.equal(sys.json.error, 'reserved_key');
    const ul = await create({
      key: 'UL', name: 'Company Unpaid Leave', is_paid: false,
      default_annual_quota: 0, accrual_pattern: 'annual',
    });
    assert.equal(ul.status, 201, JSON.stringify(ul.json));
    ids.ulType = ul.json.leave_type.id;
    const compoff = await create({
      key: 'COMP_OFF', name: 'Cannot recreate payroll identity',
      default_annual_quota: 0, accrual_pattern: 'annual',
    });
    assert.equal(compoff.status, 400);
    assert.equal(compoff.json.error, 'reserved_key');
    assert.equal((await create({ key: 'EARN2', name: 'No N', default_annual_quota: 0, accrual_pattern: 'per_present_days' })).status, 400, 'earned needs N');
    assert.equal((await create({ key: 'MGR', name: 'x', default_annual_quota: 1, accrual_pattern: 'annual' }, tok.manager)).status, 403, 'manager cannot write');
    assert.equal((await api('GET', '/v1/leave/types', { token: tok.emp })).status, 403, 'plain user cannot read config');
  });

  it('list: manager-readable, SYS rows invisible, usage counts present', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/leave/types', { token: tok.manager });
    assert.equal(res.status, 200);
    const keys = res.json.leave_types.map((x) => x.key);
    assert.ok(keys.includes('EARN'), 'custom type listed');
    assert.ok(!keys.some((k) => k.startsWith('SYS_')), 'SYS_ rows hidden from the config list');
    assert.ok('requests_count' in res.json.leave_types[0], 'usage counts included');
    assert.ok('can_delete' in res.json.leave_types[0], 'server-authored delete safety included');
  });

  it('permanent delete: archive-first, unused-only, RBAC, SYS and payroll protection', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!deleteSafetyReady) return t.skip('leave delete-safety schema not migrated');
    const createBody = {
      key: 'DELETE_ME', name: 'Unused policy', default_annual_quota: 1,
      accrual_pattern: 'annual',
    };
    const made = await api('POST', '/v1/leave/types', { token: tok.admin, body: createBody });
    assert.equal(made.status, 201, JSON.stringify(made.json));
    const id = made.json.leave_type.id;

    const activeAttempt = await api('DELETE', `/v1/leave/types/${id}/permanent`, {
      token: tok.admin,
    });
    assert.equal(activeAttempt.status, 409);
    assert.equal(activeAttempt.json.error, 'leave_type_must_be_archived');

    assert.equal((await api('DELETE', `/v1/leave/types/${id}`, { token: tok.admin })).status, 200);
    const archived = await api('GET', '/v1/leave/types?active=false', { token: tok.admin });
    const archivedRow = archived.json.leave_types.find((row) => row.id === id);
    assert.equal(archivedRow.can_delete, true, 'unused archived type is deletable');
    assert.equal((await api('DELETE', `/v1/leave/types/${id}/permanent`, {
      token: tok.manager,
    })).status, 403, 'manager cannot permanently delete');

    const removed = await api('DELETE', `/v1/leave/types/${id}/permanent`, { token: tok.admin });
    assert.equal(removed.status, 200, JSON.stringify(removed.json));
    assert.equal(removed.json.deleted, true);
    const after = await api('GET', '/v1/leave/types', { token: tok.admin });
    assert.ok(!after.json.leave_types.some((row) => row.id === id));

    const reused = await api('POST', '/v1/leave/types', { token: tok.admin, body: createBody });
    assert.equal(reused.status, 201, 'permanent delete releases the company policy code');

    assert.equal((await api('DELETE', `/v1/leave/types/${ids.sysType}/permanent`, {
      token: tok.admin,
    })).status, 404, 'SYS_ types stay hidden');

    // UL is an ordinary company-authored policy: archive and permanent deletion are allowed.
    assert.ok(ids.ulType);
    assert.equal((await api('DELETE', `/v1/leave/types/${ids.ulType}`, {
      token: tok.admin,
    })).status, 200);
    const archivedUl = await api('GET', '/v1/leave/types?active=false', { token: tok.admin });
    assert.equal(archivedUl.json.leave_types.find((row) => row.id === ids.ulType).can_delete, true);
    const deletedUl = await api('DELETE', `/v1/leave/types/${ids.ulType}/permanent`, {
      token: tok.admin,
    });
    assert.equal(deletedUl.status, 200, JSON.stringify(deletedUl.json));

    // Simulate a legacy/corrupt payroll identity. Archive is always allowed; restore must
    // atomically reconcile every payroll-critical field before making it active again.
    const compoffId = (await adminPool.query(
      `INSERT INTO anvatrix.leave_types
         (tenant_id,key,name,is_paid,is_active,default_annual_quota,
          default_entitlement_amount,is_flexible_off,accrual_pattern,
          accrual_every_n_present_days,encashable_on_exit,is_encashable,is_compoff)
       VALUES ($1,'COMP_OFF','Legacy Comp Off',FALSE,TRUE,7,7,FALSE,'annual',
               NULL,TRUE,TRUE,FALSE)
       RETURNING id`,
      [ids.tenant]
    )).rows[0].id;
    const compoffDelete = await api('DELETE', `/v1/leave/types/${compoffId}/permanent`, {
      token: tok.admin,
    });
    assert.equal(compoffDelete.status, 409);
    assert.equal(compoffDelete.json.error, 'system_leave_type');

    const archiveCompoff = await api('DELETE', `/v1/leave/types/${compoffId}`, {
      token: tok.admin,
    });
    assert.equal(archiveCompoff.status, 200, JSON.stringify(archiveCompoff.json));
    const restoreCompoff = await api('PATCH', `/v1/leave/types/${compoffId}`, {
      token: tok.admin,
      body: { is_active: true },
    });
    assert.equal(restoreCompoff.status, 200, JSON.stringify(restoreCompoff.json));
    assert.equal(restoreCompoff.json.system_policy_reconciled, true);
    const canonical = (await adminPool.query(
      `SELECT is_active,is_paid,default_annual_quota,default_entitlement_amount,
              is_flexible_off,accrual_pattern,accrual_every_n_present_days,
              encashable_on_exit,is_encashable,is_compoff
         FROM anvatrix.leave_types WHERE tenant_id=$1 AND id=$2`,
      [ids.tenant, compoffId]
    )).rows[0];
    assert.deepEqual({
      ...canonical,
      default_annual_quota: Number(canonical.default_annual_quota),
      default_entitlement_amount: Number(canonical.default_entitlement_amount),
    }, {
      is_active: true,
      is_paid: true,
      default_annual_quota: 0,
      default_entitlement_amount: 1,
      is_flexible_off: false,
      accrual_pattern: 'on_earn',
      accrual_every_n_present_days: null,
      encashable_on_exit: false,
      is_encashable: false,
      is_compoff: true,
    });

    const corruptCompoff = await api('PATCH', `/v1/leave/types/${compoffId}`, {
      token: tok.admin,
      body: { default_annual_quota: 5 },
    });
    assert.equal(corruptCompoff.status, 409);
    assert.equal(corruptCompoff.json.error, 'system_leave_type');
    assert.equal((await api('PATCH', `/v1/leave/types/${compoffId}`, {
      token: tok.admin,
      body: { is_active: false },
    })).status, 200, 'COMP_OFF may be archived after use is disabled');
  });

  it('permanent delete preserves request, assignment, balance and credit history', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!deleteSafetyReady) return t.skip('leave delete-safety schema not migrated');
    const made = await api('POST', '/v1/leave/types', {
      token: tok.admin,
      body: {
        key: 'KEEP_HIST', name: 'Historical policy', default_annual_quota: 5,
        accrual_pattern: 'annual',
      },
    });
    assert.equal(made.status, 201, JSON.stringify(made.json));
    const id = made.json.leave_type.id;
    await assignType(ids.emp, id);
    const request = await api('POST', '/v1/leave/requests', {
      token: tok.emp,
      body: { leave_type_id: id, from_date: '2026-12-15', to_date: '2026-12-15' },
    });
    assert.equal(request.status, 201, JSON.stringify(request.json));
    assert.equal((await api('DELETE', `/v1/leave/types/${id}`, { token: tok.admin })).status, 200);

    const archived = await api('GET', '/v1/leave/types?active=false', { token: tok.admin });
    assert.equal(archived.json.leave_types.find((row) => row.id === id).can_delete, false);
    const blocked = await api('DELETE', `/v1/leave/types/${id}/permanent`, { token: tok.admin });
    assert.equal(blocked.status, 409);
    assert.equal(blocked.json.error, 'leave_type_has_history');
    assert.ok(Number(blocked.json.details.requests) > 0);
    assert.ok(Number(blocked.json.details.balances) > 0);
    if (assignmentsReady) assert.ok(Number(blocked.json.details.assignments) > 0);
  });

  it('patch: key immutable; SYS 404; leaving earned pattern auto-nulls N', async (t) => {
    if (!ready) return t.skip(SKIP);
    const earn = (await adminPool.query(
      "SELECT id FROM anvatrix.leave_types WHERE tenant_id=$1 AND key='EARN'", [ids.tenant]
    )).rows[0].id;

    assert.equal((await api('PATCH', `/v1/leave/types/${earn}`, { token: tok.admin, body: { key: 'NEWKEY' } })).status, 400, 'key is immutable (.strict)');
    assert.equal((await api('PATCH', `/v1/leave/types/${ids.sysType}`, { token: tok.admin, body: { name: 'x' } })).status, 404, 'SYS rows 404 on write');

    const sw = await api('PATCH', `/v1/leave/types/${earn}`, { token: tok.admin, body: { accrual_pattern: 'annual', default_annual_quota: 6 } });
    assert.equal(sw.status, 200, JSON.stringify(sw.json));
    assert.equal(sw.json.leave_type.accrual_every_n_present_days, null, 'stale divisor auto-nulled');
    // switch back for later tests
    const back = await api('PATCH', `/v1/leave/types/${earn}`, { token: tok.admin, body: { accrual_pattern: 'per_present_days', accrual_every_n_present_days: 15 } });
    assert.equal(back.status, 200);
    assert.equal(back.json.leave_type.accrual_every_n_present_days, 15);
  });

  it('quota PATCH on an annual type adjusts this-FY materialized rows immediately + uniformly', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mk = await api('POST', '/v1/leave/types', {
      token: tok.admin,
      body: { key: 'QCL', name: 'Quota CL', default_annual_quota: 10, accrual_pattern: 'annual' },
    });
    assert.equal(mk.status, 201);
    const qcl = mk.json.leave_type.id;
    await assignType(ids.emp, qcl);

    // Employee files → the balance row materializes with accrued = 10 (lazy-provision).
    const req1 = await api('POST', '/v1/leave/requests', {
      token: tok.emp,
      body: { leave_type_id: qcl, from_date: '2026-08-10', to_date: '2026-08-11' },
    });
    assert.equal(req1.status, 201, JSON.stringify(req1.json));

    const upd = await api('PATCH', `/v1/leave/types/${qcl}`, { token: tok.admin, body: { default_annual_quota: 15 } });
    assert.equal(upd.status, 200);
    assert.equal(upd.json.quota_adjusted_rows, assignmentsReady ? 0 : 1,
      assignmentsReady ? 'assigned policy snapshot stays unchanged' : 'legacy balance adjusted');
    const row = (await adminPool.query(
      'SELECT accrued FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3',
      [ids.tenant, ids.emp, qcl]
    )).rows[0];
    assert.equal(Number(row.accrued), assignmentsReady ? 10 : 15,
      assignmentsReady ? 'type default edit does not rewrite assigned history' : 'legacy delta applied');
  });

  it('deactivate gates NEW requests + balance chips; reactivate restores', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mk = await api('POST', '/v1/leave/types', {
      token: tok.admin,
      body: { key: 'TMP', name: 'Temp Type', default_annual_quota: 5, accrual_pattern: 'annual' },
    });
    const tmp = mk.json.leave_type.id;
    await assignType(ids.emp, tmp);

    assert.equal((await api('DELETE', `/v1/leave/types/${tmp}`, { token: tok.admin })).status, 200);
    assert.equal((await api('DELETE', `/v1/leave/types/${ids.sysType}`, { token: tok.admin })).status, 404, 'SYS rows 404 on deactivate');

    const apply = await api('POST', '/v1/leave/requests', {
      token: tok.emp,
      body: { leave_type_id: tmp, from_date: '2026-09-01', to_date: '2026-09-01' },
    });
    assert.equal(apply.status, 404, 'deactivated type is not requestable');
    assert.equal(apply.json.error, 'leave_type_not_found');

    const bal = await api('GET', '/v1/leave/balance', { token: tok.emp });
    assert.equal(bal.status, 200);
    const balKeys = bal.json.balances.map((b) => b.key);
    assert.ok(!balKeys.includes('TMP'), 'deactivated type hidden from balances');
    assert.ok(!balKeys.some((k) => k.startsWith('SYS_')), 'SYS rows hidden from balances');
    assert.ok(balKeys.includes('QCL'), 'active types still listed');

    const inactiveList = await api('GET', '/v1/leave/types?active=false', { token: tok.admin });
    assert.ok(inactiveList.json.leave_types.some((x) => x.id === tmp), 'inactive filter finds it');

    const re = await api('PATCH', `/v1/leave/types/${tmp}`, { token: tok.admin, body: { is_active: true } });
    assert.equal(re.status, 200);
    assert.equal(re.json.leave_type.is_active, true, 'reactivated');
  });

  it('unpaid (is_paid=false) type has NO cap: quota-0 apply + approve succeed; used still tracked', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mk = await api('POST', '/v1/leave/types', {
      token: tok.admin,
      body: { key: 'ULX', name: 'Unpaid Test', is_paid: false, default_annual_quota: 0, accrual_pattern: 'annual' },
    });
    assert.equal(mk.status, 201);
    const ulx = mk.json.leave_type.id;
    await assignType(ids.emp, ulx);

    const apply = await api('POST', '/v1/leave/requests', {
      token: tok.emp,
      body: { leave_type_id: ulx, from_date: '2026-10-05', to_date: '2026-10-07' },
    });
    assert.equal(apply.status, 201, `no insufficient_balance for unpaid: ${JSON.stringify(apply.json)}`);
    assert.equal(Number(apply.json.total_days), 3);

    const dec = await api('POST', `/v1/leave/requests/${apply.json.id}/decide`, {
      token: tok.admin, body: { decision: 'approve' },
    });
    assert.equal(dec.status, 200, JSON.stringify(dec.json));
    assert.equal(dec.json.status, 'approved');

    const row = (await adminPool.query(
      'SELECT used, closing FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3',
      [ids.tenant, ids.emp, ulx]
    )).rows[0];
    assert.equal(Number(row.used), 3, 'used tracked for reporting even with no cap');

    const bal = await api('GET', '/v1/leave/balance', { token: tok.emp });
    const ulxBal = bal.json.balances.find((b) => b.key === 'ULX');
    assert.equal(ulxBal.is_paid, false, 'balance payload carries is_paid for the "no limit" label');
  });
});
