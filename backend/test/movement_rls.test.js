// ============================================================================
// GPStacking Phase 0 — movement tables RLS isolation (cross-tenant) + a source guard.
// ============================================================================
// TWO layers, because GPS traces are highly sensitive PII and a missing rls.sql entry is a SILENT leak:
//
//   1) SOURCE GUARD (no DB, NEVER skips) — asserts every movement table name appears in db/rls.sql's
//      FOREACH array. This fails LOUDLY regardless of which DB role the tests run as, so it catches the
//      "added a table but forgot rls.sql" mistake even on a DB connected as the owner (where the live
//      RLS check below self-skips). This is the guard the review demanded against a false-green.
//
//   2) LIVE ISOLATION (mirrors attendance_rls.test.js) — SELF-SKIPS until the app connects as
//      `anvatrix_app` AND the tables are migrated; then it proves the tenant_iso policy FILTERS reads
//      and the WITH CHECK REJECTS a cross-tenant INSERT (42501). Seeds via adminPool, asserts via pool.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { pool, adminPool } = require('../src/db');

// The SEVEN tenant-scoped movement tables. Keep in sync with migrate-movement.sql + db/rls.sql.
const MOVEMENT_TABLES = [
  'movement_requests', 'movement_sessions', 'movement_points', 'movement_stops',
  'movement_activity_log', 'movement_access_log', 'movement_settings',
];

// ── Layer 1: source guard (role-independent, never skips) ───────────────────────────────────
describe('GPStacking — db/rls.sql lists every movement table (silent-leak guard)', () => {
  const rlsSql = fs.readFileSync(path.join(__dirname, '..', 'db', 'rls.sql'), 'utf8');
  for (const t of MOVEMENT_TABLES) {
    it(`rls.sql FOREACH includes '${t}'`, () => {
      assert.ok(
        rlsSql.includes(`'${t}'`),
        `'${t}' is missing from the db/rls.sql FOREACH array → a SILENT cross-tenant GPS-PII leak. Append it.`
      );
    });
  }
});

// ── Layer 2: live RLS isolation (self-skips off anvatrix_app / pre-migration) ────────────────
const PREFIX = 'zzmvtest-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tA: null, tB: null, uA: null, brA: null, reqB: null };
let ready = false;
let skipReason = 'movement setup not ready';

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // FK order: children (points/stops/logs) → sessions → requests/settings → users → branches → tenants.
  for (const tbl of [
    'movement_points', 'movement_stops', 'movement_activity_log', 'movement_access_log',
    'movement_sessions', 'movement_requests', 'movement_settings', 'users', 'branches',
  ]) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

// Raw seed (controlled slug so sweep() matches) — adminPool bypasses RLS.
async function mkTenant(sfx, mobile) {
  const slug = `${PREFIX}${RUN}-${sfx}`;
  const t = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, `ZZMV ${sfx}`, `${slug}@zzmv.invalid`]
  )).rows[0].id;
  const br = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [t, `ZZMV ${sfx} HQ`, `ZZMV${sfx.toUpperCase()}`]
  )).rows[0].id;
  const u = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,'user',$3,$4,$5,$6,TRUE) RETURNING id`,
    [t, br, `ZZMV ${sfx}`, mobile, `${slug}-u@zzmv.invalid`, FAKE_HASH]
  )).rows[0].id;
  const req = (await adminPool.query(
    `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose)
     VALUES ($1,$2,$3,$4) RETURNING id`,
    [t, u, br, 'client visit']
  )).rows[0].id;
  return { t, br, u, req };
}

// Run fn under a tenant RLS context as anvatrix_app (mirrors tenantContext.js exactly).
async function asTenant(tenantId, fn) {
  const c = await pool.connect();
  try {
    await c.query('BEGIN');
    await c.query('SET LOCAL search_path = anvatrix, public');
    await c.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    return await fn(c);
  } finally {
    await c.query('ROLLBACK').catch(() => {});
    c.release();
  }
}

before(async () => {
  const who = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (who !== 'anvatrix_app') { skipReason = `pool is "${who}", not anvatrix_app — RLS policies are inert`; return; }
  const exists = (await adminPool.query(
    "SELECT to_regclass('anvatrix.movement_requests') IS NOT NULL AS e"
  )).rows[0].e;
  if (!exists) { skipReason = 'movement tables not migrated yet — run `npm run migrate:rls`'; return; }
  await sweep();
  const a = await mkTenant('a', '9180000001');
  const b = await mkTenant('b', '9180000002');
  ids.tA = a.t; ids.uA = a.u; ids.brA = a.br;
  ids.tB = b.t; ids.reqB = b.req;
  ready = true;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('GPStacking Phase 0 — movement_requests RLS isolation', () => {
  it('tenant-A context SELECT sees ONLY tenant-A rows', async (t) => {
    if (!ready) return t.skip(skipReason);
    const { rows } = await asTenant(ids.tA, (c) =>
      c.query('SELECT id, tenant_id FROM anvatrix.movement_requests'));
    assert.ok(rows.length >= 1, 'sees its own row');
    assert.ok(rows.every((r) => r.tenant_id === ids.tA), 'every visible row is tenant A');
    assert.ok(!rows.some((r) => String(r.id) === String(ids.reqB)), 'tenant-B row is NOT visible');
  });

  it('a cross-tenant INSERT is rejected by WITH CHECK (42501)', async (t) => {
    if (!ready) return t.skip(skipReason);
    await assert.rejects(
      asTenant(ids.tA, (c) =>
        c.query(
          `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose)
           VALUES ($1,$2,$3,$4)`,
          [ids.tB, ids.uA, ids.brA, 'cross-tenant leak attempt'] // tenant_id=B while the context is A
        )
      ),
      (err) => err.code === '42501'
    );
  });
});
