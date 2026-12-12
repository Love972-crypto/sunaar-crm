// ============================================================================
// Leave Policy — earned-mode accrual ('per_present_days': every N present-day-credits → 1 leave).
// Live Neon, zzlea-test- prefix, FK-safe teardown. SELF-SKIPS until migrate-leave-policy.sql has
// run (needs leave_types.accrual_every_n_present_days). Drives runAccrual({asOfDate}) directly
// (the date-injectable seam); each test claims its OWN month — the stateless recompute makes
// cross-test runs benign (later runs re-derive every user's target from attendance ground truth).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const { runAccrual } = require('../src/jobs/leaveAccrualSweeper');

const PREFIX = 'zzlea-test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'leave policy not migrated — run: node db/run-sql.js migrate-leave-policy.sql';

let ready = false;
let assignmentsReady = false;
let seq = 0;
const ids = { tenant: null, branch: null, earnType: null, elType: null };

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['attendance_records', 'leave_balances', 'leave_requests',
    'leave_assignment_monthly_credits', 'leave_accrual_runs',
    'employee_leave_assignments', 'leave_types', 'holidays', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ joining = '2025-01-01' } = {}) {
  seq += 1;
  const userId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active, date_of_joining)
     VALUES ($1,$2,'user',$3,$4,$5,$6,TRUE,TRUE,$7) RETURNING id`,
    [ids.tenant, ids.branch, `${SLUG}-u${seq}`, `9630${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zzlea.invalid`, FAKE_HASH, joining]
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
      [ids.tenant, userId]
    );
  }
  return userId;
}

// n attendance_records rows of `status`, consecutive days starting at startYmd (one row per day —
// the (tenant,user,date) UNIQUE holds as long as callers use disjoint ranges per user).
async function mkAttendance(userId, startYmd, n, status = 'present') {
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, status, worked_minutes)
     SELECT $1, $2, $3, d::date, $4, 480
       FROM generate_series($5::date, $5::date + ($6 - 1) * interval '1 day', interval '1 day') AS d`,
    [ids.tenant, userId, ids.branch, status, startYmd, n]
  );
}

const balOf = (userId, typeId) => adminPool.query(
  'SELECT accrued, used, closing FROM anvatrix.leave_balances WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3',
  [ids.tenant, userId, typeId]
).then((r) => r.rows[0]);

before(async () => {
  ready = (await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types' AND column_name='accrual_every_n_present_days'`
  )).rows.length > 0;
  assignmentsReady = (await adminPool.query(
    "SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL AS ready"
  )).rows[0].ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings) VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [SLUG, 'ZZLEA Earned', `${SLUG}@zzlea.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1,$2,'HQ','Asia/Kolkata') RETURNING id`,
    [ids.tenant, `${SLUG}-hq`]
  )).rows[0].id;
  ids.earnType = (await adminPool.query(
    `INSERT INTO anvatrix.leave_types
       (tenant_id, key, name, default_annual_quota, accrual_pattern,
        accrual_every_n_present_days${assignmentsReady ? ', default_entitlement_amount' : ''})
     VALUES ($1,'EARN','Earned by attendance',0,'per_present_days',20${assignmentsReady ? ',1' : ''})
     RETURNING id`, [ids.tenant]
  )).rows[0].id;
  ids.elType = (await adminPool.query(
    `INSERT INTO anvatrix.leave_types
       (tenant_id, key, name, default_annual_quota, accrual_pattern
        ${assignmentsReady ? ', default_entitlement_amount' : ''})
     VALUES ($1,'EL','Earned Leave',18,'monthly'${assignmentsReady ? ',1.5' : ''})
     RETURNING id`, [ids.tenant]
  )).rows[0].id;
});

after(async () => {
  try { if (ready) await sweep(); } finally { await adminPool.end(); }
});

// FY anchor for every date below = 2026-04-01 (April default; tests stay inside Apr'26–Mar'27).
describe('Leave Policy — per_present_days earned accrual', () => {
  it('credits FLOOR(present/N) at month-end; monthly types still credit in the same run', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 26, 'present'); // 26 credits @ N=20
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-05-01' }), 'credited');
    assert.equal(Number((await balOf(u, ids.earnType)).accrued), 1, 'floor(26/20) = 1');
    assert.equal(Number((await balOf(u, ids.elType)).accrued), 1.5, 'monthly EL credit unaffected (18/12)');
  });

  it('carries the remainder — cumulative from FY start, no per-month rounding', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 26, 'present'); // Apr: 26
    await mkAttendance(u, '2026-05-01', 14, 'present'); // May: +14 → 40 cumulative
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-06-01' }), 'credited');
    assert.equal(Number((await balOf(u, ids.earnType)).accrued), 2, 'floor(40/20) = 2 (6-day Apr remainder carried)');
  });

  it('weights day-credits: half_day = 0.5; late/late_fined = 1', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 17, 'present');   // 17
    await mkAttendance(u, '2026-04-18', 2, 'late');       // +2 → 19
    await mkAttendance(u, '2026-04-20', 2, 'half_day');   // +1 → 20 exactly
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-07-01' }), 'credited');
    assert.equal(Number((await balOf(u, ids.earnType)).accrued), 1, '17 + 2 + 2×0.5 = 20 → 1 leave');
  });

  it('leave/holiday/weekly_off/absent rows earn nothing', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 15, 'present');
    await mkAttendance(u, '2026-04-16', 5, 'leave');
    await mkAttendance(u, '2026-04-21', 3, 'holiday');
    await mkAttendance(u, '2026-04-24', 2, 'weekly_off');
    await mkAttendance(u, '2026-04-26', 3, 'absent');
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-08-01' }), 'credited');
    const bal = await balOf(u, ids.earnType);
    assert.equal(bal, undefined, '15 credits < 20 → target 0 → no row (WHERE target > 0)');
  });

  it('ratchet: a recompute never LOWERS accrued (credits once granted are never revoked)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 26, 'present'); // target would be 1
    await adminPool.query(
      `INSERT INTO anvatrix.leave_balances (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
       VALUES ($1,$2,$3,'2026-04-01',5)`,
      [ids.tenant, u, ids.earnType]
    );
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-09-01' }), 'credited');
    assert.equal(Number((await balOf(u, ids.earnType)).accrued), 5, 'target 1 < accrued 5 → untouched');
  });

  it('self-heals a backdated correction at the NEXT month-end (stateless recompute)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-04-01', 19, 'present'); // 19 < 20 → nothing
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-10-01' }), 'credited');
    assert.equal(await balOf(u, ids.earnType), undefined, '19/20 → no credit yet');
    // Backdated fix: one more April day turns out present (e.g. a correction approved later).
    await mkAttendance(u, '2026-04-20', 1, 'present'); // → 20 cumulative
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-11-01' }), 'credited');
    assert.equal(Number((await balOf(u, ids.earnType)).accrued), 1, 'next run re-derives from ground truth → 1');
  });

  it('FY rollover settles the OUTGOING year\'s final month (closeout pass)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    // 20 present days in MARCH 2027 — the last month of FY 2026 (Apr'26–Mar'27). The Apr-1 run's
    // normal window [2027-04-01, 2027-04-01) is empty; only the closeout pass can settle March.
    await mkAttendance(u, '2027-03-01', 20, 'present');
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2027-04-01' }), 'credited');
    const oldFyRow = (await adminPool.query(
      `SELECT accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date='2026-04-01'`,
      [ids.tenant, u, ids.earnType]
    )).rows[0];
    assert.ok(oldFyRow, 'the OUTGOING FY row exists');
    assert.equal(Number(oldFyRow.accrued), 1, 'floor(20/20) = 1 credited into the old FY');
    const newFyRow = (await adminPool.query(
      `SELECT accrued FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date='2027-04-01'`,
      [ids.tenant, u, ids.earnType]
    )).rows[0];
    assert.equal(newFyRow, undefined, 'nothing earned into the NEW FY yet (empty window)');
  });

  it('a deactivated earned type stops accruing (is_active filter)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const u = await mkUser();
    await mkAttendance(u, '2026-05-15', 40, 'present'); // plenty
    await adminPool.query('UPDATE anvatrix.leave_types SET is_active = FALSE WHERE id = $1', [ids.earnType]);
    assert.equal(await runAccrual({ tenantId: ids.tenant, asOfDate: '2026-12-01' }), 'credited');
    assert.equal(await balOf(u, ids.earnType), undefined, 'inactive earned type → no credit');
    assert.equal(Number((await balOf(u, ids.elType)).accrued), 1.5, 'active monthly type still credits');
  });
});
