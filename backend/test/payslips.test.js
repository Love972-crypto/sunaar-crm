// ============================================================================
// HRMS Phase 3 / Day 8 — Payslip PDF generation + distribution integration tests.
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler. Safe against
// live Neon — only `zzpayslip-` rows, FK-safe teardown. SELF-SKIPS until the Day-1 payroll + payslips
// migrations have run by hand (the to_regclass gate makes every handler 503 first, so the suite stays
// green pre-migration).
//
// R2 is STUBBED in-process (the server runs in this same process via app.listen): putObjectBytes
// captures the rendered PDF bytes into an in-memory map, presignGet returns a fake URL, isConfigured
// returns true. So the generate path runs end-to-end without a real bucket, and the FROZEN-PDF test
// can re-render the SAME line after a group edit and compare the captured bytes.
//
//   T1 generate (finalized)   — admin generates → payslips rows inserted; PDFs are real %PDF buffers
//   T2 draft → 409            — generate on a DRAFT run → 409 not_finalized
//   T3 idempotent re-generate — second generate REPLACES (UNIQUE(tenant,run_line_id)), no dup rows
//   T4 FROZEN PDF (D8.2)      — finalize → mutate the group's heads → re-generate → byte-identical PDF
//   T5 self-scope (D8.3)      — GET /v1/payslips returns ONLY the caller's own payslips
//   T6 admin/manager list     — GET /v1/users/:id/payslips (admin) ; bm own-branch only
//   T7 payslip_template       — PATCH/GET /v1/settings round-trips tenants.settings.payslip_template
//   T8 payout.csv (M-PAYOUT)  — finalized run → CSV with name/bank A/C/IFSC/net_payable ; draft → 409
//   T9 RBAC + 503             — plain user generate → 403 ; no token → 401 ; pre-migration → 503

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');

const PREFIX = 'zzpayslip-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const PERIOD_START = '2026-05-01';
const PERIOD_END = '2026-05-31';

const ids = {
  tenantA: null, branchA: null, shiftA: null, groupA: null,
  adminA: null, mgrA: null, agentA: null, empGolden: null, empOther: null,
};
const tokens = {};
let server;
let BASE;
let ready = false;
// The payroll engine reads compensation from employee_compensation_versions once that
// table exists (payrollRuns.js payrollV2TablesReady); users.monthly_salary alone is the
// LEGACY path. A fixture that seeds only the legacy column is excluded as
// 'no_compensation', which is why every generate here used to die on `no_payroll_lines`.
let readyV2 = false;
const SKIP = 'payslips/payroll tables not migrated yet';

// ── In-memory R2 stub (the server is in-process, so overriding the module exports is enough) ──
const r2store = new Map(); // key → Buffer
const r2orig = {};
function stubR2() {
  for (const fn of ['isConfigured', 'putObjectBytes', 'presignGet', 'deleteObject']) r2orig[fn] = r2[fn];
  r2.isConfigured = () => true;
  r2.putObjectBytes = async (key, body) => { r2store.set(key, Buffer.from(body)); return key; };
  r2.presignGet = async ({ key }) => `https://r2.test.invalid/${encodeURIComponent(key)}?sig=stub`;
  r2.deleteObject = async (key) => { r2store.delete(key); };
}
function restoreR2() { for (const fn of Object.keys(r2orig)) r2[fn] = r2orig[fn]; }

async function api(method, path, { token, body, raw } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (raw) return { status: res.status, text: await res.text(), headers: res.headers };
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
  try { await adminPool.query(`DELETE FROM anvatrix.payslips WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_run_lines WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_runs WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`UPDATE anvatrix.users SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* col absent */ }
  try { await adminPool.query(`UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* col absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_groups WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  await adminPool.query(`DELETE FROM anvatrix.attendance_records WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.shifts WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkTenant(slug, name) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zzpayslip.invalid`]
  )).rows[0].id;
}
async function mkBranch(tenantId, name, code, state) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, state) VALUES ($1,$2,$3,$4) RETURNING id`,
    [tenantId, name, code, state]
  )).rows[0].id;
}
async function mkShift(tenantId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time, weekly_off_days)
     VALUES ($1,$2,'09:00','18:00','{0}') RETURNING id`,
    [tenantId, `${PREFIX}${RUN}-shift`]
  )).rows[0].id;
}
async function mkUser(tenantId, role, label, mobile, opts = {}) {
  const { branchId = null, shiftId = null, salary = null } = opts;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, shift_id, role, name, mobile, email, password_hash, is_email_verified,
        monthly_salary, date_of_joining, pf_applicable, esi_applicable,
        uan_no, pf_account_no, esic_ip_no, pan_no, bank_account_no, bank_ifsc, bank_holder_name)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,TRUE,$9,'2024-01-01',TRUE,TRUE,
             $10,$11,$12,$13,$14,$15,$16) RETURNING id`,
    [tenantId, branchId, shiftId, role, label, mobile,
     `${PREFIX}${RUN}-${label}@zzpayslip.invalid`, FAKE_HASH, salary,
     '100200300400', 'MH/12345/678', '31009876543', 'ABCDE1234F',
     '000111222333', 'HDFC0000123', label]
  )).rows[0].id;
  // Same shape payrollRuns.test.js seeds - effective from the date of joining, so it covers every
  // period these tests run, and monthly so the rate matches users.monthly_salary exactly.
  if (readyV2 && salary != null) {
    await adminPool.query(
      `INSERT INTO anvatrix.employee_compensation_versions
         (tenant_id, user_id, version, effective_from, pay_basis, rate_amount, reason, source)
       VALUES ($1,$2,1,'2024-01-01','monthly',$3,'Payslip fixture','manual')`,
      [tenantId, userId, salary]
    );
  }
  return userId;
}
async function mkPresent(tenantId, userId, branchId, shiftId, date) {
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at,
        punch_in_within_geofence, status, overtime_minutes, late_fine_amount)
     VALUES ($1,$2,$3,$4,$5::date, ($5::text||' 09:00')::timestamptz, ($5::text||' 18:00')::timestamptz, TRUE,'present',0,0)`,
    [tenantId, userId, branchId, shiftId, date]
  );
}

const GROUP_CONFIG = {
  gross_wages_heads: [
    { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true },
    { key: 'HRA', name: 'HRA', calc_type: 'percent_of_basic', calc_value: 40, is_esi_wage: true },
    { key: 'SPECIAL', name: 'Special Allowance', calc_type: 'balancing', is_esi_wage: true },
  ],
  statutory: { pf_enabled: true, esi_enabled: true, pt_enabled: true, tds_enabled: false, pf_apply_wage_ceiling: true },
  rules: { daily_wage_basis: 'calendar_days', off_day_multiplier: 2, cycle: 'calendar_month' },
};

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.payslips') AS t")).rows[0].t != null;
  readyV2 = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_compensation_versions') AS t"
  )).rows[0].t != null;

  stubR2();
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  if (!ready) return;

  await sweep();

  ids.tenantA = await mkTenant(SLUG_A, 'ZZ Payslip Tenant A');
  ids.branchA = await mkBranch(ids.tenantA, 'ZZ PS HQ', 'ZZPSHQ', 'MH');
  ids.shiftA = await mkShift(ids.tenantA);

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9943000001');
  ids.mgrA = await mkUser(ids.tenantA, 'manager', 'mgrA', '9943000002', { branchId: ids.branchA });

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.mgrA = mintToken({ id: ids.mgrA, tenantId: ids.tenantA, role: 'manager', name: 'mgrA', email: 'm@x', branchId: ids.branchA });

  ids.groupA = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name, config, is_active, created_by)
     VALUES ($1,$2,$3::jsonb,TRUE,$4) RETURNING id`,
    [ids.tenantA, `${PREFIX}${RUN}-grp`, JSON.stringify(GROUP_CONFIG), ids.adminA]
  )).rows[0].id;
  await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.branchA]);

  ids.empGolden = await mkUser(ids.tenantA, 'user', 'empGolden', '9943000010',
    { branchId: ids.branchA, shiftId: ids.shiftA, salary: 30000 });
  ids.empOther = await mkUser(ids.tenantA, 'user', 'empOther', '9943000011',
    { branchId: ids.branchA, shiftId: ids.shiftA, salary: 20000 });
  tokens.empGolden = mintToken({ id: ids.empGolden, tenantId: ids.tenantA, role: 'user', name: 'empGolden', email: 'g@x', branchId: ids.branchA });
  tokens.empOther = mintToken({ id: ids.empOther, tenantId: ids.tenantA, role: 'user', name: 'empOther', email: 'o@x', branchId: ids.branchA });

  // Present on every non-Sunday May day for both employees (clean full-attendance run).
  const sundays = new Set(['2026-05-03', '2026-05-10', '2026-05-17', '2026-05-24', '2026-05-31']);
  for (let day = 1; day <= 31; day += 1) {
    const ds = `2026-05-${String(day).padStart(2, '0')}`;
    if (sundays.has(ds)) continue;
    await mkPresent(ids.tenantA, ids.empGolden, ids.branchA, ids.shiftA, ds);
    await mkPresent(ids.tenantA, ids.empOther, ids.branchA, ids.shiftA, ds);
  }
});

after(async () => {
  try {
    restoreR2();
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// Create + recompute a DRAFT run scoped to branchA. Returns the run id.
async function createDraftRecomputed(periodStart = PERIOD_START, periodEnd = PERIOD_END) {
  const c = await api('POST', '/v1/payroll-runs', {
    token: tokens.adminA, body: { period_start: periodStart, period_end: periodEnd, branch_id: ids.branchA },
  });
  assert.equal(c.status, 201, JSON.stringify(c.json));
  const runId = c.json.run.id;
  const rc = await api('POST', `/v1/payroll-runs/${runId}/recompute`, { token: tokens.adminA });
  assert.equal(rc.status, 200, JSON.stringify(rc.json));
  return runId;
}
async function finalize(runId) {
  const f = await api('POST', `/v1/payroll-runs/${runId}/finalize`, { token: tokens.adminA });
  assert.equal(f.status, 200, JSON.stringify(f.json));
}

// ── T2: draft → 409 not_finalized ───────────────────────────────────────────────
describe('T2 generate on a draft → 409', () => {
  it('rejects generate on a draft run', async (t) => {
    if (!ready) return t.skip(SKIP);
    const runId = await createDraftRecomputed('2026-06-01', '2026-06-30');
    const g = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.adminA });
    assert.equal(g.status, 409, JSON.stringify(g.json));
    assert.equal(g.json.error, 'not_finalized');
  });
});

// ── T1 + T3 + T5 + T6: generate, idempotency, self-scope, admin list ─────────────
describe('T1/T3/T5/T6 generate + distribution', () => {
  let runId;
  it('admin generates payslips for a finalized run', async (t) => {
    if (!ready) return t.skip(SKIP);
    runId = await createDraftRecomputed('2026-07-01', '2026-07-31');
    await finalize(runId);
    const g = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.adminA });
    assert.equal(g.status, 200, JSON.stringify(g.json));
    assert.equal(g.json.generated, 2); // empGolden + empOther
    assert.equal(g.json.period_month, '2026-07');

    // Rows exist + the stored objects are real PDFs.
    const { rows } = await adminPool.query(
      'SELECT pdf_r2_key, period_month FROM anvatrix.payslips WHERE tenant_id = $1 AND period_month = $2',
      [ids.tenantA, '2026-07']
    );
    assert.equal(rows.length, 2);
    for (const r of rows) {
      assert.ok(r.pdf_r2_key.startsWith(`tenant/${ids.tenantA}/payslip/`));
      const buf = r2store.get(r.pdf_r2_key);
      assert.ok(buf && buf.slice(0, 5).toString() === '%PDF-', 'stored object is a PDF');
    }
  });

  it('re-generate is idempotent (no dup rows; UNIQUE(tenant,run_line_id))', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.adminA });
    assert.equal(g.status, 200, JSON.stringify(g.json));
    const { rows } = await adminPool.query(
      'SELECT count(*)::int AS n FROM anvatrix.payslips WHERE tenant_id = $1 AND period_month = $2',
      [ids.tenantA, '2026-07']
    );
    assert.equal(rows[0].n, 2, 'still exactly 2 rows after a second generate');
  });

  it('GET /v1/payslips returns ONLY the caller own payslips (self-scope D8.3)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('GET', '/v1/payslips?month=2026-07', { token: tokens.empGolden });
    assert.equal(g.status, 200, JSON.stringify(g.json));
    assert.equal(g.json.payslips.length, 1);
    assert.equal(g.json.payslips[0].user_id, ids.empGolden);
    assert.ok(g.json.payslips[0].download_url, 'has a presigned url');

    const o = await api('GET', '/v1/payslips?month=2026-07', { token: tokens.empOther });
    assert.equal(o.json.payslips.length, 1);
    assert.equal(o.json.payslips[0].user_id, ids.empOther);
  });

  it('GET /v1/users/:id/payslips — admin sees the employee list', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('GET', `/v1/users/${ids.empGolden}/payslips`, { token: tokens.adminA });
    assert.equal(g.status, 200, JSON.stringify(g.json));
    assert.ok(g.json.payslips.length >= 1);
    assert.ok(g.json.payslips.every((p) => p.user_id === ids.empGolden));

    // A manager of the SAME branch may view the employee's payslips (branch-scoped read).
    const m = await api('GET', `/v1/users/${ids.empGolden}/payslips`, { token: tokens.mgrA });
    assert.equal(m.status, 200, JSON.stringify(m.json));
    assert.ok(m.json.payslips.every((p) => p.user_id === ids.empGolden));
  });

  it('single download endpoint — owner OK', async (t) => {
    if (!ready) return t.skip(SKIP);
    const list = await api('GET', '/v1/payslips?month=2026-07', { token: tokens.empGolden });
    const pid = list.json.payslips[0].id;
    const d = await api('GET', `/v1/payslips/${pid}/download`, { token: tokens.empGolden });
    assert.equal(d.status, 200, JSON.stringify(d.json));
    assert.ok(d.json.download_url);
    // A different (non-owner, non-admin) employee may NOT download it → 404.
    const x = await api('GET', `/v1/payslips/${pid}/download`, { token: tokens.empOther });
    assert.equal(x.status, 404);
  });
});

// ── T4: FROZEN PDF (D8.2 / L-IMMUT-1) — mutate the group post-finalize → byte-identical PDF ──
describe('T4 frozen PDF after a post-finalize group mutation', () => {
  it('re-generated PDF is byte-identical even after the group heads change', async (t) => {
    if (!ready) return t.skip(SKIP);
    // A CLOSED period. finalize refuses any run whose period_end is still >= CURRENT_DATE
    // (payrollRuns.js 'payroll_period_not_closed'), so a month taken from the suite's own year must
    // already be over - this used to be August, which fails for the whole of every August.
    const runId = await createDraftRecomputed('2026-04-01', '2026-04-30');
    await finalize(runId);

    const g1 = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.adminA });
    assert.equal(g1.status, 200, JSON.stringify(g1.json));
    // Snapshot the bytes for empGolden's payslip.
    const before = (await adminPool.query(
      `SELECT pdf_r2_key FROM anvatrix.payslips WHERE tenant_id = $1 AND user_id = $2 AND period_month = '2026-04'`,
      [ids.tenantA, ids.empGolden]
    )).rows[0].pdf_r2_key;
    const beforeBytes = Buffer.from(r2store.get(before));

    // MUTATE the group's heads drastically AFTER finalize (would change a LIVE recompute).
    const mutated = JSON.parse(JSON.stringify(GROUP_CONFIG));
    mutated.gross_wages_heads[0].calc_value = 90; // Basic 50% → 90% — big change
    await adminPool.query(
      'UPDATE anvatrix.payroll_groups SET config = $1::jsonb WHERE id = $2',
      [JSON.stringify(mutated), ids.groupA]
    );

    // Re-generate. The PDF must render from the FROZEN line + snapshot, NOT the mutated group.
    const g2 = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.adminA });
    assert.equal(g2.status, 200, JSON.stringify(g2.json));
    const after = (await adminPool.query(
      `SELECT pdf_r2_key FROM anvatrix.payslips WHERE tenant_id = $1 AND user_id = $2 AND period_month = '2026-04'`,
      [ids.tenantA, ids.empGolden]
    )).rows[0].pdf_r2_key;
    const afterBytes = Buffer.from(r2store.get(after));

    assert.ok(beforeBytes.equals(afterBytes), 'frozen PDF must be byte-identical after a group mutation');

    // Restore the group config for any later assertions.
    await adminPool.query(
      'UPDATE anvatrix.payroll_groups SET config = $1::jsonb WHERE id = $2',
      [JSON.stringify(GROUP_CONFIG), ids.groupA]
    );
  });
});

// ── T7: payslip_template round-trip via /v1/settings (no migration) ──────────────
describe('T7 payslip_template settings round-trip', () => {
  it('PATCH then GET round-trips the template', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tpl = { company_name: 'Acme Industries Pvt Ltd', address: '12 MG Road, Mumbai', contact: 'hr@acme.in' };
    const p = await api('PATCH', '/v1/settings', { token: tokens.adminA, body: { payslip_template: tpl } });
    assert.equal(p.status, 200, JSON.stringify(p.json));
    assert.deepEqual(p.json.tenant.payslip_template, tpl);

    const g = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.deepEqual(g.json.tenant.payslip_template, tpl);

    // A partial PATCH (only address) keeps the other fields.
    const p2 = await api('PATCH', '/v1/settings', { token: tokens.adminA, body: { payslip_template: { address: 'New Address' } } });
    assert.equal(p2.json.tenant.payslip_template.company_name, 'Acme Industries Pvt Ltd');
    assert.equal(p2.json.tenant.payslip_template.address, 'New Address');
  });
});

// ── T8: payout CSV (M-PAYOUT-1) ──────────────────────────────────────────────────
describe('T8 payout CSV export', () => {
  it('finalized run → CSV with name / bank A/C / IFSC / net_payable; draft → 409', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Draft → 409.
    const draftId = await createDraftRecomputed('2026-03-01', '2026-03-31');
    const d = await api('GET', `/v1/payroll-runs/${draftId}/payout.csv`, { token: tokens.adminA, raw: true });
    assert.equal(d.status, 409);

    await finalize(draftId);
    const c = await api('GET', `/v1/payroll-runs/${draftId}/payout.csv`, { token: tokens.adminA, raw: true });
    assert.equal(c.status, 200);
    assert.match(c.headers.get('content-type') || '', /text\/csv/);
    assert.match(c.text, /Employee Name,Employee Code,Account Holder,Bank A\/C No,IFSC,Net Payable/);
    assert.match(c.text, /000111222333/);   // a bank A/C
    assert.match(c.text, /HDFC0000123/);     // IFSC
  });
});

// ── T9: RBAC + 503 ───────────────────────────────────────────────────────────────
describe('T9 RBAC + auth', () => {
  it('a plain user cannot generate (403)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const runId = await createDraftRecomputed('2026-02-01', '2026-02-28');
    await finalize(runId);
    const g = await api('POST', `/v1/payroll-runs/${runId}/payslips/generate`, { token: tokens.empGolden });
    assert.equal(g.status, 403);
  });
  it('no token → 401', async () => {
    const g = await api('GET', '/v1/payslips');
    assert.equal(g.status, 401);
  });
});
