'use strict';
// ============================================================================
// One-time backfill: seed the default wage components for each EXISTING tenant
// (idempotent — ON CONFLICT (tenant_id,key) DO NOTHING). New tenants are seeded at
// provision (provisionTenant → seedWageComponents); this covers tenants created
// BEFORE the Day-151 payroll module existed (their picker would otherwise be empty).
// Safe to re-run. Mirrors db/backfill-custom-field-defs.js.
//
// 🚩 OWNER runs this only through the normal migration chain:
//     npm run migrate:all
// ============================================================================
const { adminPool } = require('../src/db');
const { seedWageComponents } = require('../src/services/wageComponentDefaults');

async function main() {
  const { rows: tenants } = await adminPool.query(
    'SELECT id FROM anvatrix.tenants ORDER BY created_at',
  );
  let total = 0;
  for (const t of tenants) {
    // eslint-disable-next-line no-await-in-loop
    const n = await seedWageComponents(adminPool, t.id);
    total += n;
    console.log(`[backfill] ${t.id} → ${n} wage components ensured`);
  }
  console.log(
    `[backfill] done — ${tenants.length} tenants, ${total} wage components ensured (idempotent).`,
  );
  await adminPool.end();
}

main().catch((e) => {
  console.error('[backfill] failed:', e.message);
  process.exit(1);
});
