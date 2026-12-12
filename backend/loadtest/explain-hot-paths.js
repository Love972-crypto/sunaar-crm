'use strict';
// Day 203 — THE one documented EXPLAIN path (docs/DAY203-PLAN.md · QUERY-PERF-D203.md).
// Runs EXPLAIN (ANALYZE, BUFFERS) over the named hot queries UNDER THE REAL APP ROLE
// with RLS quals in the plan, inside BEGIN/ROLLBACK so nothing persists.
//
// GUARDRAILS (each is a verified failure mode of ad-hoc psql EXPLAINs):
//   • HARD-EXITS unless current_user = 'anvatrix_app' — an owner-role EXPLAIN
//     (neondb_owner, BYPASSRLS) produces plans WITHOUT the tenant_iso quals and is
//     evidence of nothing.
//   • Sets app.tenant_id per query (SET LOCAL via set_config) — without it every
//     RLS-read RAISEs 'app.tenant_id not set'.
//   • MEANT FOR A DISPOSABLE NEON BRANCH seeded via loadtest/seed-tenants.js +
//     ANALYZE — the tiny live dev DB seq-scans everything regardless of indexes,
//     so its plans cannot justify (or condemn) an index. NEVER run against prod.
//
// Usage (owner, per the DAY203-PLAN runbook):
//   1. point backend/.env at the disposable branch (backup first!)
//   2. node loadtest/seed-tenants.js && psql: ANALYZE;
//   3. TENANT_ID=<a seeded tenant uuid> node loadtest/explain-hot-paths.js
require('dotenv').config();
const { pool } = require('../src/db'); // the RLS-scoped anvatrix_app pool

const TENANT_ID = process.env.TENANT_ID || null;

// The audited hot list (code-derived — QUERY-PERF-D203.md maps each to a customer screen).
const HOT = [
  {
    name: 'customers list + 4-way ILIKE search (Leads screen)',
    sql: `SELECT c.id FROM anvatrix.customers c
           WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
             AND (c.name ILIKE $2 OR c.phone_e164 ILIKE $2
                  OR c.email_normalized ILIKE $2 OR c.email ILIKE $2)
           ORDER BY c.created_at DESC LIMIT 30`,
    params: (t) => [t, '%98%'],
  },
  {
    name: 'dashboard stage distribution (Home screen)',
    sql: `SELECT lifecycle_stage, count(*)::int FROM anvatrix.customers
           WHERE tenant_id = $1 AND deleted_at IS NULL GROUP BY lifecycle_stage`,
    params: (t) => [t],
  },
  {
    name: 'attendance register day scan (Attendance screen)',
    sql: `SELECT id FROM anvatrix.attendance_records
           WHERE tenant_id = $1 AND attendance_date = current_date`,
    params: (t) => [t],
  },
  {
    name: 'tasks due today (Tasks screen)',
    sql: `SELECT id FROM anvatrix.tasks
           WHERE tenant_id = $1 AND status IN ('pending','in_progress')
             AND due_at >= date_trunc('day', now()) AND due_at < date_trunc('day', now()) + interval '1 day'`,
    params: (t) => [t],
  },
];

(async () => {
  const client = await pool.connect();
  try {
    const who = (await client.query('SELECT current_user AS u, current_database() AS d')).rows[0];
    if (who.u !== 'anvatrix_app') {
      console.error(`✖ connected as '${who.u}' — EXPLAIN evidence MUST come from the RLS role 'anvatrix_app'.`);
      console.error('  (an owner/BYPASSRLS plan has no tenant_iso quals and proves nothing).');
      console.error('  Fix backend/.env ANVATRIX_APP_DB_USER/PASSWORD and re-run.');
      process.exit(1);
    }
    console.log(`EXPLAIN harness · db=${who.d} · role=${who.u}`);
    if (!TENANT_ID) {
      console.error('✖ TENANT_ID env is required (a seeded tenant uuid from loadtest/seed-tenants.js).');
      process.exit(1);
    }

    for (const h of HOT) {
      console.log(`\n━━ ${h.name} ━━`);
      await client.query('BEGIN');
      try {
        await client.query("SELECT set_config('app.tenant_id', $1, true)", [TENANT_ID]);
        const { rows } = await client.query(
          `EXPLAIN (ANALYZE, BUFFERS) ${h.sql}`,
          h.params(TENANT_ID)
        );
        for (const r of rows) console.log('  ' + r['QUERY PLAN']);
      } catch (e) {
        console.log('  ✖ ' + e.message);
      } finally {
        await client.query('ROLLBACK'); // nothing persists, ever
      }
    }
    console.log('\nPaste each plan into docs/QUERY-PERF-D203.md — the ruling cell names what to look for.');
  } finally {
    client.release();
    await pool.end();
  }
})().catch((e) => { console.error('✖ harness failed:', e.message); process.exit(1); });
