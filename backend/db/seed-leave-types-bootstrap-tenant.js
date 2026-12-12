// Owner-hand backfill (Sprint 13, Day 61): the bootstrap/dev tenant was created by db/seed.js
// (NOT provisionTenant), so it has ZERO leave_types — every Day-63 leave screen would render
// blank against it. Run this ONCE after migrate-leave-tables.sql + migrate:rls to seed the dev
// tenant's leave types AND populate starter balances (via a real accrual) so the UI shows data.
//
//   node db/seed-leave-types-bootstrap-tenant.js
//
// Idempotent: ON CONFLICT on the types, and the accrual claim makes the balance credit fire-once.
const { adminPool } = require('../src/db');
const { config } = require('../src/config');
const { seedLeaveTypes } = require('../src/services/leaveDefaults');
const { runAccrual } = require('../src/jobs/leaveAccrualSweeper');

(async () => {
  try {
    const slug = config.bootstrap.tenantSlug;
    const t = (await adminPool.query('SELECT id FROM anvatrix.tenants WHERE slug = $1', [slug])).rows[0];
    if (!t) {
      console.error(`[bootstrap-leave] tenant '${slug}' not found — run db/seed.js first`);
      process.exitCode = 1;
      return;
    }

    const client = await adminPool.connect();
    let seeded = 0;
    try {
      await client.query('BEGIN');
      seeded = await seedLeaveTypes(client, t.id, { isActive: true });
      await client.query('COMMIT');
    } catch (e) {
      await client.query('ROLLBACK').catch(() => {});
      throw e;
    } finally {
      client.release();
    }
    console.log(`[bootstrap-leave] ${slug}: seeded ${seeded} leave type(s)`);

    // Populate starter balances so the Day-63 LeaveBalancePage shows non-zero data immediately.
    const asOfDate = (
      await adminPool.query(
        "SELECT to_char(date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata'), 'YYYY-MM-DD') AS d"
      )
    ).rows[0].d;
    const out = await runAccrual({ tenantId: t.id, asOfDate });
    console.log(`[bootstrap-leave] accrual for ${asOfDate} → ${out}`);
  } catch (e) {
    console.error('[bootstrap-leave] failed:', e.message);
    process.exitCode = 1;
  } finally {
    await adminPool.end();
  }
})();
