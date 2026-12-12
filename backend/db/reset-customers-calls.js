// ============================================================================
// One-time reset: permanently delete ALL customers (leads) + call-log data from
// every remaining tenant, for a fresh start. Org setup is KEPT (users, branches,
// departments, designations, shifts, pipelines/stages config, subscriptions,
// attendance, leave, whatsapp templates, etc.).
//
//   node db/reset-customers-calls.js            → DRY RUN (read-only preview)
//   node db/reset-customers-calls.js --commit   → APPLY for real (IRREVERSIBLE)
//
// Run from the backend/ directory. Uses the OWNER role (BYPASSRLS).
//
// DELETED directly (in this FK-safe order):
//   call_notes, call_recordings, call_logs,
//   customer_communications, customer_stage_transitions, customer_sources, customers
// ALSO removed via FK cascade when customers go:
//   tasks tied to a customer, wa_broadcast_recipients
// KEPT: everything else (users, branches, pipelines config, attendance, leave, ...).
// ============================================================================
const { makeOwnerPool } = require('../src/db');

const COMMIT = process.argv.includes('--commit');

// Delete order matters (children before parents); customers last so its cascades fire.
const TABLES = [
  'call_notes',
  'call_recordings',
  'call_logs',
  'customer_communications',
  'customer_stage_transitions',
  'customer_sources',
  'customers',
];

async function main() {
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');

    // Read-only preview of what each table holds now.
    const direct = [];
    for (const tbl of TABLES) {
      const r = await client.query(`SELECT count(*)::int AS n FROM anvatrix."${tbl}"`);
      direct.push({ table: tbl, rows: r.rows[0].n });
    }
    console.log('\n=== Deleted directly ===');
    console.table(direct);

    // Informational: rows that also disappear via cascade when customers are deleted.
    const cascade = [];
    const tasksTied = await client.query(
      'SELECT count(*)::int AS n FROM anvatrix.tasks WHERE customer_id IS NOT NULL'
    );
    cascade.push({ table: 'tasks (customer-tied)', rows: tasksTied.rows[0].n });
    try {
      const recips = await client.query('SELECT count(*)::int AS n FROM anvatrix.wa_broadcast_recipients');
      cascade.push({ table: 'wa_broadcast_recipients', rows: recips.rows[0].n });
    } catch { /* table may not exist on this DB */ }
    console.log('\n=== Also removed via cascade (when customers go) ===');
    console.table(cascade);

    const total = direct.reduce((s, r) => s + r.rows, 0);
    console.log(`\nTOTAL rows deleted directly: ${total}`);

    if (!COMMIT) {
      await client.query('ROLLBACK');
      console.log('\n🟡 DRY RUN — read-only, nothing changed. Re-run with --commit to apply.');
      return;
    }

    for (const tbl of TABLES) {
      const r = await client.query(`DELETE FROM anvatrix."${tbl}"`);
      console.log(`  deleted ${r.rowCount} from ${tbl}`);
    }

    // Confirm the customer + call tables are now empty.
    const after = [];
    for (const tbl of ['customers', 'call_logs', 'call_recordings']) {
      const r = await client.query(`SELECT count(*)::int AS n FROM anvatrix."${tbl}"`);
      after.push({ table: tbl, rows_remaining: r.rows[0].n });
    }
    console.log('\n=== After reset ===');
    console.table(after);

    await client.query('COMMIT');
    console.log('\n✅ COMMITTED — customers + call data wiped permanently.');
  } catch (e) {
    try { await client.query('ROLLBACK'); } catch {}
    console.error('\n❌ ERROR (rolled back, nothing changed):', e.message);
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
