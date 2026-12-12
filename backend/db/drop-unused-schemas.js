// Drops the Neon-managed schemas we do NOT use (Neon Auth + Data API leftovers):
// auth, neon_auth, pgrst. NEVER touches anvatrix (ours) or public (PG default).
//
//   node db/drop-unused-schemas.js            # dry run — read-only, prints plan
//   node db/drop-unused-schemas.js --confirm  # actually drops (transactional)
//
// Safe by construction: a hard guard refuses to proceed if the drop list ever
// overlaps with anvatrix/public/system schemas. The real drop only runs with
// --confirm, inside one transaction, so a failure on any schema rolls back all.
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');

const DROP_LIST = ['auth', 'neon_auth', 'pgrst'];
const NEVER_DROP = ['anvatrix', 'public', 'pg_catalog', 'information_schema'];

async function main() {
  const confirm = process.argv.includes('--confirm');

  // Guard: never allow a protected schema into the drop list.
  const illegal = DROP_LIST.filter((s) => NEVER_DROP.includes(s));
  if (illegal.length) {
    logger.error({ illegal }, '[drop] refusing — protected schema in drop list');
    process.exitCode = 1;
    return;
  }

  // DROP SCHEMA is DDL — requires owner privileges; open the owner pool on demand.
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    const meta = await client.query(`SELECT current_database() AS db, current_user AS usr`);
    logger.info({ db: meta.rows[0].db, user: meta.rows[0].usr, mode: confirm ? 'CONFIRM' : 'dry-run' }, '[drop] connected');

    // Show each target's owner + object count so the decision is informed.
    for (const schema of DROP_LIST) {
      const info = await client.query(
        `SELECT n.nspname,
                pg_get_userbyid(n.nspowner) AS owner,
                (SELECT count(*) FROM pg_class c WHERE c.relnamespace=n.oid AND c.relkind='r') AS tables,
                (SELECT count(*) FROM pg_proc p WHERE p.pronamespace=n.oid) AS routines
           FROM pg_namespace n WHERE n.nspname=$1`,
        [schema]
      );
      if (info.rows.length === 0) {
        logger.info({ schema }, '[drop] not present — will skip');
      } else {
        logger.info({ ...info.rows[0] }, `[drop] target "${schema}"`);
      }
    }

    if (!confirm) {
      logger.info({ would_drop: DROP_LIST }, '[drop] DRY RUN — nothing dropped. Re-run with --confirm to apply.');
      return;
    }

    await client.query('BEGIN');
    for (const schema of DROP_LIST) {
      await client.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`);
      logger.info({ schema }, '[drop] dropped');
    }
    await client.query('COMMIT');
    logger.info({ dropped: DROP_LIST }, '[drop] done — committed');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[drop] failed — rolled back, nothing changed');
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
