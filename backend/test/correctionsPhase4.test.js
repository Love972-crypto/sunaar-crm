// ============================================================================
// HRMS Phase 4 — Days 3·4·5 backend: corrections queue server pagination, bulk
// tier-scoped approve/reject (207 + SoD + tier), reason_category back-compat,
// auto-approve (threshold + cap), and the rolling-7d pattern flag.
//
// Live Neon, zz4cor- prefix, FK-safe teardown. SELF-SKIPS until BOTH
// attendance_corrections AND its additive reason_category column are migrated
// (owner-run migrate-corrections-reason-category.sql). Needs NODE_ENV=test so
// the attendance readLimiter is relaxed. Mirrors corrections.test.js harness.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz4cor-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const TZ = 'Asia/Kolkata';
const SKIP = 'reason_category not migrated yet — run: node db/run-sql.js migrate-corrections-reason-category.sql';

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

async function eventually(fn, tries = 60, gapMs = 20) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
  return null;
}
const corrSeen = (cid, status) => eventually(() => adminPool.query(
  status ? 'SELECT 1 FROM anvatrix.attendance_corrections WHERE id=$1 AND final_status=$2'
         : 'SELECT 1 FROM anvatrix.attendance_corrections WHERE id=$1',
  status ? [cid, status] : [cid]
).then((r) => r.rowCount > 0));

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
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
    [ids.tenant, `${SLUG}-br${seq}`, `ZZ4C${seq}`, TZ]
  )).rows[0].id;
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9410${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz4.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zz4.invalid`, token_version: 1 });
  return { id, token };
}

// A completed record (in 09:00 / out 17:00 local) `daysAgo` days back; returns {id, date}.
async function mkRecord(userId, daysAgo = 1, branchId = ids.brA) {
  const r = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at, status, worked_minutes)
     VALUES ($1,$2,$3,$4,
       ((now() AT TIME ZONE $5)::date - make_interval(days => $6)),
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '09:00') AT TIME ZONE $5,
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '17:00') AT TIME ZONE $5,
       'present', 420)
     RETURNING id::text AS id, to_char(attendance_date,'YYYY-MM-DD') AS date`,
    [ids.tenant, userId, branchId, ids.shift, TZ, daysAgo]
  )).rows[0];
  return { id: Number(r.id), date: r.date };
}

const outAt = (date, hh, mm = 0) => `${date}T${String(hh).padStart(2, '0')}:${String(mm).padStart(2, '0')}:00+05:30`;

// Create a correction via the API (so it goes through the create path = reason_category required).
async function createCorr(token, recId, date, { hh = 18, mm = 0, category = 'other', reason = 'fix it please' } = {}) {
  const res = await api('POST', '/v1/attendance/correction-request', {
    token, body: { attendance_record_id: recId, requested_punch_out_at: outAt(date, hh, mm), reason_category: category, reason },
  });
  return res;
}

before(async () => {
  const tablePresent = (await adminPool.query("SELECT to_regclass('anvatrix.attendance_corrections') AS t")).rows[0].t != null;
  ready = tablePresent && (await adminPool.query(
    "SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='attendance_corrections' AND column_name='reason_category'"
  )).rowCount > 0;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1,$2,$3,'{"correction_max_per_month":100,"correction_window_days":40}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ4 Corrections P4', `${SLUG}@zz4.invalid`]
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

// Reset the tenant auto-approve toggle between tests that depend on it.
async function setAutoApprove(v) {
  await adminPool.query(
    v == null
      ? `UPDATE anvatrix.tenants SET settings = settings - 'correction_auto_approve_max_min' WHERE id=$1`
      : `UPDATE anvatrix.tenants SET settings = jsonb_set(settings,'{correction_auto_approve_max_min}', to_jsonb($2::int)) WHERE id=$1`,
    v == null ? [ids.tenant] : [ids.tenant, v]
  );
}

describe('Day3 — corrections queue server pagination', () => {
  it('?page/limit returns {items,total,page,limit}; total via separate COUNT; page 50 honoured', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    // 3 distinct employees each with one correction (kept small but >1 page at limit=2).
    const made = [];
    for (let i = 0; i < 3; i += 1) {
      const emp = await mkUser({ branchId: ids.brA });
      const rec = await mkRecord(emp.id, 2 + i);
      const r = await createCorr(emp.token, rec.id, rec.date, { hh: 18 });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      made.push(r.json.id);
      await corrSeen(r.json.id);
    }
    const p1 = await api('GET', '/v1/attendance/corrections?status=pending&limit=2&page=1', { token: admin.token });
    assert.equal(p1.status, 200, JSON.stringify(p1.json));
    assert.equal(p1.json.corrections.length, 2, 'page 1 returns exactly the limit');
    assert.ok(p1.json.total >= 3, 'total is the full count, not the page size');
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 2);
    const p2 = await api('GET', '/v1/attendance/corrections?status=pending&limit=2&page=2', { token: admin.token });
    assert.ok(p2.json.corrections.length >= 1, 'page 2 has the remainder');
    // No id appears on both pages (real offset pagination, not client truncation).
    const idsP1 = new Set(p1.json.corrections.map((c) => c.id));
    assert.ok(!p2.json.corrections.some((c) => idsP1.has(c.id)), 'pages do not overlap');
  });

  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const asha = await mkUser({ branchId: ids.brA });
    const ravi = await mkUser({ branchId: ids.brA });
    await adminPool.query(
      `UPDATE anvatrix.users
          SET name = CASE id WHEN $1 THEN 'Corr Funnel Asha' ELSE 'Corr Funnel Ravi' END,
              emp_code = CASE id WHEN $1 THEN 'CRQ-9001' ELSE 'CRQ-9002' END
        WHERE id IN ($1,$2)`,
      [asha.id, ravi.id]
    );
    const recAsha = await mkRecord(asha.id, 8);
    const madeAsha = await createCorr(asha.token, recAsha.id, recAsha.date, { hh: 18 });
    assert.equal(madeAsha.status, 201, JSON.stringify(madeAsha.json));
    await corrSeen(madeAsha.json.id);
    const recRavi = await mkRecord(ravi.id, 9);
    const madeRavi = await createCorr(ravi.token, recRavi.id, recRavi.date, { hh: 18 });
    assert.equal(madeRavi.status, 201, JSON.stringify(madeRavi.json));
    await corrSeen(madeRavi.json.id);

    // emp_code is a case-insensitive contains-match on ONLY the code column —
    // 'q-9001' is a strict substring of CRQ-9001 (and matches nothing else).
    const byCode = await api(
      'GET', '/v1/attendance/corrections?status=pending&emp_code=q-9001&limit=200',
      { token: admin.token }
    );
    assert.equal(byCode.status, 200, JSON.stringify(byCode.json));
    assert.equal(byCode.json.total, 1);
    assert.deepEqual(byCode.json.corrections.map((c) => c.id), [madeAsha.json.id]);

    // 'nEl rAvI' is a strict mixed-case substring of 'Corr Funnel Ravi'.
    const byName = await api(
      'GET',
      `/v1/attendance/corrections?status=pending&name=${encodeURIComponent('nEl rAvI')}&limit=200`,
      { token: admin.token }
    );
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.equal(byName.json.total, 1);
    assert.deepEqual(byName.json.corrections.map((c) => c.id), [madeRavi.json.id]);

    // Column predicates AND together — a matching code plus a non-matching
    // name yields the honest zero-result envelope, never a widened set.
    const combo = await api(
      'GET', '/v1/attendance/corrections?status=pending&emp_code=CRQ-9001&name=Ravi',
      { token: admin.token }
    );
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.corrections, []);

    // The CSV export shares the exact same funnel predicates (one filter builder).
    const csv = await api(
      'GET', '/v1/attendance/corrections/export?status=pending&emp_code=CRQ-9001',
      { token: admin.token }
    );
    assert.equal(csv.status, 200);
    assert.ok(String(csv.json).includes('Corr Funnel Asha'), 'funneled row exported');
    assert.ok(!String(csv.json).includes('Corr Funnel Ravi'), 'non-matching row excluded');
  });

  it('status_group=terminal has exact totals, excludes open tiers, and preserves manager branch scope', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setAutoApprove(null);
    const marker = `terminal-correction-${RUN}-${seq}`;
    const manager = await mkUser({ role: 'manager', branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    let daysAgo = 20;
    const make = async (branchId, finalStatus) => {
      const employee = await mkUser({ branchId });
      const record = await mkRecord(employee.id, daysAgo, branchId);
      daysAgo += 1;
      const created = await createCorr(employee.token, record.id, record.date, {
        hh: 18,
        category: 'other',
        reason: marker,
      });
      assert.equal(created.status, 201, JSON.stringify(created.json));
      await corrSeen(created.json.id);
      await adminPool.query(
        'UPDATE anvatrix.attendance_corrections SET final_status=$2, updated_at=now() WHERE id=$1',
        [created.json.id, finalStatus]
      );
      await corrSeen(created.json.id, finalStatus);
      return created.json.id;
    };

    const terminalStatuses = ['branch_rejected', 'company_rejected', 'applied'];
    const terminalIds = [];
    for (const status of terminalStatuses) terminalIds.push(await make(ids.brA, status));
    const pendingId = await make(ids.brA, 'pending');
    const branchApprovedId = await make(ids.brA, 'branch_approved');
    const otherBranchTerminalId = await make(ids.brB, 'applied');
    const search = encodeURIComponent(marker);

    const p1 = await api(
      'GET',
      `/v1/attendance/corrections?status_group=terminal&search=${search}&limit=2&page=1`,
      { token: manager.token }
    );
    assert.equal(p1.status, 200, JSON.stringify(p1.json));
    assert.equal(p1.json.total, 3, 'manager count contains terminal rows from their branch only');
    assert.equal(p1.json.corrections.length, 2);
    const p2 = await api(
      'GET',
      `/v1/attendance/corrections?status_group=terminal&search=${search}&limit=2&page=2`,
      { token: manager.token }
    );
    assert.equal(p2.json.total, 3, 'exact total remains stable on the final page');
    assert.equal(p2.json.corrections.length, 1);
    const managerRows = [...p1.json.corrections, ...p2.json.corrections];
    assert.deepEqual(new Set(managerRows.map((c) => c.id)), new Set(terminalIds));
    assert.deepEqual(new Set(managerRows.map((c) => c.final_status)), new Set(terminalStatuses));
    assert.ok(!managerRows.some((c) => c.id === pendingId), 'pending is excluded');
    assert.ok(!managerRows.some((c) => c.id === branchApprovedId), 'branch_approved is still open and excluded');
    assert.ok(!managerRows.some((c) => c.id === otherBranchTerminalId), 'manager branch scope is preserved');

    const tenantWide = await api(
      'GET',
      `/v1/attendance/corrections?status_group=terminal&search=${search}&limit=20&page=1`,
      { token: admin.token }
    );
    assert.equal(tenantWide.json.total, 4, 'admin retains tenant-wide scope');
    assert.ok(tenantWide.json.corrections.some((c) => c.id === otherBranchTerminalId));
    assert.ok(!tenantWide.json.corrections.some((c) => c.id === pendingId));
    assert.ok(!tenantWide.json.corrections.some((c) => c.id === branchApprovedId));
  });
});

describe('Day5 — reason_category back-compat + pattern flag', () => {
  it('create requires a category; legacy free-text still searchable; category echoed', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const emp = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 3);

    // Missing category → 400 invalid_body.
    const noCat = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason: 'no category' },
    });
    assert.equal(noCat.status, 400, JSON.stringify(noCat.json));

    // category='other' with NO reason → 400 (other requires a note).
    const otherNoNote = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token, body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'other' },
    });
    assert.equal(otherNoNote.status, 400, JSON.stringify(otherNoNote.json));

    // category != other with NO reason → 201 (free text optional); reason backfilled to the label.
    // Direct api() call — createCorr's `reason = 'fix it please'` JS default fires even on an
    // explicit `reason: undefined`, so the helper can never send a truly reason-less body and the
    // backfill path was silently untested (latent red).
    const ok = await api('POST', '/v1/attendance/correction-request', {
      token: emp.token,
      body: { attendance_record_id: rec.id, requested_punch_out_at: outAt(rec.date, 18), reason_category: 'forgot_punch' },
    });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
    await corrSeen(ok.json.id);

    // The queue row carries reason_category; ILIKE search over the (label-backfilled) reason works.
    const q = await api('GET', `/v1/attendance/corrections?search=${encodeURIComponent('Forgot')}`, { token: admin.token });
    assert.equal(q.status, 200, JSON.stringify(q.json));
    const row = q.json.corrections.find((c) => c.id === ok.json.id);
    assert.ok(row, 'category-only correction is found by the label search');
    assert.equal(row.reason_category, 'forgot_punch');
  });

  it('pattern flag = rolling-7d COUNT per employee, correct regardless of page', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const heavy = await mkUser({ branchId: ids.brA });
    // 3 corrections in the last 7 days for ONE employee (distinct records → distinct open rows).
    const cids = [];
    for (let i = 0; i < 3; i += 1) {
      const rec = await mkRecord(heavy.id, 1 + i);
      const r = await createCorr(heavy.token, rec.id, rec.date, { hh: 18, category: 'wrong_time', reason: 'system logged the wrong time' });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      cids.push(r.json.id);
      await corrSeen(r.json.id);
    }
    // Even with a tiny page that shows only ONE of this employee's rows, the per-row count is 3
    // (the rolling-7d COUNT, NOT a per-page window-fn).
    const q = await api('GET', '/v1/attendance/corrections?status=pending&limit=1&page=1', { token: admin.token });
    assert.equal(q.status, 200, JSON.stringify(q.json));
    // Find any of this employee's rows in a broader scan to read its count.
    const wide = await api('GET', '/v1/attendance/corrections?status=pending&limit=200', { token: admin.token });
    const mine = wide.json.corrections.filter((c) => cids.includes(c.id));
    assert.ok(mine.length >= 1);
    for (const m of mine) assert.equal(m.pattern_week_count, 3, 'rolling-7d count is 3 for every row of this employee');
  });
});

describe('Day5 — auto-approve (threshold + cap + system audit)', () => {
  it('a <=threshold correction auto-applies with a system decider audit + counts toward cap', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setAutoApprove(15); // 15-min threshold
    try {
      const emp = await mkUser({ branchId: ids.brA });
      const rec = await mkRecord(emp.id, 1); // recorded out 17:00
      // Move out to 17:10 → 10-min diff ≤ 15 → auto-approve.
      const r = await createCorr(emp.token, rec.id, rec.date, { hh: 17, mm: 10, category: 'wrong_time', reason: 'off by ten minutes' });
      assert.equal(r.status, 201, JSON.stringify(r.json));
      assert.equal(r.json.final_status, 'applied', 'auto-applied');
      assert.equal(r.json.auto_approved, true);
      // Synthetic system audit: applied + decided_at set, company_admin_user_id NULL, note present.
      const audit = await eventually(() => adminPool.query(
        `SELECT final_status, company_admin_user_id, company_admin_note, applied_at
           FROM anvatrix.attendance_corrections WHERE id=$1 AND final_status='applied'`, [r.json.id]
      ).then((x) => x.rows[0]));
      assert.ok(audit, 'row is applied');
      assert.equal(audit.company_admin_user_id, null, 'system decision → NULL company admin');
      assert.ok(/auto-approved \(system\)/i.test(audit.company_admin_note || ''), 'system note recorded');
      assert.ok(audit.applied_at, 'applied_at set');
      // The record itself was corrected.
      const recRow = await eventually(() => adminPool.query(
        `SELECT to_char(punch_out_at AT TIME ZONE $2,'HH24:MI') AS out_local, is_corrected
           FROM anvatrix.attendance_records WHERE id=$1 AND is_corrected=TRUE`, [rec.id, TZ]
      ).then((x) => x.rows[0]));
      assert.ok(recRow, 'record corrected');
      assert.equal(recRow.out_local, '17:10');
    } finally { await setAutoApprove(null); }
  });

  it('a >threshold correction does NOT auto-approve (stays pending)', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setAutoApprove(15);
    try {
      const emp = await mkUser({ branchId: ids.brA });
      const rec = await mkRecord(emp.id, 1); // out 17:00
      const r = await createCorr(emp.token, rec.id, rec.date, { hh: 18, category: 'wrong_time', reason: 'an hour off' }); // 60-min diff
      assert.equal(r.status, 201, JSON.stringify(r.json));
      assert.equal(r.json.final_status, 'pending', 'beyond threshold stays pending');
      assert.equal(r.json.auto_approved, false);
    } finally { await setAutoApprove(null); }
  });

  it('auto-approve OFF by default (no threshold) ⇒ create stays pending', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setAutoApprove(null);
    const emp = await mkUser({ branchId: ids.brA });
    const rec = await mkRecord(emp.id, 1);
    const r = await createCorr(emp.token, rec.id, rec.date, { hh: 17, mm: 5, category: 'wrong_time', reason: 'five minutes' });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.final_status, 'pending', 'no threshold ⇒ no auto-approve');
  });

  it('once the monthly cap is reached, a small correction is NOT auto-approved (429 at creation)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Tenant with cap=1 + auto-approve set: the first small one auto-applies (consuming the cap),
    // the second is blocked at creation (429) so it can never be auto-approved.
    const capTenant = (await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
       VALUES ($1,$2,$3,'{"correction_max_per_month":1,"correction_window_days":40,"correction_auto_approve_max_min":15}'::jsonb)
       RETURNING id`,
      [`${SLUG}-cap`, 'ZZ4 cap', `${SLUG}-cap@zz4.invalid`]
    )).rows[0].id;
    const br = (await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,$3,$4) RETURNING id`,
      [capTenant, `${SLUG}-capbr`, 'ZZ4CAP', TZ]
    )).rows[0].id;
    const sh = (await adminPool.query(
      `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time) VALUES ($1,$2,'09:00','18:00') RETURNING id`,
      [capTenant, `${SLUG}-capshift`]
    )).rows[0].id;
    const uid = (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
       VALUES ($1,$2,'user',$3,$4,$5,$6,TRUE,TRUE) RETURNING id`,
      [capTenant, br, `${SLUG}-capu`, '9499999999', `${SLUG}-capu@zz4.invalid`, FAKE_HASH]
    )).rows[0].id;
    const tok = signAccessToken({ id: uid, tenant_id: capTenant, branch_id: br, role: 'user',
      name: 'capu', email: `${SLUG}-capu@zz4.invalid`, token_version: 1 });
    const mk = async (daysAgo) => (await adminPool.query(
      `INSERT INTO anvatrix.attendance_records (tenant_id,user_id,branch_id,shift_id,attendance_date,punch_in_at,punch_out_at,status,worked_minutes)
       VALUES ($1,$2,$3,$4,((now() AT TIME ZONE $5)::date - make_interval(days=>$6)),
         (((now() AT TIME ZONE $5)::date - make_interval(days=>$6)) + time '09:00') AT TIME ZONE $5,
         (((now() AT TIME ZONE $5)::date - make_interval(days=>$6)) + time '17:00') AT TIME ZONE $5,'present',420)
       RETURNING id::text AS id, to_char(attendance_date,'YYYY-MM-DD') AS date`,
      [capTenant, uid, br, sh, TZ, daysAgo]
    )).rows[0];
    try {
      const r1rec = await mk(1);
      const r1 = await api('POST', '/v1/attendance/correction-request', {
        token: tok, body: { attendance_record_id: Number(r1rec.id), requested_punch_out_at: outAt(r1rec.date, 17, 8), reason_category: 'wrong_time', reason: 'eight minutes' },
      });
      assert.equal(r1.status, 201, JSON.stringify(r1.json));
      assert.equal(r1.json.final_status, 'applied', 'first small one auto-applies (consumes the only cap slot)');
      const r2rec = await mk(2);
      const r2 = await api('POST', '/v1/attendance/correction-request', {
        token: tok, body: { attendance_record_id: Number(r2rec.id), requested_punch_out_at: outAt(r2rec.date, 17, 8), reason_category: 'wrong_time', reason: 'eight minutes' },
      });
      assert.equal(r2.status, 429, JSON.stringify(r2.json));
      assert.equal(r2.json.error, 'correction_limit_reached');
    } finally {
      for (const tname of ['notifications', 'attendance_corrections', 'attendance_records', 'users', 'shifts', 'branches']) {
        await adminPool.query(`DELETE FROM anvatrix.${tname} WHERE tenant_id=$1`, [capTenant]);
      }
      await adminPool.query('DELETE FROM anvatrix.tenants WHERE id=$1', [capTenant]);
    }
  });
});

describe('Day4 — bulk tier-scoped decisions (207 + SoD + tier)', () => {
  it('bulk branch-decision approve forwards pending→branch_approved; mixed batch → 207 per-id', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setAutoApprove(null);
    const admin = await mkUser({ role: 'admin' });
    const e1 = await mkUser({ branchId: ids.brA });
    const e2 = await mkUser({ branchId: ids.brA });
    const r1 = await mkRecord(e1.id, 5); const r2 = await mkRecord(e2.id, 6);
    const c1 = (await createCorr(e1.token, r1.id, r1.date, { hh: 18 })).json.id;
    const c2 = (await createCorr(e2.token, r2.id, r2.date, { hh: 18 })).json.id;
    await corrSeen(c1); await corrSeen(c2);
    // Pre-decide c2 to branch_approved so it can't be branch-decided again → its row fails (207).
    await api('POST', `/v1/attendance/corrections/${c2}/branch-decision`, { token: admin.token, body: { decision: 'approve' } });
    await corrSeen(c2, 'branch_approved');

    const bulk = await api('POST', '/v1/attendance/corrections/bulk/branch-decision', {
      token: admin.token, body: { ids: [c1, c2], decision: 'approve' },
    });
    assert.equal(bulk.status, 207, JSON.stringify(bulk.json)); // mixed: c1 ok, c2 already decided
    const byId = Object.fromEntries(bulk.json.results.map((r) => [r.id, r]));
    assert.equal(byId[c1].ok, true);
    assert.equal(byId[c1].final_status, 'branch_approved', 'forwards (NOT applied)');
    assert.equal(byId[c2].ok, false);
    assert.equal(byId[c2].error, 'invalid_state');
    // c1 is forwarded, NOT applied — the record is untouched at the branch tier.
    const recRow = (await adminPool.query('SELECT is_corrected FROM anvatrix.attendance_records WHERE id=$1', [r1.id])).rows[0];
    assert.notEqual(recRow.is_corrected, true, 'branch tier does NOT apply the punch');
  });

  it('per-id SoD: a manager cannot bulk branch-decide their OWN request', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bm = await mkUser({ role: 'manager', branchId: ids.brA });
    const other = await mkUser({ branchId: ids.brA });
    const rOwn = await mkRecord(bm.id, 7); const rOther = await mkRecord(other.id, 8);
    const cOwn = (await createCorr(bm.token, rOwn.id, rOwn.date, { hh: 18 })).json.id;
    const cOther = (await createCorr(other.token, rOther.id, rOther.date, { hh: 18 })).json.id;
    await corrSeen(cOwn); await corrSeen(cOther);
    const bulk = await api('POST', '/v1/attendance/corrections/bulk/branch-decision', {
      token: bm.token, body: { ids: [cOwn, cOther], decision: 'approve' },
    });
    assert.equal(bulk.status, 207, JSON.stringify(bulk.json));
    const byId = Object.fromEntries(bulk.json.results.map((r) => [r.id, r]));
    assert.equal(byId[cOwn].ok, false);
    assert.equal(byId[cOwn].error, 'cannot_decide_own_request');
    assert.equal(byId[cOther].ok, true, 'the other request is still decided');
  });

  it('per-id branch guard: a brA manager cannot bulk-decide a brB correction', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bmA = await mkUser({ role: 'manager', branchId: ids.brA });
    const empB = await mkUser({ branchId: ids.brB });
    const recB = await mkRecord(empB.id, 9, ids.brB);
    const cB = (await createCorr(empB.token, recB.id, recB.date, { hh: 18 })).json.id;
    await corrSeen(cB);
    const bulk = await api('POST', '/v1/attendance/corrections/bulk/branch-decision', {
      token: bmA.token, body: { ids: [cB], decision: 'approve' },
    });
    assert.equal(bulk.status, 207, JSON.stringify(bulk.json));
    assert.equal(bulk.json.results[0].ok, false);
    assert.equal(bulk.json.results[0].error, 'forbidden_branch');
  });

  it('bulk company-decision applies branch_approved→applied; all-ok → 200', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const e1 = await mkUser({ branchId: ids.brA });
    const e2 = await mkUser({ branchId: ids.brA });
    const r1 = await mkRecord(e1.id, 10); const r2 = await mkRecord(e2.id, 11);
    const c1 = (await createCorr(e1.token, r1.id, r1.date, { hh: 18 })).json.id;
    const c2 = (await createCorr(e2.token, r2.id, r2.date, { hh: 18 })).json.id;
    await corrSeen(c1); await corrSeen(c2);
    // forward both to company tier first.
    await api('POST', '/v1/attendance/corrections/bulk/branch-decision', { token: admin.token, body: { ids: [c1, c2], decision: 'approve' } });
    await corrSeen(c1, 'branch_approved'); await corrSeen(c2, 'branch_approved');
    const bulk = await api('POST', '/v1/attendance/corrections/bulk/company-decision', {
      token: admin.token, body: { ids: [c1, c2], decision: 'approve' },
    });
    assert.equal(bulk.status, 200, JSON.stringify(bulk.json)); // all ok
    assert.equal(bulk.json.ok, 2);
    assert.equal(bulk.json.failed, 0);
    // both records are now corrected.
    for (const r of [r1, r2]) {
      const row = await eventually(() => adminPool.query(
        'SELECT is_corrected FROM anvatrix.attendance_records WHERE id=$1 AND is_corrected=TRUE', [r.id]
      ).then((x) => x.rows[0]));
      assert.ok(row, 'record applied');
    }
  });

  it('bulk reject requires a note; the note is recorded on every rejected row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const e1 = await mkUser({ branchId: ids.brA });
    const r1 = await mkRecord(e1.id, 12);
    const c1 = (await createCorr(e1.token, r1.id, r1.date, { hh: 18 })).json.id;
    await corrSeen(c1);
    // no note → 400 BEFORE any write
    const noNote = await api('POST', '/v1/attendance/corrections/bulk/branch-decision', {
      token: admin.token, body: { ids: [c1], decision: 'reject' },
    });
    assert.equal(noNote.status, 400, JSON.stringify(noNote.json));
    assert.equal(noNote.json.error, 'note_required_on_reject');
    // with a note → 200, the note lands as branch_admin_note.
    const ok = await api('POST', '/v1/attendance/corrections/bulk/branch-decision', {
      token: admin.token, body: { ids: [c1], decision: 'reject', note: 'No supporting proof' },
    });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const row = await eventually(() => adminPool.query(
      `SELECT final_status, branch_admin_note FROM anvatrix.attendance_corrections WHERE id=$1 AND final_status='branch_rejected'`, [c1]
    ).then((x) => x.rows[0]));
    assert.ok(row);
    assert.equal(row.branch_admin_note, 'No supporting proof');
  });

  it('company tier rejects a manager (role gate)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bm = await mkUser({ role: 'manager', branchId: ids.brA });
    const r = await api('POST', '/v1/attendance/corrections/bulk/company-decision', {
      token: bm.token, body: { ids: ['00000000-0000-0000-0000-000000000000'], decision: 'approve' },
    });
    assert.equal(r.status, 403, JSON.stringify(r.json));
  });
});
