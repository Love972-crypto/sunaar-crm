// Owner-hand: credit a tenant's monthly leave accrual ON DEMAND (Sprint 13, Day 61).
// The sweeper self-fires on the 1st @ 02:00 anchor-branch-local; but today may not be the 1st,
// so run this once after the migration to SEE balances land (the Day-61 acceptance proof).
//
//   node db/run-accrual-now.js <tenantId> [YYYY-MM-DD]   (asOfDate default = this IST month's 1st)
//
// Idempotent: re-running the same tenant/month is a no-op (the leave_accrual_runs claim).
const { adminPool } = require('../src/db');
const { runAccrual } = require('../src/jobs/leaveAccrualSweeper');

(async () => {
  const tenantId = process.argv[2];
  if (!tenantId) {
    console.error('usage: node db/run-accrual-now.js <tenantId> [YYYY-MM-DD]');
    process.exit(1);
  }
  try {
    const asOfDate =
      process.argv[3] ||
      (
        await adminPool.query(
          "SELECT to_char(date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata'), 'YYYY-MM-DD') AS d"
        )
      ).rows[0].d;

    const outcome = await runAccrual({ tenantId, asOfDate });
    console.log(`[run-accrual-now] tenant=${tenantId} asOf=${asOfDate} → ${outcome}`);

    const r = await adminPool.query(
      `SELECT lt.key,
              count(*)::int        AS users,
              sum(lb.accrued)      AS total_accrued
         FROM anvatrix.leave_balances lb
         JOIN anvatrix.leave_types lt ON lt.id = lb.leave_type_id
        WHERE lb.tenant_id = $1
        GROUP BY lt.key
        ORDER BY lt.key`,
      [tenantId]
    );
    if (r.rows.length === 0) {
      console.log('  (no leave_balances rows — did the tenant get leave_types seeded?)');
    }
    for (const row of r.rows) {
      console.log(`  ${row.key}: ${row.users} user(s), ${row.total_accrued} day(s) accrued`);
    }
  } catch (e) {
    console.error('[run-accrual-now] failed:', e.message);
    process.exitCode = 1;
  } finally {
    await adminPool.end();
  }
})();
