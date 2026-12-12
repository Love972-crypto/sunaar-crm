'use strict';
// Day 203 — READ-ONLY index audit #1: foreign-key columns without a covering index.
// Why it matters here: §12.1#9 tenant deletion + the erasure sweeper's customer
// hard-deletes rely on ON DELETE CASCADE/SET NULL chains — every parent DELETE makes
// Postgres probe each child table by the FK column, and a child without an index on
// that column degrades each probe to a seq scan (per row deleted, per child table).
//
// Catalog-driven (pg_constraint × pg_index), so it never goes stale as tables grow.
// Output: one line per uncovered FK, ordered by child-table size (worst first).
// Usage: cd backend && node db/audit-fk-indexes.js   (owner or dev — SELECT-only)
require('dotenv').config();
const { Pool } = require('pg');

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: /localhost|127\.0\.0\.1/.test(process.env.DATABASE_URL || '') ? false : { rejectUnauthorized: false },
  max: 1,
});

const SQL = `
WITH fk AS (
  SELECT c.conname,
         c.conrelid::regclass::text  AS child_table,
         c.confrelid::regclass::text AS parent_table,
         c.confdeltype,
         (SELECT array_agg(a.attname::text ORDER BY k.ord)
            FROM unnest(c.conkey) WITH ORDINALITY AS k(attnum, ord)
            JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.attnum
         ) AS cols
    FROM pg_constraint c
    JOIN pg_namespace n ON n.oid = c.connamespace
   WHERE c.contype = 'f' AND n.nspname = 'anvatrix'
),
covered AS (
  SELECT f.conname
    FROM fk f
   WHERE EXISTS (
     SELECT 1 FROM pg_index i
      WHERE i.indrelid = f.child_table::regclass
        -- A PARTIAL index cannot serve an FK-enforcement probe (the probe carries no
        -- predicate), and an INVALID index (failed/aborted build) serves nothing.
        AND i.indpred IS NULL
        AND i.indisvalid
        -- the FK columns must be a LEADING prefix (any order within the prefix) of the
        -- index key columns: compare as SETS over the first N index columns, since
        -- (tenant_id, user_id) serves a FK on (user_id, tenant_id) equally.
        AND (SELECT array_agg(a2.attname::text ORDER BY a2.attname)
               FROM unnest(i.indkey) WITH ORDINALITY AS k(attnum, ord)
               JOIN pg_attribute a2 ON a2.attrelid = i.indrelid AND a2.attnum = k.attnum
              WHERE k.ord <= array_length(f.cols, 1)
            ) = (SELECT array_agg(x ORDER BY x) FROM unnest(f.cols) AS x)
   )
)
SELECT f.child_table, f.cols, f.parent_table,
       -- confdeltype is "char" — cast BEFORE comparing, else the CASE arms never match
       CASE f.confdeltype::text WHEN 'c' THEN 'CASCADE' WHEN 'n' THEN 'SET NULL'
                                WHEN 'r' THEN 'RESTRICT' WHEN 'a' THEN 'NO ACTION'
                                ELSE f.confdeltype::text END AS on_delete,
       pg_size_pretty(pg_total_relation_size(f.child_table::regclass)) AS child_size,
       pg_total_relation_size(f.child_table::regclass) AS bytes
  FROM fk f
 WHERE f.conname NOT IN (SELECT conname FROM covered)
 ORDER BY bytes DESC, f.child_table`;

(async () => {
  // Preflight — say WHERE we're looking before saying what we found.
  if (!process.env.DATABASE_URL) {
    console.error('✖ DATABASE_URL is not set — run from backend/ (dotenv reads backend/.env).');
    process.exit(1);
  }
  const who = await pool.query('SELECT current_user AS u, current_database() AS d');
  console.log(`FK-coverage audit · db=${who.rows[0].d} · role=${who.rows[0].u} (read-only)`);

  const { rows } = await pool.query(SQL);
  if (!rows.length) {
    console.log('✔ every anvatrix FK has a leading-prefix covering (non-partial, valid) index');
  } else {
    console.log(`✖ ${rows.length} FK column set(s) WITHOUT a covering index (worst-first):`);
    console.log('  NOTE: FK-enforcement probes carry NO tenant qual — a tenant_id-leading index');
    console.log('  does not cover these. A fix index must LEAD with the FK column.');
    for (const r of rows) {
      console.log(
        `  ${r.child_table}(${r.cols.join(',')}) → ${r.parent_table}  [ON DELETE ${r.on_delete}]  child=${r.child_size}`
      );
    }
  }
  await pool.end();
})().catch((e) => {
  console.error('✖ audit failed:', e.message);
  console.error('  (connection refused / auth error → check backend/.env DATABASE_URL)');
  process.exit(1);
});
