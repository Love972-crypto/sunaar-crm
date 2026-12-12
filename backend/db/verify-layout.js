// Read-only inspection of the live database — connects, prints what exists, and
// changes NOTHING. Safe to run anytime to confirm connectivity + schema state.
//
//   npm run verify
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');

async function main() {
  // Diagnostic connects as the owner role (neondb_owner) so it reports the TRUE
  // layout regardless of RLS/grants — never the RLS-enforced app role.
  const pool = makeOwnerPool();
  try {
    const meta = await pool.query(`SELECT current_database() AS db, current_user AS usr`);
    const schema = await pool.query(
      `SELECT EXISTS (SELECT 1 FROM information_schema.schemata WHERE schema_name = 'anvatrix') AS ok`
    );
    const tables = await pool.query(
      `SELECT table_name FROM information_schema.tables
        WHERE table_schema = 'anvatrix' ORDER BY table_name`
    );
    const enums = await pool.query(
      `SELECT t.typname FROM pg_type t
         JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'anvatrix' AND t.typtype = 'e' ORDER BY t.typname`
    );
    const rls = await pool.query(
      `SELECT c.relname FROM pg_class c
         JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'anvatrix' AND c.relkind = 'r' AND c.relrowsecurity
        ORDER BY c.relname`
    );

    logger.info({ db: meta.rows[0].db, user: meta.rows[0].usr }, '[verify] connection OK');
    logger.info({ anvatrix_schema: schema.rows[0].ok }, '[verify] schema present');
    logger.info(
      { count: tables.rows.length, tables: tables.rows.map((r) => r.table_name) },
      '[verify] tables'
    );
    logger.info({ count: enums.rows.length, enums: enums.rows.map((r) => r.typname) }, '[verify] enums');
    logger.info({ rls_enabled: rls.rows.map((r) => r.relname) }, '[verify] RLS-enabled tables');
  } catch (e) {
    logger.error({ err: e.message }, '[verify] failed');
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}

main();
