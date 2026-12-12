// Read-only audit of every non-system schema in the database. Connects, prints
// what each schema contains (tables/views/functions/sequences + table names +
// total size), and changes NOTHING. Use it to decide which schemas are safe to
// drop before running any DROP SCHEMA by hand.
//
//   node db/inspect-schemas.js
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');

const SYSTEM = ['pg_catalog', 'information_schema'];

async function main() {
  // Audits ALL schemas (incl. non-anvatrix) to inform DROP decisions — runs as the
  // owner role (neondb_owner) so it can see every schema's objects, not just ours.
  const pool = makeOwnerPool();
  try {
    const meta = await pool.query(`SELECT current_database() AS db, current_user AS usr`);
    logger.info({ db: meta.rows[0].db, user: meta.rows[0].usr }, '[inspect] connected');

    const schemas = await pool.query(
      `SELECT nspname AS schema
         FROM pg_namespace
        WHERE nspname NOT IN ('pg_catalog','information_schema')
          AND nspname NOT LIKE 'pg_toast%'
          AND nspname NOT LIKE 'pg_temp%'
          AND nspname NOT LIKE 'pg_toast_temp%'
        ORDER BY nspname`
    );

    for (const { schema } of schemas.rows) {
      const counts = await pool.query(
        `SELECT
           (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
              WHERE n.nspname=$1 AND c.relkind='r')           AS tables,
           (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
              WHERE n.nspname=$1 AND c.relkind IN ('v','m'))  AS views,
           (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
              WHERE n.nspname=$1 AND c.relkind='S')           AS sequences,
           (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
              WHERE n.nspname=$1)                             AS routines,
           (SELECT count(*) FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace
              WHERE n.nspname=$1 AND t.typtype='e')           AS enums`,
        [schema]
      );

      const tables = await pool.query(
        `SELECT c.relname,
                COALESCE(pg_total_relation_size(c.oid), 0) AS bytes,
                COALESCE((SELECT reltuples::bigint FROM pg_class WHERE oid=c.oid), 0) AS est_rows
           FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
          WHERE n.nspname=$1 AND c.relkind='r'
          ORDER BY c.relname`,
        [schema]
      );

      logger.info(
        {
          schema,
          ...counts.rows[0],
          table_names: tables.rows.map((r) => r.relname),
        },
        `[inspect] schema "${schema}"`
      );
    }
  } catch (e) {
    logger.error({ err: e.message }, '[inspect] failed');
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}

main();
