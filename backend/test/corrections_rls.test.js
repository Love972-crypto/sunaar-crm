// ============================================================================
// Day 56 — attendance_corrections RLS isolation + open-correction unique guard.
// SELF-SKIPS until the owner runs `npm run migrate:rls` (the table doesn't exist before that),
// so the suite stays green pre-migration. After migration it proves: (1) the tenant_iso policy
// FILTERS reads, (2) the WITH CHECK REJECTS a cross-tenant INSERT (42501) — the silent-leak shape
// the rls.sql loop entry prevents, and (3) the partial-unique ux_att_corrections_open index blocks
// a 2nd OPEN correction for the same record (23505). Connects as `pool` (anvatrix_app — the only
// role policies apply to); seeds via `adminPool` (anvatrix_platform_app). Prefix zz20test-.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool } = require('../src/db');

const PREFIX = 'zz20test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tA: null, tB: null, uA: null, brA: null, recA: null, corrB: null };
let ready = false;
let skipReason = 'corrections setup not ready';

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // corrections FIRST (FKs to users/branches don't cascade), then the rest.
  for (const tbl of ['attendance_corrections', 'attendance_records', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant(sfx, name, mobile) {
  const slug = `${PREFIX}${RUN}-${sfx}`;
  const t = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zz20.invalid`]
  )).rows[0].id;
  const br = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [t, `ZZ20 ${sfx} HQ`, `ZZ20${sfx.toUpperCase()}`]
  )).rows[0].id;
  const u = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,'super_admin',$3,$4,$5,$6,TRUE) RETURNING id`,
    [t, br, `ZZ20 ${sfx}`, mobile, `${slug}-u@zz20.invalid`, FAKE_HASH]
  )).rows[0].id;
  const rec = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date)
     VALUES ($1,$2,$3,'2026-06-07') RETURNING id`,
    [t, u, br]
  )).rows[0].id;
  const corr = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_corrections
       (tenant_id, attendance_record_id, branch_id, requested_by_user_id, requested_punch_in_at, reason)
     VALUES ($1,$2,$3,$4, now(), 'Punched in at the wrong time') RETURNING id`,
    [t, rec, br, u]
  )).rows[0].id;
  return { t, br, u, rec, corr };
}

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
    "SELECT to_regclass('anvatrix.attendance_corrections') IS NOT NULL AS e"
  )).rows[0].e;
  if (!exists) { skipReason = 'attendance_corrections not migrated yet — run `npm run migrate:rls`'; return; }
  await sweep();
  const a = await mkTenant('a', 'ZZ20 A', '9200000001');
  const b = await mkTenant('b', 'ZZ20 B', '9200000002');
  ids.tA = a.t; ids.uA = a.u; ids.brA = a.br; ids.recA = a.rec;
  ids.tB = b.t; ids.corrB = b.corr;
  ready = true;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('Day56 — attendance_corrections RLS + open-correction guard', () => {
  it('tenant-A context SELECT sees ONLY tenant-A corrections', async (t) => {
    if (!ready) return t.skip(skipReason);
    const { rows } = await asTenant(ids.tA, (c) =>
      c.query('SELECT id, tenant_id FROM anvatrix.attendance_corrections'));
    assert.ok(rows.length >= 1, 'sees its own correction');
    assert.ok(rows.every((r) => r.tenant_id === ids.tA), 'every visible row is tenant A');
    assert.ok(!rows.some((r) => String(r.id) === String(ids.corrB)), 'tenant-B correction is NOT visible');
  });

  it('a cross-tenant INSERT is rejected by WITH CHECK (42501)', async (t) => {
    if (!ready) return t.skip(skipReason);
    await assert.rejects(
      asTenant(ids.tA, (c) =>
        c.query(
          `INSERT INTO anvatrix.attendance_corrections
             (tenant_id, attendance_record_id, branch_id, requested_by_user_id, requested_punch_in_at, reason)
           VALUES ($1,$2,$3,$4, now(), 'cross-tenant attempt')`,
          [ids.tB, ids.recA, ids.brA, ids.uA] // tenant_id=B while context is A → WITH CHECK violation
        )
      ),
      (err) => err.code === '42501'
    );
  });

  it('a 2nd OPEN correction for the same record is blocked (unique 23505)', async (t) => {
    if (!ready) return t.skip(skipReason);
    // tenant-A's record already has ONE pending correction (from mkTenant). A second open one
    // must violate the partial-unique ux_att_corrections_open index. Seed via adminPool (the
    // index is enforced regardless of the RLS role).
    await assert.rejects(
      adminPool.query(
        `INSERT INTO anvatrix.attendance_corrections
           (tenant_id, attendance_record_id, branch_id, requested_by_user_id, requested_punch_out_at, reason)
         VALUES ($1,$2,$3,$4, now(), 'second open request')`,
        [ids.tA, ids.recA, ids.brA, ids.uA]
      ),
      (err) => err.code === '23505'
    );
  });
});
