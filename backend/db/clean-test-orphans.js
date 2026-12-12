'use strict';
// ============================================================================
// Owner-hand cleanup of leftover TEST tenants that an interrupted `npm test` run
// orphaned (the onboarding/comms test sweeps occasionally FK-violate on Neon and
// leave `zztonb…` / `zz**test-` tenants behind — SESSION-HANDOFF §0.8 "known flake").
//
//   node db/clean-test-orphans.js            → cleans the default test prefixes
//   node db/clean-test-orphans.js zztonb     → clean only one prefix
//
// 🔴 Test data ONLY. It deletes tenants whose slug starts with a KNOWN test prefix
//    (all begin 'zz') — your real tenants / demo companies are never matched.
//    FK-safe child→parent order (same as the test sweeps). Run it, then re-run `npm test`.
// ============================================================================
const { adminPool } = require('../src/db');

// Every test-fixture slug prefix used across backend/test/*. All start with 'zz' — a
// convention no real tenant uses. Pass an explicit prefix as argv[2] to scope to one.
const DEFAULT_PREFIXES = ['zztonb', 'zz71test', 'zz72test', 'zz74test', 'zzload', 'zz-ai-'];
const prefixes = process.argv[2] ? [process.argv[2]] : DEFAULT_PREFIXES;

// Union of the child tables the various test sweeps clear, child→parent so no FK orphans.
// (`try/catch` per table so a not-yet-migrated table is a clean skip, not a crash.)
const TABLES = [
  'ai_knowledge_chunks',
  'ai_knowledge_docs',
  'ai_usage_events',
  'ai_reply_jobs',
  'ai_conversations',
  'ai_agent_channels',
  'ai_agents',
  'social_outbound_operations',
  'social_messages',
  'social_threads',
  'social_identities',
  'social_inbound_events',
  'channel_connections',
  'communication_costs',
  'notifications',
  'tenant_onboarding_progress',
  'bsp_failover_log',
  'customer_communications',
  'tenant_comms_config',
  'refresh_tokens',
  'customer_stage_transitions',
  'customer_sources',
  'customers',
  'pipeline_stages',
  'pipelines',
  'tenant_subscriptions',
  'users',
  'branches',
];

async function cleanPrefix(prefix) {
  const like = [`${prefix}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  let total = 0;
  for (const tbl of TABLES) {
    try {
      const r = await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
      if (r.rowCount) { process.stderr.write(`  ${tbl.padEnd(28)} ${r.rowCount}\n`); total += r.rowCount; }
    } catch (e) {
      process.stderr.write(`  ${tbl.padEnd(28)} (skip: ${e.message})\n`);
    }
  }
  const r = await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
  process.stderr.write(`  ${'tenants'.padEnd(28)} ${r.rowCount}\n`);
  return total + r.rowCount;
}

async function main() {
  let grand = 0;
  for (const p of prefixes) {
    process.stderr.write(`\n── prefix ${p}% ──\n`);
    grand += await cleanPrefix(p); // eslint-disable-line no-await-in-loop
  }
  process.stderr.write(`\n✔ cleaned ${grand} rows across ${prefixes.length} test prefix(es). Re-run npm test.\n`);
  await adminPool.end();
}

main().catch((e) => { console.error(e); process.exitCode = 1; });
