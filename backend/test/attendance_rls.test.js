// ============================================================================
// Day 51 — attendance_records RLS isolation (cross-tenant).
// SELF-SKIPS until the owner runs `npm run migrate:rls` (the table doesn't exist before that),
// so the suite stays green pre-migration. After migration it proves the tenant_iso policy
// FILTERS reads AND the WITH CHECK REJECTS a cross-tenant INSERT (42501) — the exact
// silent-leak shape the rls.sql loop entry prevents. Connects as `pool` (anvatrix_app — the
// only role the policies apply to); seeds via `adminPool` (anvatrix_platform_app). Prefix zz17test-.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool } = require('../src/db');

const PREFIX = 'zz17test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tA: null, tB: null, uA: null, brA: null, recB: null };
let ready = false;
let skipReason = 'attendance setup not ready';

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const tbl of ['attendance_records', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

// Raw seed (controlled slug so sweep() matches) — adminPool bypasses RLS.
async function mkTenant(sfx, name, mobile) {
  const slug = `${PREFIX}${RUN}-${sfx}`;
  const t = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zz17.invalid`]
  )).rows[0].id;
  const br = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [t, `ZZ17 ${sfx} HQ`, `ZZ17${sfx.toUpperCase()}`]
  )).rows[0].id;
  const u = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,'super_admin',$3,$4,$5,$6,TRUE) RETURNING id`,
    [t, br, `ZZ17 ${sfx}`, mobile, `${slug}-u@zz17.invalid`, FAKE_HASH]
  )).rows[0].id;
  const rec = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date)
     VALUES ($1,$2,$3,'2026-06-07') RETURNING id`,
    [t, u, br]
  )).rows[0].id;
  return { t, br, u, rec };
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
    "SELECT to_regclass('anvatrix.attendance_records') IS NOT NULL AS e"
  )).rows[0].e;
  if (!exists) { skipReason = 'attendance_records not migrated yet — run `npm run migrate:rls`'; return; }
  await sweep();
  const a = await mkTenant('a', 'ZZ17 A', '9170000001');
  const b = await mkTenant('b', 'ZZ17 B', '9170000002');
  ids.tA = a.t; ids.uA = a.u; ids.brA = a.br;
  ids.tB = b.t; ids.recB = b.rec;
  ready = true;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('Day51 — attendance_records RLS isolation', () => {
  it('tenant-A context SELECT sees ONLY tenant-A rows', async (t) => {
    if (!ready) return t.skip(skipReason);
    const { rows } = await asTenant(ids.tA, (c) =>
      c.query('SELECT id, tenant_id FROM anvatrix.attendance_records'));
    assert.ok(rows.length >= 1, 'sees its own row');
    assert.ok(rows.every((r) => r.tenant_id === ids.tA), 'every visible row is tenant A');
    assert.ok(!rows.some((r) => String(r.id) === String(ids.recB)), 'tenant-B row is NOT visible');
  });

  it('a cross-tenant INSERT is rejected by WITH CHECK (42501)', async (t) => {
    if (!ready) return t.skip(skipReason);
    await assert.rejects(
      asTenant(ids.tA, (c) =>
        c.query(
          `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date)
           VALUES ($1,$2,$3,'2026-06-08')`,
          [ids.tB, ids.uA, ids.brA] // tenant_id=B while the context is A → WITH CHECK violation
        )
      ),
      (err) => err.code === '42501'
    );
  });
});
