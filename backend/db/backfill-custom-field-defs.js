'use strict';
// ============================================================================
// One-time backfill: materialise each EXISTING tenant's industry custom-field presets
// into anvatrix.custom_field_definitions as editable rows (idempotent — ON CONFLICT
// DO NOTHING). New tenants are seeded at provision; this covers tenants created before
// the feature. Safe to re-run.
//
// 🚩 OWNER runs AFTER the migration + RLS:
//     node db/run-sql.js migrate-custom-field-defs.sql
//     npm run migrate:rls
//     node db/backfill-custom-field-defs.js
// ============================================================================
const { adminPool } = require('../src/db');
const { seedFieldDefs } = require('../src/services/customFields');

async function main() {
  const { rows: tenants } = await adminPool.query(
    'SELECT id, industry FROM anvatrix.tenants ORDER BY created_at',
  );
  let total = 0;
  for (const t of tenants) {
    // eslint-disable-next-line no-await-in-loop
    const n = await seedFieldDefs(adminPool, t.id, t.industry);
    total += n;
    console.log(`[backfill] ${t.id} (${t.industry || 'no-industry'}) → ${n} preset defs ensured`);
  }
  console.log(
    `[backfill] done — ${tenants.length} tenants, ${total} preset definitions ensured (idempotent).`,
  );
  await adminPool.end();
}

main().catch((e) => {
  console.error('[backfill] failed:', e.message);
  process.exit(1);
});
