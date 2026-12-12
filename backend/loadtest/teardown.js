'use strict';
// ============================================================================
// Day 45 (T1 load test) — FK-safe, prefix-scoped teardown of the zzload- tenants.
// OWNER-HAND. Child tables first (no cascade on the FK-less ones), then tenants.
// (Prefer just dropping the disposable Neon branch — this is the in-place option.)
//   node loadtest/teardown.js
// ============================================================================
const { adminPool } = require('../src/db');

const PREFIX = 'zzload-';
// Child→parent order (mirrors the proven provision.test.js sweep) so FK-less child
// rows are removed before their parents and never orphan.
const TABLES = [
  'refresh_tokens',
  'customer_communications', // Day 79: the webhook load test writes these — sweep before customers
  'customer_stage_transitions',
  'customer_sources',
  'customers',
  'tenant_comms_config', // Day 79: the seeded per-tenant webhook secret
  'pipeline_stages',
  'pipelines',
  'tenant_subscriptions',
  'users',
  'branches',
];

async function main() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const tbl of TABLES) {
    const r = await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
    process.stderr.write(`  ${tbl.padEnd(28)} ${r.rowCount}\n`);
  }
  const r = await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
  process.stderr.write(`  ${'tenants'.padEnd(28)} ${r.rowCount}\n✔ teardown done\n`);
  await adminPool.end();
}

main().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
