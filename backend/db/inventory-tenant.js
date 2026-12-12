// ============================================================================
// READ-ONLY inventory: for ONE tenant, count how many rows it has in EVERY
// anvatrix table that has a tenant_id column. Shows only tables with data (>0),
// biggest first — so you can see exactly where this tenant's data lives.
// Nothing is ever modified.
//
//   node db/inventory-tenant.js              → defaults to slug 'anvatrix'
//   node db/inventory-tenant.js stj-jewels-limited
//   node db/inventory-tenant.js <tenant-uuid>
//
// Run from the backend/ directory.
// ============================================================================
const { makeOwnerPool } = require('../src/db');

const arg = process.argv[2] || 'anvatrix';
const UUID_RE = /^[0-9a-f-]{36}$/i;

async function main() {
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    const t = await client.query(
      UUID_RE.test(arg)
        ? 'SELECT id, slug, name FROM anvatrix.tenants WHERE id = $1'
        : 'SELECT id, slug, name FROM anvatrix.tenants WHERE slug = $1',
      [arg]
    );
    if (!t.rows.length) {
      console.error(`No tenant found for "${arg}". Known tenants:`);
      const all = await client.query('SELECT slug, name FROM anvatrix.tenants ORDER BY slug');
      console.table(all.rows);
      process.exitCode = 1;
      return;
    }
    const { id: tid, slug, name } = t.rows[0];
    console.log(`\nTenant: ${name}  (slug=${slug}, id=${tid})`);

    const tbls = await client.query(`
      SELECT c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables tb
          ON tb.table_schema = c.table_schema
         AND tb.table_name   = c.table_name
         AND tb.table_type   = 'BASE TABLE'
       WHERE c.table_schema = 'anvatrix'
         AND c.column_name  = 'tenant_id'
       ORDER BY c.table_name`);

    const withData = [];
    const empty = [];
    for (const { table_name } of tbls.rows) {
      const r = await client.query(
        `SELECT count(*)::int AS n FROM anvatrix."${table_name}" WHERE tenant_id = $1`,
        [tid]
      );
      if (r.rows[0].n > 0) withData.push({ table: table_name, rows: r.rows[0].n });
      else empty.push(table_name);
    }
    withData.sort((a, b) => b.rows - a.rows);

    console.log(`\n=== Tables holding "${slug}" data (count > 0) ===`);
    console.table(withData);
    console.log(`\n${withData.length} table(s) have data; ${empty.length} tenant-scoped table(s) are empty for this tenant.`);
    console.log(`Empty: ${empty.join(', ') || '(none)'}`);
  } catch (e) {
    console.error('ERROR:', e.message);
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
