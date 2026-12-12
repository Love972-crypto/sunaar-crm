'use strict';
// ============================================================================
// D-349 — the tenant export must list each logical table ONCE.
//
// Deliberately in its OWN file. tenantExport.test.js drives the sweeper with mocked R2 and
// mail against live fixtures, and its own comment (:141-143) records the hazard: another
// backend running its real tenantExportSweeper on a timer can claim the same job first, and
// the assertion then reads a real presigned URL instead of the stub. Adding a catalogue
// check into that file perturbs the timing of exactly that race - measured: the sweeper case
// passed alone and failed with the extra suite alongside it, twice.
//
// This check needs no fixture, no mock and no HTTP - only the catalogue - so it has no reason
// to share a process with any of that.
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { adminPool } = require('../src/db');
const { exportableTables, EXPORT_DENYLIST } = require('../src/services/tenantExport');
const { after } = require('node:test');

after(async () => { await adminPool.end().catch(() => {}); });
describe('tenant-data-export table discovery', () => {
  // The table list is discovered dynamically so a future tenant-scoped table is picked up with
  // no code change. information_schema reports a partitioned PARENT and each of its PARTITIONS
  // as separate table_names, and SELECTing the parent already returns every partition row - so
  // an unfiltered list writes such a table into the archive twice, with identical rows. That was
  // already true of customer_communications; tenant_audit_log (D-344) would have been the second.
  it('lists partitioned parents but never their partitions', async (t) => {
    const { rows: parts } = await adminPool.query(
      `SELECT c.relname FROM pg_class c
         JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'anvatrix' AND c.relispartition = true`
    );
    if (!parts.length) return t.skip('no partitioned tables on this database');

    const tables = await exportableTables(adminPool);
    const partitionNames = new Set(parts.map((r) => r.relname));
    const leaked = tables.filter((x) => partitionNames.has(x));
    assert.deepEqual(leaked, [], 'a partition in the export list duplicates its parent row-for-row');

    // ...and the fix must not have thrown the parents out with them. Every partitioned parent that
    // carries tenant_id and is not denylisted must still be exported.
    const { rows: parents } = await adminPool.query(
      `SELECT c.relname FROM pg_class c
         JOIN pg_namespace n ON n.oid = c.relnamespace
         JOIN information_schema.columns co
           ON co.table_name = c.relname AND co.table_schema = n.nspname
        WHERE n.nspname = 'anvatrix' AND c.relkind = 'p' AND co.column_name = 'tenant_id'
        GROUP BY c.relname`
    );
    const missing = parents
      .map((r) => r.relname)
      .filter((x) => !EXPORT_DENYLIST.has(x) && !tables.includes(x));
    assert.deepEqual(missing, [], 'a partitioned parent must still be exported, once');

    // No name may appear twice under any circumstances.
    assert.equal(new Set(tables).size, tables.length, 'the export table list must be deduped');
  });
});
