// ============================================================================
// READ-ONLY: total row count of EVERY table in the anvatrix schema, biggest
// first. Nothing is ever modified. Run from the backend/ directory.
//
//   node db/inventory-all.js
// ============================================================================
const { makeOwnerPool } = require('../src/db');

async function main() {
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    const tbls = await client.query(`
      SELECT table_name
        FROM information_schema.tables
       WHERE table_schema = 'anvatrix' AND table_type = 'BASE TABLE'
       ORDER BY table_name`);

    const rows = [];
    for (const { table_name } of tbls.rows) {
      const r = await client.query(`SELECT count(*)::int AS n FROM anvatrix."${table_name}"`);
      rows.push({ table: table_name, rows: r.rows[0].n });
    }
    rows.sort((a, b) => b.rows - a.rows);

    console.log('\n=== Every table in anvatrix (total rows, biggest first) ===');
    console.table(rows);
    const total = rows.reduce((s, r) => s + r.rows, 0);
    const nonEmpty = rows.filter((r) => r.rows > 0).length;
    console.log(`\n${rows.length} tables total · ${nonEmpty} have data · ${total} rows overall.`);
  } catch (e) {
    console.error('ERROR:', e.message);
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
