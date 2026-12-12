'use strict';
// Day 203 — READ-ONLY index audit #2: redundant-prefix indexes. An index whose full
// key list is a leading prefix of ANOTHER index on the same table is (usually) dead
// weight: the wider index serves every scan the narrower one can. REPORT-ONLY —
// D203 ships no DROP INDEX (docs/DAY203-PLAN.md): Neon dev suspend resets usage
// counters, and periodic paths (month-end payroll, quarterly min-wage) legitimately
// idle mid-cycle, so drop decisions need a PROD observation window + owner sign-off.
//
// Exclusions (each has a job the other index can't do): partial indexes, expression
// indexes, and UNIQUE narrower indexes (they enforce a constraint).
// Usage: cd backend && node db/audit-duplicate-indexes.js   (SELECT-only)
require('dotenv').config();
const { Pool } = require('pg');

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: /localhost|127\.0\.0\.1/.test(process.env.DATABASE_URL || '') ? false : { rejectUnauthorized: false },
  max: 1,
});

const SQL = `
SELECT a.indrelid::regclass::text AS tbl,
       ia.relname AS narrower,
       ib.relname AS wider,
       pg_size_pretty(pg_relation_size(a.indexrelid)) AS narrower_size,
       pg_get_indexdef(a.indexrelid) AS narrower_def
  FROM pg_index a
  JOIN pg_index b ON b.indrelid = a.indrelid AND a.indexrelid <> b.indexrelid
  JOIN pg_class ia ON ia.oid = a.indexrelid
  JOIN pg_class ib ON ib.oid = b.indexrelid
  JOIN pg_namespace n ON n.oid = ia.relnamespace AND n.nspname = 'anvatrix'
 WHERE a.indpred IS NULL AND b.indpred IS NULL
   AND a.indexprs IS NULL AND b.indexprs IS NULL
   AND a.indisvalid AND b.indisvalid
   AND NOT a.indisunique
   AND (a.indkey::text = b.indkey::text
        OR position(a.indkey::text || ' ' IN b.indkey::text || ' ') = 1)
 ORDER BY 1, 2`;

(async () => {
  if (!process.env.DATABASE_URL) {
    console.error('✖ DATABASE_URL is not set — run from backend/ (dotenv reads backend/.env).');
    process.exit(1);
  }
  const who = await pool.query('SELECT current_user AS u, current_database() AS d');
  console.log(`redundant-prefix index audit · db=${who.rows[0].d} · role=${who.rows[0].u} (read-only)`);

  const { rows } = await pool.query(SQL);
  if (!rows.length) {
    console.log('✔ no redundant-prefix index pairs found');
  } else {
    console.log(`${rows.length} DROP CANDIDATE(s) — report only, owner decides after a prod observation window:`);
    for (const r of rows) {
      console.log(`  ${r.tbl}: ${r.narrower} (${r.narrower_size}) ⊂ ${r.wider}`);
      console.log(`     ${r.narrower_def}`);
    }
  }
  await pool.end();
})().catch((e) => {
  console.error('✖ audit failed:', e.message);
  console.error('  (connection refused / auth error → check backend/.env DATABASE_URL)');
  process.exit(1);
});
