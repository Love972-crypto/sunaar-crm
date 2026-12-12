// ============================================================================
// One-time purge: keep ONLY the two tenants below; permanently delete every
// other tenant's data from every anvatrix table that has a tenant_id column.
// Tables are NOT dropped — only their rows. Global/config tables (no tenant_id)
// are left untouched. Runs as the OWNER role (BYPASSRLS) so it can cross tenants.
//
//   node db/run-purge.js            → DRY RUN (read-only preview, nothing changes)
//   node db/run-purge.js --commit   → APPLY for real (IRREVERSIBLE)
//
// Run from the backend/ directory (so dotenv finds backend/.env).
// ============================================================================
const { makeOwnerPool } = require('../src/db');

const KEEP = [
  'b32a675f-847c-406a-a855-e5f8f5e6a241',
  'de5cec38-4e4a-4c62-8664-d6d86f596752',
];
const COMMIT = process.argv.includes('--commit');

async function main() {
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');

    // Guard: BOTH keep-tenants must exist, else a typo would wipe everything.
    const present = await client.query(
      'SELECT count(*)::int AS n FROM anvatrix.tenants WHERE id = ANY($1::uuid[])',
      [KEEP]
    );
    if (present.rows[0].n !== KEEP.length) {
      throw new Error(
        `ABORT: only ${present.rows[0].n}/${KEEP.length} keep-tenants found in anvatrix.tenants — check the UUIDs`
      );
    }

    // Per-tenant snapshot (keep=true are the two you keep).
    const perTenant = await client.query(
      `SELECT t.slug, t.name,
              (t.id = ANY($1::uuid[])) AS keep,
              (SELECT count(*)::int FROM anvatrix.users     u WHERE u.tenant_id = t.id) AS users,
              (SELECT count(*)::int FROM anvatrix.customers c WHERE c.tenant_id = t.id) AS customers,
              (SELECT count(*)::int FROM anvatrix.call_logs l WHERE l.tenant_id = t.id) AS call_logs
         FROM anvatrix.tenants t
        ORDER BY keep DESC, t.slug`,
      [KEEP]
    );
    console.log('\n=== Tenants (keep=true → preserved) ===');
    console.table(perTenant.rows);

    // Read-only preview: rows that WOULD be deleted, per table.
    const tbls = await client.query(
      `SELECT c.table_name
         FROM information_schema.columns c
         JOIN information_schema.tables tb
           ON tb.table_schema = c.table_schema
          AND tb.table_name   = c.table_name
          AND tb.table_type   = 'BASE TABLE'
        WHERE c.table_schema = 'anvatrix'
          AND c.column_name  = 'tenant_id'
        ORDER BY c.table_name`
    );
    const delReport = [];
    let total = 0;
    for (const { table_name } of tbls.rows) {
      const r = await client.query(
        `SELECT count(*)::int AS n FROM anvatrix."${table_name}"
          WHERE tenant_id IS NOT NULL AND tenant_id <> ALL($1::uuid[])`,
        [KEEP]
      );
      if (r.rows[0].n > 0) {
        delReport.push({ table: table_name, rows_to_delete: r.rows[0].n });
        total += r.rows[0].n;
      }
    }
    console.log('\n=== Rows to delete per table (non-keep tenants) ===');
    console.table(delReport.length ? delReport : [{ table: '(none)', rows_to_delete: 0 }]);
    const tenantsToDrop = perTenant.rows.filter((r) => !r.keep).length;
    console.log(
      `\nTOTAL: ${total} rows across ${delReport.length} tables; ${tenantsToDrop} tenant(s) to remove.`
    );

    if (!COMMIT) {
      await client.query('ROLLBACK');
      console.log('\n🟡 DRY RUN — read-only, nothing changed. Re-run with --commit to apply.');
      return;
    }

    // ── APPLY ── dynamic per-tenant_id delete, fixpoint loop (FK-ordering safe),
    // then remove the other tenants themselves.
    await client.query(`
      DO $$
      DECLARE
        keep uuid[] := ARRAY[${KEEP.map((k) => `'${k}'`).join(',')}]::uuid[];
        t text; pass int := 0; deleted_total bigint; n bigint;
      BEGIN
        LOOP
          pass := pass + 1; deleted_total := 0;
          FOR t IN
            SELECT c.table_name FROM information_schema.columns c
              JOIN information_schema.tables tb
                ON tb.table_schema=c.table_schema AND tb.table_name=c.table_name AND tb.table_type='BASE TABLE'
             WHERE c.table_schema='anvatrix' AND c.column_name='tenant_id'
          LOOP
            BEGIN
              EXECUTE format('DELETE FROM anvatrix.%I WHERE tenant_id IS NOT NULL AND tenant_id <> ALL($1)', t) USING keep;
              GET DIAGNOSTICS n = ROW_COUNT; deleted_total := deleted_total + n;
            EXCEPTION WHEN foreign_key_violation THEN NULL;
            END;
          END LOOP;
          EXIT WHEN deleted_total = 0;
          IF pass > 50 THEN RAISE EXCEPTION 'Could not resolve FK ordering after % passes', pass; END IF;
        END LOOP;
        DELETE FROM anvatrix.tenants WHERE id <> ALL(keep);
      END $$;
    `);

    const after = await client.query('SELECT slug, name FROM anvatrix.tenants ORDER BY slug');
    console.log('\n=== Tenants remaining AFTER purge ===');
    console.table(after.rows);

    await client.query('COMMIT');
    console.log('\n✅ COMMITTED — purge applied permanently.');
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
