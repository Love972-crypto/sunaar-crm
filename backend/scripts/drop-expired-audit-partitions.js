'use strict';
// ════════════════════════════════════════════════════════════════════════════════
// Audit-log retention — drop monthly partitions past the window. OWNER ONLY (D-360).
//
//   cd backend && npm run audit:drop-expired            # dry run: lists, drops nothing
//   cd backend && npm run audit:drop-expired -- --yes   # actually drops
//
// WHY THIS IS A SCRIPT AND NOT A SWEEPER. The owner split audit retention on 7-Sep-2026:
// jobs/tenantAuditRetentionSweeper.js CREATES the partitions the coming months need (harmless,
// and it must run on a timer because a month whose rows land in the DEFAULT partition can no
// longer be given one), and it REPORTS what has fallen outside the window. Dropping is the
// owner's, run by hand.
//
// The split is enforced by PRIVILEGE, not by a flag. anvatrix.tenant_audit_log_drop_expired() is
// SECURITY INVOKER and granted to no runtime role, so the server process cannot drop an audit
// partition whatever its config says. This script connects as the DB OWNER, which is the only
// identity that can. A flag can be flipped by one env var; a missing GRANT cannot.
//
// The failure mode of forgetting to run this is KEEPING TOO MUCH DATA. For an accountability
// record that is the safe direction, which is the whole reason the split went this way.
// ════════════════════════════════════════════════════════════════════════════════
require('dotenv').config();
const { makeOwnerPool } = require('../src/db');
const { config } = require('../src/config');

const CONFIRM = process.argv.includes('--yes');
const KEEP = config.tenantAuditRetention.retentionDays;
const MAX = config.tenantAuditRetention.maxDropsPerTick;

async function main() {
  const pool = makeOwnerPool();
  const c = await pool.connect();
  try {
    const ready = (
      await c.query(
        `SELECT (SELECT relkind FROM pg_class WHERE oid = to_regclass('anvatrix.tenant_audit_log')) = 'p'
            AND to_regprocedure('anvatrix.tenant_audit_log_expired_partitions(int)') IS NOT NULL
            AND to_regprocedure('anvatrix.tenant_audit_log_drop_expired(int, int)') IS NOT NULL AS ok`
      )
    ).rows[0];
    if (!ready || ready.ok !== true) {
      console.error(
        'The partition conversion has not been applied to this database.\n' +
          'Nothing to do. See backend/db/pending/README.md.'
      );
      process.exitCode = 1;
      return;
    }

    // Always list first, from the same function the sweeper reports with, so the dry run and the
    // real run cannot disagree about what "expired" means.
    const { rows: expired } = await c.query(
      'SELECT part, range_end FROM anvatrix.tenant_audit_log_expired_partitions($1)',
      [KEEP]
    );

    console.log(`\n  Audit-log retention — keeping ${KEEP} days\n  ${'─'.repeat(62)}`);
    if (expired.length === 0) {
      console.log('  Nothing is outside the window. No partition to drop.\n');
      return;
    }
    for (const r of expired) {
      console.log(`   ${r.part.padEnd(40)} ends ${new Date(r.range_end).toISOString().slice(0, 10)}`);
    }
    console.log(`  ${'─'.repeat(62)}`);
    console.log(`  ${expired.length} partition(s) past the window; at most ${MAX} are dropped per run.`);

    if (!CONFIRM) {
      console.log('\n  DRY RUN — nothing was dropped. Re-run with --yes to drop them.\n');
      return;
    }

    // A dropped audit partition is unrecoverable, so the run says exactly what it did, by name.
    const { rows: dropped } = await c.query(
      'SELECT part, dropped_rows FROM anvatrix.tenant_audit_log_drop_expired($1, $2)',
      [KEEP, MAX]
    );
    console.log('');
    for (const d of dropped) {
      console.log(`   DROPPED ${d.part.padEnd(38)} ${Number(d.dropped_rows)} row(s)`);
    }
    const left = expired.length - dropped.length;
    console.log(`  ${'─'.repeat(62)}`);
    console.log(`  ${dropped.length} dropped${left > 0 ? `, ${left} left for the next run (per-run cap ${MAX})` : ''}.`);

    // The listing and the drop each compute their own now(), so at the instant the cutoff crosses
    // a month boundary the drop can take something the listing did not show. That is safe — it is
    // still entirely outside the window, and still oldest-first — but it should never be silent.
    const listed = new Set(expired.map((r) => r.part));
    const unlisted = dropped.map((d) => d.part).filter((p) => !listed.has(p));
    if (unlisted.length) {
      console.log(
        '  NOTE: ' + unlisted.join(', ') + ' crossed the cutoff between the listing and the drop.'
      );
    }
    console.log('');
  } finally {
    c.release();
    await pool.end();
  }
}

main().catch((e) => {
  console.error(`[audit:drop-expired] failed${e && e.code ? ` (${e.code})` : ''}: ${e.message}`);
  process.exitCode = 1;
});
