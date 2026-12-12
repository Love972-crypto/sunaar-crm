// ============================================================================
// One-time reset: wipe ALL test/transactional data, keeping ONLY the org setup.
// Deletes every row from every anvatrix table that has a tenant_id column EXCEPT
// the KEEP list below (setup/config/identity/HR). Global tables (no tenant_id —
// subscription_plans, industry_templates, messaging_rate_cards, etc.) and the
// tenants themselves are never touched.
//
//   node db/reset-to-setup-only.js            → DRY RUN (read-only preview)
//   node db/reset-to-setup-only.js --commit   → APPLY for real (IRREVERSIBLE)
//
// Run from the backend/ directory. Uses the OWNER role (BYPASSRLS).
// ============================================================================
const { makeOwnerPool } = require('../src/db');

const COMMIT = process.argv.includes('--commit');

// PROTECTED — never deleted (matches the "must keep" list: org setup + HR config).
const KEEP = new Set([
  'users',
  'tenant_subscriptions',
  'tenant_comms_config',
  'whatsapp_templates',
  'branches',
  'departments',
  'designations',
  'shifts',
  'pipelines',
  'pipeline_stages',
  'leave_types',
  'leave_balances',
  'leave_accrual_runs',
  'leave_requests',
  'employee_leave_assignments',
  'leave_assignment_monthly_credits',
  // Effective-dated salary/rate contracts are HR setup, not transactional run
  // output. payroll_run_adjustments deliberately remains deletable with runs.
  'employee_compensation_versions',
  'holidays',
  'notification_preferences',
  // Kept on request. NOTE: these hold only transient links, NOT the verified/password
  // STATE (that lives on the `users` row, which is also kept) — so deleting them would
  // NOT have forced anyone to re-verify. Harmless to keep either way.
  'password_reset_tokens',
  'email_verification_tokens',
  // GST / invoicing — real tax config + issued invoices, NOT test data. gst_settings
  // even holds the platform (seller) GST row, so it must never be wiped.
  'gst_settings',
  'billing_invoices',
  'invoice_line_items',
]);

async function main() {
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');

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

    const toDelete = [];
    const kept = [];
    for (const { table_name } of tbls.rows) {
      if (KEEP.has(table_name)) {
        const r = await client.query(`SELECT count(*)::int AS n FROM anvatrix."${table_name}"`);
        kept.push({ table: table_name, rows: r.rows[0].n, status: 'KEEP' });
      } else {
        // Only the tenants' OWN rows are deleted; platform/global rows (tenant_id IS NULL)
        // are always preserved.
        const r = await client.query(
          `SELECT count(*)::int AS n FROM anvatrix."${table_name}" WHERE tenant_id IS NOT NULL`
        );
        if (r.rows[0].n > 0) toDelete.push({ table: table_name, rows_to_delete: r.rows[0].n });
      }
    }
    toDelete.sort((a, b) => b.rows_to_delete - a.rows_to_delete);

    console.log('\n=== PROTECTED (never touched) ===');
    console.table(kept);
    console.log('\n=== Will be DELETED (all rows) ===');
    console.table(toDelete.length ? toDelete : [{ table: '(none)', rows_to_delete: 0 }]);
    const total = toDelete.reduce((s, r) => s + r.rows_to_delete, 0);
    console.log(`\nTOTAL rows to delete: ${total} across ${toDelete.length} tables.`);
    console.log('(Global tables without tenant_id, and the tenants themselves, are NOT touched.)');

    if (!COMMIT) {
      await client.query('ROLLBACK');
      console.log('\n🟡 DRY RUN — read-only, nothing changed. Re-run with --commit to apply.');
      return;
    }

    // Delete all rows from every non-KEEP tenant_id table. Fixpoint loop so FK
    // ordering between child tables resolves itself across passes.
    const keepArr = `ARRAY[${[...KEEP].map((t) => `'${t}'`).join(',')}]::text[]`;
    await client.query(`
      DO $$
      DECLARE
        keep_tables text[] := ${keepArr};
        t text; pass int := 0; deleted_total bigint; n bigint;
      BEGIN
        LOOP
          pass := pass + 1; deleted_total := 0;
          FOR t IN
            SELECT c.table_name FROM information_schema.columns c
              JOIN information_schema.tables tb
                ON tb.table_schema=c.table_schema AND tb.table_name=c.table_name AND tb.table_type='BASE TABLE'
             WHERE c.table_schema='anvatrix' AND c.column_name='tenant_id'
               AND c.table_name <> ALL(keep_tables)
          LOOP
            BEGIN
              EXECUTE format('DELETE FROM anvatrix.%I WHERE tenant_id IS NOT NULL', t);
              GET DIAGNOSTICS n = ROW_COUNT; deleted_total := deleted_total + n;
            EXCEPTION WHEN foreign_key_violation THEN NULL;
            END;
          END LOOP;
          EXIT WHEN deleted_total = 0;
          IF pass > 50 THEN RAISE EXCEPTION 'Could not resolve FK ordering after % passes', pass; END IF;
        END LOOP;
      END $$;
    `);

    // Verify the deleted tables are now empty.
    const after = [];
    for (const { table } of toDelete) {
      const r = await client.query(
        `SELECT count(*)::int AS n FROM anvatrix."${table}" WHERE tenant_id IS NOT NULL`
      );
      after.push({ table, rows_remaining: r.rows[0].n });
    }
    console.log('\n=== After reset (should all be 0) ===');
    console.table(after);

    await client.query('COMMIT');
    console.log('\n✅ COMMITTED — test data wiped, setup preserved.');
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
