// ============================================================================
// Day 61 — leave accrual + leave schema. Live Neon, zz61test- prefix, FK-safe teardown.
// SELF-SKIPS until migrate-leave-tables.sql is run (npm run migrate:rls). Seeds via adminPool;
// drives the accrual via runAccrual({asOfDate}) directly (the date-injectable seam — the wall-
// clock gate lives in tick(), which a test can't fast-forward).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const { runAccrual } = require('../src/jobs/leaveAccrualSweeper');

const PREFIX = 'zz61test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const TZ = 'Asia/Kolkata';
const SKIP = 'leave tables not migrated yet — run: node db/run-sql.js migrate-leave-tables.sql + npm run migrate:rls';

let ready = false;
let assignmentsReady = false;
let seq = 0;
const ids = { tenant: null, branch: null, elType: null, clType: null };

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['leave_balances', 'leave_requests',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant() {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [`${SLUG}-${(seq += 1)}`, 'ZZ61 Leave', `${SLUG}@zz61.invalid`]
  )).rows[0].id;
}

async function mkBranch(tenantId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ',$3) RETURNING id`,
    [tenantId, `${SLUG}-hq${(seq += 1)}`, TZ]
  )).rows[0].id;
}

async function mkLeaveType(tenantId, key, quota, pattern) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, accrual_pattern)
     VALUES ($1,$2,$3,$4,$5) RETURNING id`,
    [tenantId, key, `${key} leave`, quota, pattern]
  )).rows[0].id;
}

async function mkUser(tenantId, branchId, { joining = '2025-01-01' } = {}) {
  seq += 1;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active, date_of_joining)
     VALUES ($1,$2,'user',$3,$4,$5,$6,TRUE,TRUE,$7) RETURNING id`,
    [tenantId, branchId, `${SLUG}-u${seq}`, `9610${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zz61.invalid`, FAKE_HASH, joining]
  )).rows[0].id;
  if (assignmentsReady) {
    await adminPool.query(
      `INSERT INTO anvatrix.employee_leave_assignments
         (tenant_id,user_id,leave_type_id,effective_from,entitlement_amount,
          accrual_pattern,accrual_every_n_present_days,is_flexible_off,assignment_source)
       SELECT $1,$2,lt.id,'1900-01-01',
              CASE WHEN lt.accrual_pattern='monthly' THEN ROUND(lt.default_annual_quota/12.0,2)
                   WHEN lt.accrual_pattern IN ('per_present_days','on_earn') THEN 1
                   ELSE lt.default_annual_quota END,
              lt.accrual_pattern,lt.accrual_every_n_present_days,lt.is_flexible_off,'system'
         FROM anvatrix.leave_types lt WHERE lt.tenant_id=$1 AND lt.is_active`,
      [tenantId, userId]
    );
  }
  return userId;
}

const balOf = (tenantId, userId, typeId) => adminPool.query(
  'SELECT accrued, closing FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3',
  [tenantId, userId, typeId]
).then((r) => r.rows[0]);

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.leave_accrual_runs') AS t")).rows[0].t != null;
  assignmentsReady = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS ready"
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = await mkTenant();
  ids.branch = await mkBranch(ids.tenant);
  ids.elType = await mkLeaveType(ids.tenant, 'EL', 18, 'monthly'); // → 1.50/mo
  ids.clType = await mkLeaveType(ids.tenant, 'CL', 12, 'annual');  // never monthly-credited
});

after(async () => {
  try { if (ready) await sweep(); } finally { await adminPool.end(); }
});

describe('Day61 — leave accrual', () => {
  it('credits MONTHLY types only, creating the first-of-FY row; closing is generated', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser(ids.tenant, ids.branch); // joined 2025 → full month
    const out = await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-06-01' });
    assert.equal(out, 'credited', 'first run credits');

    const el = await balOf(ids.tenant, u, ids.elType);
    assert.ok(el, 'EL balance row auto-created (ON CONFLICT INSERT, no prior row)');
    assert.equal(Number(el.accrued), 1.5, '18/12 = 1.50');
    assert.equal(Number(el.closing), 1.5, 'closing GENERATED = opening+accrued-used-... = 1.50');

    const cl = await balOf(ids.tenant, u, ids.clType);
    assert.equal(cl, undefined, 'annual CL type is NOT credited by the monthly job');
  });

  it('is idempotent — a second run for the same month is a no-op (one accrual_runs row)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser(ids.tenant, ids.branch);
    await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-06-01' }); // already claimed by test 1, but credits u
    const before = Number((await balOf(ids.tenant, u, ids.elType))?.accrued ?? 0);

    const out = await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-06-01' });
    assert.equal(out, 'already-ran', 'the claim blocks a re-credit');
    const after = Number((await balOf(ids.tenant, u, ids.elType))?.accrued ?? 0);
    assert.equal(after, before, 'accrued unchanged on re-run');

    const runs = await adminPool.query(
      "SELECT count(*)::int AS n FROM anvatrix.leave_accrual_runs WHERE tenant_id=$1 AND accrual_month='2026-06-01'",
      [ids.tenant]
    );
    assert.equal(runs.rows[0].n, 1, 'exactly one accrual_runs row for the month');
  });

  it('pro-rates a mid-month joiner (actual days-in-month, join day inclusive)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser(ids.tenant, ids.branch, { joining: '2026-09-16' }); // Sep = 30 days
    const out = await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-09-01' });
    assert.equal(out, 'credited');
    const el = await balOf(ids.tenant, u, ids.elType);
    // days_remaining = 30 - 16 + 1 = 15; ratio = 15/30 = 0.5; 1.50 * 0.5 = 0.75
    assert.equal(Number(el.accrued), 0.75, 'pro-rata = quota/12 × 15/30');
  });

  it('does NOT touch another tenant (cross-tenant safety on adminPool)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const tB = await mkTenant();
    const bB = await mkBranch(tB);
    await mkLeaveType(tB, 'EL', 18, 'monthly');
    const uB = await mkUser(tB, bB);
    await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-10-01' }); // accrue tenant A only
    const rows = await adminPool.query('SELECT count(*)::int AS n FROM anvatrix.leave_balances WHERE tenant_id=$1', [tB]);
    assert.equal(rows.rows[0].n, 0, 'tenant B has no balances after tenant A accrues');
    assert.ok(uB, 'tenant B user exists (sanity)');
  });

  it('leave_requests.doc_file_id accepts a bare UUID (no files FK)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser(ids.tenant, ids.branch);
    await assert.doesNotReject(adminPool.query(
      `INSERT INTO anvatrix.leave_requests (tenant_id, user_id, leave_type_id, from_date, to_date, total_days, doc_file_id)
       VALUES ($1,$2,$3,'2026-06-10','2026-06-12',3, gen_random_uuid())`,
      [ids.tenant, u, ids.elType]
    ));
  });

  it('rejects a duplicate company-wide holiday (NULL branch) — 23505', async (t) => {
    if (!ready) return t.skip(SKIP);
    const ins = () => adminPool.query(
      "INSERT INTO anvatrix.holidays (tenant_id, branch_id, date, name) VALUES ($1, NULL, '2026-11-08', 'Diwali')",
      [ids.tenant]
    );
    await ins();
    await assert.rejects(ins(), (e) => e.code === '23505', 'the partial unique index blocks the dup');
  });

  it('accumulates across two consecutive months (ON CONFLICT DO UPDATE accrued += )', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Fully-tenured user (joined 2025) on EL (monthly, 18/yr → 1.50/mo). Nov + Dec 2026 are
    // UNCLAIMED months (06/09/10 are used by the other tests) and share one FY (Apr-1 anchor),
    // so both credits land on the SAME balance row → accrued accumulates 1.50 + 1.50 = 3.00.
    const u = await mkUser(ids.tenant, ids.branch, { joining: '2025-01-01' });
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-11-01' }), 'credited', 'Nov credits');
    assert.equal(Number((await balOf(ids.tenant, u, ids.elType)).accrued), 1.5, 'one month → 1.50');
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-12-01' }), 'credited', 'Dec credits');

    const el = await balOf(ids.tenant, u, ids.elType);
    assert.equal(Number(el.accrued), 3.0, '1.50 (Nov) + 1.50 (Dec) accumulated on one FY row');
    assert.equal(Number(el.closing), 3.0, 'closing tracks accrued (no used)');

    // Idempotency ledger: exactly one claim row per month, same FY.
    const runs = await adminPool.query(
      `SELECT to_char(accrual_month,'YYYY-MM-DD') AS m
         FROM anvatrix.leave_accrual_runs
        WHERE tenant_id=$1 AND accrual_month IN ('2026-11-01','2026-12-01')
        ORDER BY accrual_month`,
      [ids.tenant]
    );
    assert.deepEqual(runs.rows.map((r) => r.m), ['2026-11-01', '2026-12-01'], 'a claim row exists for each month');
  });
});

describe('Day61 — FY carry-forward (company-configured cap)', () => {
  // Carry runs inside the earned/policy block, so it needs the policy migration.
  let policyReady = false;
  before(async () => {
    if (!ready) return;
    policyReady = (await adminPool.query(
      `SELECT EXISTS (SELECT 1 FROM information_schema.columns
         WHERE table_schema='anvatrix' AND table_name='leave_types'
           AND column_name='accrual_every_n_present_days') AS e`
    )).rows[0].e === true;
  });

  it('carries prev-FY closing into the new-FY opening, capped at carry_forward_max (NULL = lapse)', async (t) => {
    if (!ready || !policyReady) return t.skip(SKIP);
    const tenant = await mkTenant();
    const branch = await mkBranch(tenant);
    const mkCap = (key, cap) => adminPool.query(
      `INSERT INTO anvatrix.leave_types
         (tenant_id, key, name, default_annual_quota, accrual_pattern, carry_forward_max)
       VALUES ($1,$2,$3,12,'annual',$4) RETURNING id`,
      [tenant, `${SLUG}-${key}${(seq += 1)}`, `${key} leave`, cap]
    ).then((r) => r.rows[0].id);
    const bigCap = await mkCap('CAP30', 30);       // cap ≥ balance → carry all
    const smallCap = await mkCap('CAP5', 5);        // cap < balance → carry only the cap
    const noCarry = await mkCap('NOCARRY', null);   // NULL cap → lapse
    const u = await mkUser(tenant, branch);

    // Seed the OUTGOING FY (2025-04-01): closing = 0 + 18 − 6 = 12 for each type.
    for (const typeId of [bigCap, smallCap, noCarry]) {
      // eslint-disable-next-line no-await-in-loop
      await adminPool.query(
        `INSERT INTO anvatrix.leave_balances
           (tenant_id, user_id, leave_type_id, fy_start_date, opening, accrued, used)
         VALUES ($1,$2,$3,'2025-04-01',0,18,6)`,
        [tenant, u, typeId]
      );
    }

    const openingOf = (typeId) => adminPool.query(
      `SELECT opening FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date='2026-04-01'`,
      [tenant, u, typeId]
    ).then((r) => r.rows[0]);

    // First accrual of the NEW FY (April 1) → triggers the closeout + carry.
    const out = await runAccrual({ tenantId: tenant, asOfDate: '2026-04-01' });
    assert.equal(out, 'credited');

    assert.equal(Number((await openingOf(bigCap)).opening), 12, 'cap 30 ≥ 12 → all 12 carried');
    assert.equal(Number((await openingOf(smallCap)).opening), 5, 'cap 5 < 12 → only 5 carried, 7 lapse');
    assert.equal(await openingOf(noCarry), undefined, 'NULL cap → nothing carried (no new-FY opening row)');

    // Idempotent: the claimed month re-runs as a no-op; opening unchanged.
    const again = await runAccrual({ tenantId: tenant, asOfDate: '2026-04-01' });
    assert.equal(again, 'already-ran');
    assert.equal(Number((await openingOf(bigCap)).opening), 12, 're-run keeps the opening');
  });
});
