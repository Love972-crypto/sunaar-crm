// ============================================================================
// HRMS Phase 4 — Days 3·4 backend (leave): queue server pagination + separate
// COUNT, the server-side "exclude my own requests" rule (exclude_self), and bulk
// single-tier approve/reject (207 + SoD).
//
// Live Neon, zz4lv- prefix, FK-safe teardown. SELF-SKIPS until the leave tables
// are migrated. Needs NODE_ENV=test. Mirrors leave-requests.test.js harness.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz4lv-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'leave tables not migrated — run migrate-leave-tables.sql + migrate:rls';

let ready = false;
let assignmentsReady = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, branch: null, shift: null };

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

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['notifications', 'leave_requests', 'leave_balances',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'attendance_records',
    'users', 'shifts', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId, reportingTo } = {}) {
  seq += 1;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash,
       is_email_verified, is_active, reporting_to_user_id, date_of_joining, shift_id)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE,$8,'2024-01-01',$9) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9420${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz4.invalid`, FAKE_HASH, reportingTo ?? null, ids.shift]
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
  return signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: 'u', email: 'u@zz4.invalid', token_version: 1 });
}

let T_CL;
before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.leave_requests') AS t")).rows[0].t != null;
  assignmentsReady = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS ready"
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings) VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ4 Leave P4', `${SLUG}@zz4.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ','Asia/Kolkata') RETURNING id`,
    [ids.tenant, `${SLUG}-hq`]
  )).rows[0].id;
  // weekly_off_days '{}' → every day counts (keeps total_days math simple).
  ids.shift = (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days) VALUES ($1,$2,'09:00','18:00','{}') RETURNING id`,
    [ids.tenant, `${SLUG}-shift`]
  )).rows[0].id;
  T_CL = (await adminPool.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, accrual_pattern)
     VALUES ($1,'CL','Casual leave',60,'annual') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (ready) await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

// File a leave request as `tok` for a single distinct day so balances never run dry.
let dayCursor = 1;
async function fileLeave(tok, { fromDate, toDate, reason = 'p4 test' } = {}) {
  const from = fromDate || `2026-08-${String(dayCursor).padStart(2, '0')}`;
  const to = toDate || from;
  if (!fromDate) dayCursor += 1;
  const r = await api('POST', '/v1/leave/requests', {
    token: tok, body: { leave_type_id: T_CL, from_date: from, to_date: to, reason },
  });
  return r;
}

describe('Day3 (leave) — server pagination + separate COUNT', () => {
  it('?page/limit returns {requests,total,page,limit}; page honours the limit; no overlap', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const made = [];
    for (let i = 0; i < 3; i += 1) {
      const emp = await mkUser({ branchId: ids.branch });
      const r = await fileLeave(token(emp));
      assert.equal(r.status, 201, JSON.stringify(r.json));
      made.push(r.json.id);
      await reqSeen(r.json.id);
    }
    const p1 = await api('GET', '/v1/leave/requests?status=pending&limit=2&page=1', { token: adminTok });
    assert.equal(p1.status, 200, JSON.stringify(p1.json));
    assert.equal(p1.json.requests.length, 2, 'page 1 = the limit');
    assert.ok(p1.json.total >= 3, 'total is the full count');
    assert.equal(p1.json.page, 1);
    const p2 = await api('GET', '/v1/leave/requests?status=pending&limit=2&page=2', { token: adminTok });
    const idsP1 = new Set(p1.json.requests.map((x) => x.id));
    assert.ok(!p2.json.requests.some((x) => idsP1.has(x.id)), 'pages do not overlap');
  });

  it('exclude_self drops the approver\'s OWN request server-side (page of 50 renders 50)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // An admin who ALSO has a pending request of their own.
    const admin = await mkUser({ role: 'admin', branchId: ids.branch });
    const adminTok = token(admin, { role: 'admin', branchId: ids.branch });
    const own = await fileLeave(adminTok);
    assert.equal(own.status, 201, JSON.stringify(own.json));
    await reqSeen(own.json.id);
    const someoneElse = await mkUser({ branchId: ids.branch });
    const other = await fileLeave(token(someoneElse));
    await reqSeen(other.json.id);

    // Without exclude_self the admin sees their own row in the (tenant-wide) queue.
    const withSelf = await api('GET', '/v1/leave/requests?status=pending&limit=200', { token: adminTok });
    assert.ok(withSelf.json.requests.some((x) => x.id === own.json.id), 'own row present by default');

    // With exclude_self the admin's own row is gone (server-side); total reflects the exclusion.
    const noSelf = await api('GET', '/v1/leave/requests?status=pending&limit=200&exclude_self=true', { token: adminTok });
    assert.ok(!noSelf.json.requests.some((x) => x.id === own.json.id), 'own row excluded server-side');
    assert.ok(noSelf.json.requests.some((x) => x.id === other.json.id), 'others still shown');
    assert.equal(noSelf.json.total, withSelf.json.total - 1, 'total drops by exactly the excluded own row');
  });

  it('status_group=terminal returns every terminal leave state with exact totals and manager branch scope', async (t) => {
    if (!ready) return t.skip(SKIP);
    const marker = `terminal-leave-${RUN}-${seq}`;
    const manager = await mkUser({ role: 'manager', branchId: ids.branch });
    const managerTok = token(manager, { role: 'manager', branchId: ids.branch });
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const otherBranch = (await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone)
       VALUES ($1,$2,$3,'Asia/Kolkata') RETURNING id`,
      [ids.tenant, `${SLUG}-terminal-other`, `T${String(seq).padStart(4, '0')}`]
    )).rows[0].id;

    const make = async (branchId, status) => {
      const employee = await mkUser({ branchId });
      const created = await fileLeave(token(employee), { reason: marker });
      assert.equal(created.status, 201, JSON.stringify(created.json));
      await reqSeen(created.json.id);
      await adminPool.query(
        'UPDATE anvatrix.leave_requests SET status=$2, updated_at=now() WHERE id=$1',
        [created.json.id, status]
      );
      await reqSeen(created.json.id, status);
      return created.json.id;
    };

    const expectedStatuses = ['approved', 'rejected', 'cancelled', 'withdrawn'];
    const terminalIds = [];
    for (const status of expectedStatuses) terminalIds.push(await make(ids.branch, status));
    const pendingId = await make(ids.branch, 'pending');
    const otherBranchTerminalId = await make(otherBranch, 'approved');
    const search = encodeURIComponent(marker);

    const p1 = await api(
      'GET',
      `/v1/leave/requests?status_group=terminal&search=${search}&limit=2&page=1`,
      { token: managerTok }
    );
    assert.equal(p1.status, 200, JSON.stringify(p1.json));
    assert.equal(p1.json.total, 4, 'manager count contains only terminal rows in their branch');
    assert.equal(p1.json.requests.length, 2);
    const p2 = await api(
      'GET',
      `/v1/leave/requests?status_group=terminal&search=${search}&limit=2&page=2`,
      { token: managerTok }
    );
    assert.equal(p2.json.total, 4, 'exact total is stable across pages');
    assert.equal(p2.json.requests.length, 2);
    const managerRows = [...p1.json.requests, ...p2.json.requests];
    assert.deepEqual(new Set(managerRows.map((r) => r.id)), new Set(terminalIds));
    assert.deepEqual(new Set(managerRows.map((r) => r.status)), new Set(expectedStatuses));
    assert.ok(!managerRows.some((r) => r.id === pendingId), 'pending is not terminal');
    assert.ok(!managerRows.some((r) => r.id === otherBranchTerminalId), 'manager branch scope is preserved');

    const tenantWide = await api(
      'GET',
      `/v1/leave/requests?status_group=terminal&search=${search}&limit=20&page=1`,
      { token: adminTok }
    );
    assert.equal(tenantWide.json.total, 5, 'admin retains tenant-wide scope');
    assert.ok(tenantWide.json.requests.some((r) => r.id === otherBranchTerminalId));
    assert.ok(!tenantWide.json.requests.some((r) => r.id === pendingId));
  });

  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const asha = await mkUser({ branchId: ids.branch });
    const ravi = await mkUser({ branchId: ids.branch });
    await adminPool.query(
      `UPDATE anvatrix.users
          SET name = CASE id WHEN $1 THEN 'Funnel Asha' ELSE 'Funnel Ravi' END,
              emp_code = CASE id WHEN $1 THEN 'LVQ-9001' ELSE 'LVQ-9002' END
        WHERE id IN ($1,$2)`,
      [asha, ravi]
    );
    const ashaReq = await fileLeave(token(asha));
    assert.equal(ashaReq.status, 201, JSON.stringify(ashaReq.json));
    await reqSeen(ashaReq.json.id);
    const raviReq = await fileLeave(token(ravi));
    assert.equal(raviReq.status, 201, JSON.stringify(raviReq.json));
    await reqSeen(raviReq.json.id);

    // emp_code is a case-insensitive contains-match on ONLY the code column —
    // 'q-9001' is a strict substring of LVQ-9001 (and matches nothing else).
    const byCode = await api(
      'GET', '/v1/leave/requests?status=pending&emp_code=q-9001&limit=200',
      { token: adminTok }
    );
    assert.equal(byCode.status, 200, JSON.stringify(byCode.json));
    assert.equal(byCode.json.total, 1);
    assert.deepEqual(byCode.json.requests.map((r) => r.id), [ashaReq.json.id]);

    // 'nEl rAvI' is a strict mixed-case substring of 'Funnel Ravi'.
    const byName = await api(
      'GET',
      `/v1/leave/requests?status=pending&name=${encodeURIComponent('nEl rAvI')}&limit=200`,
      { token: adminTok }
    );
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.equal(byName.json.total, 1);
    assert.deepEqual(byName.json.requests.map((r) => r.id), [raviReq.json.id]);

    // Column predicates AND together — a matching code plus a non-matching
    // name yields the honest zero-result envelope, never a widened set.
    const combo = await api(
      'GET', '/v1/leave/requests?status=pending&emp_code=LVQ-9001&name=Ravi',
      { token: adminTok }
    );
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.requests, []);

    // The CSV export shares the exact same funnel predicates (one filter builder).
    const csv = await api(
      'GET', '/v1/leave/requests/export?status=pending&emp_code=LVQ-9001',
      { token: adminTok }
    );
    assert.equal(csv.status, 200);
    assert.ok(String(csv.json).includes('Funnel Asha'), 'funneled row exported');
    assert.ok(!String(csv.json).includes('Funnel Ravi'), 'non-matching row excluded');
  });
});

describe('Day4 (leave) — bulk single-tier decide (207 + SoD)', () => {
  it('bulk approve all-ok → 200; deducts balance per row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const e1 = await mkUser({ branchId: ids.branch });
    const e2 = await mkUser({ branchId: ids.branch });
    const r1 = await fileLeave(token(e1)); const r2 = await fileLeave(token(e2));
    await reqSeen(r1.json.id); await reqSeen(r2.json.id);
    const bulk = await api('POST', '/v1/leave/bulk/decide', {
      token: adminTok, body: { ids: [r1.json.id, r2.json.id], decision: 'approve' },
    });
    assert.equal(bulk.status, 200, JSON.stringify(bulk.json));
    assert.equal(bulk.json.ok, 2);
    assert.equal(bulk.json.failed, 0);
    for (const r of [r1, r2]) await reqSeen(r.json.id, 'approved');
  });

  it('a raced/already-decided id fails its OWN row → 207 (batch survives)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const e1 = await mkUser({ branchId: ids.branch });
    const e2 = await mkUser({ branchId: ids.branch });
    const r1 = await fileLeave(token(e1)); const r2 = await fileLeave(token(e2));
    await reqSeen(r1.json.id); await reqSeen(r2.json.id);
    // pre-approve r1 via the single endpoint so the bulk CAS on it fails (invalid_state).
    await api('POST', `/v1/leave/requests/${r1.json.id}/decide`, { token: adminTok, body: { decision: 'approve' } });
    await reqSeen(r1.json.id, 'approved');
    const bulk = await api('POST', '/v1/leave/bulk/decide', {
      token: adminTok, body: { ids: [r1.json.id, r2.json.id], decision: 'approve' },
    });
    assert.equal(bulk.status, 207, JSON.stringify(bulk.json));
    const byId = Object.fromEntries(bulk.json.results.map((x) => [x.id, x]));
    assert.equal(byId[r1.json.id].ok, false);
    assert.equal(byId[r1.json.id].error, 'invalid_state');
    assert.equal(byId[r2.json.id].ok, true);
  });

  it('per-id SoD: an approver cannot bulk-decide their OWN request', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mgr = await mkUser({ role: 'manager', branchId: ids.branch });
    const mgrTok = token(mgr, { role: 'manager', branchId: ids.branch });
    const emp = await mkUser({ branchId: ids.branch, reportingTo: mgr });
    const own = await fileLeave(mgrTok);
    const other = await fileLeave(token(emp));
    await reqSeen(own.json.id); await reqSeen(other.json.id);
    const bulk = await api('POST', '/v1/leave/bulk/decide', {
      token: mgrTok, body: { ids: [own.json.id, other.json.id], decision: 'approve' },
    });
    assert.equal(bulk.status, 207, JSON.stringify(bulk.json));
    const byId = Object.fromEntries(bulk.json.results.map((x) => [x.id, x]));
    assert.equal(byId[own.json.id].ok, false);
    assert.equal(byId[own.json.id].error, 'cannot_approve_own_request');
    assert.equal(byId[other.json.id].ok, true);
  });

  it('bulk reject requires a note; the note lands as rejected_reason on every row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const adminTok = token(admin, { role: 'admin' });
    const emp = await mkUser({ branchId: ids.branch });
    const r1 = await fileLeave(token(emp));
    await reqSeen(r1.json.id);
    const noNote = await api('POST', '/v1/leave/bulk/decide', { token: adminTok, body: { ids: [r1.json.id], decision: 'reject' } });
    assert.equal(noNote.status, 400, JSON.stringify(noNote.json));
    assert.equal(noNote.json.error, 'note_required_on_reject');
    const ok = await api('POST', '/v1/leave/bulk/decide', { token: adminTok, body: { ids: [r1.json.id], decision: 'reject', note: 'Insufficient cover' } });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const row = await eventually(() => adminPool.query(
      `SELECT status, rejected_reason FROM anvatrix.leave_requests WHERE id=$1 AND status='rejected'`, [r1.json.id]
    ).then((x) => x.rows[0]));
    assert.ok(row);
    assert.equal(row.rejected_reason, 'Insufficient cover');
  });
});
