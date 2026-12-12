// ============================================================================
// Sprint 1 integration tests (apptask Day 5) — RLS + auth foundation.
// ============================================================================
// Runs against the LIVE Neon DB (Vipin's choice: "live chalenge"). To stay safe
// on production data it ONLY ever creates rows whose slug/email start with the
// `zztest-` prefix, and tears every one of them down in FK-safe order — on
// success AND failure (and pre-cleans orphans from any crashed prior run). It
// NEVER touches the real `anvatrix` tenant or `admin@anvatrix.org`.
//
// REQUIRES the Day-4 RLS cutover env vars in backend/.env
// (ANVATRIX_APP_DB_USER/_PASSWORD + ANVATRIX_PLATFORM_DB_USER/_PASSWORD) so the
// app pool connects as `anvatrix_app` (RLS-enforced) and the admin pool as
// `anvatrix_platform_app`. A preflight refuses to run as the owner role —
// the owner bypasses RLS and would give false greens.
//
// Run with:  npm test     (i.e. `node --test`)
//
// Covers:
//   T1  tenant isolation        — anvatrix_app + tenant context sees ONLY its tenant's rows
//   T2  loud-fail               — a tenant-table query with no context RAISEs 42501 (never silent-empty)
//       + WITH CHECK            — anvatrix_app cannot write a row for a different tenant
//   T3  refresh rotation/reuse  — rotate revokes+chains; replay of a spent token kills the chain
//   T4  platform audit log      — the audit storage layer (partition routing + FKs) accepts+returns a row
//                                 (the impersonation ENDPOINT that will write these ships in a later sprint)
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const { pool, adminPool } = require('../src/db');
const { issueRefreshToken, rotateRefreshToken } = require('../src/services/tokens');

// Unique, lowercase-alnum run id → collision-free fixtures + prefix sweep.
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const PREFIX = 'zztest-';
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash'; // password_hash is NOT NULL but never used (no login here)

const ids = { tenantA: null, tenantB: null, userA: null, userB: null, platformUser: null };

// FK-safe, prefix-scoped teardown. Order matters: children before parents, and
// audit/refresh rows (which reference platform_users/tenants) before those.
// EVERY predicate is pinned to the `zztest-` prefix — the real tenant/user can
// never match. Idempotent: safe to run before (orphan sweep) and after.
async function sweep() {
  const like = [`${PREFIX}%`];
  await adminPool.query(
    `DELETE FROM anvatrix.platform_audit_log
      WHERE platform_user_id IN (SELECT id FROM anvatrix.platform_users WHERE email LIKE $1)
         OR target_tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(
    `DELETE FROM anvatrix.refresh_tokens WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(
    `DELETE FROM anvatrix.device_tokens WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(
    `DELETE FROM anvatrix.notifications WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(
    `DELETE FROM anvatrix.users WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(
    `DELETE FROM anvatrix.branches WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    like
  );
  await adminPool.query(`DELETE FROM anvatrix.platform_users WHERE email LIKE $1`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// Grab an anvatrix_app client with tenant context set (transaction-local), run
// fn, then ALWAYS rollback (these tests never need to persist app-pool writes)
// and release. Rollback-in-finally also clears the aborted-txn state left by a
// deliberately-failing statement so the pooled connection is clean for reuse.
async function withTenantContext(tenantId, fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    return await fn(client);
  } finally {
    try {
      await client.query('ROLLBACK');
    } catch {
      /* ignore */
    }
    client.release();
  }
}

before(async () => {
  // Preflight: these tests are meaningless unless the RLS roles are active.
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(
      `RLS roles not active (app pool=${appUser}, admin pool=${adminUser}). ` +
        `These tests require the Day-4 cutover env vars (ANVATRIX_APP_DB_*/ANVATRIX_PLATFORM_DB_*) ` +
        `in backend/.env. Refusing to run as the owner — it bypasses RLS and would give false greens.`
    );
  }

  await sweep(); // clear any orphans left by a crashed prior run

  // Fixtures (tenants are not RLS; users are — inserted via the platform pool,
  // whose platform_all_* USING(true)/WITH CHECK(true) policy permits cross-tenant writes).
  const tA = await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG_A, 'ZZ Test Tenant A', `${SLUG_A}@zztest.invalid`]
  );
  ids.tenantA = tA.rows[0].id;
  const tB = await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG_B, 'ZZ Test Tenant B', `${SLUG_B}@zztest.invalid`]
  );
  ids.tenantB = tB.rows[0].id;

  const uA = await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', 'ZZ User A', '9000000001', $2, $3) RETURNING id`,
    [ids.tenantA, `usera@${SLUG_A}.zztest.invalid`, FAKE_HASH]
  );
  ids.userA = uA.rows[0].id;
  const uB = await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', 'ZZ User B', '9000000002', $2, $3) RETURNING id`,
    [ids.tenantB, `userb@${SLUG_B}.zztest.invalid`, FAKE_HASH]
  );
  ids.userB = uB.rows[0].id;

  const pu = await adminPool.query(
    `INSERT INTO anvatrix.platform_users (email, name, password_hash, role)
     VALUES ($1, 'ZZ Platform Staff', $2, 'platform_support') RETURNING id`,
    [`${PREFIX}${RUN}-staff@zztest.invalid`, FAKE_HASH]
  );
  ids.platformUser = pu.rows[0].id;

  console.log(`[sprint1] fixtures ready (run=${RUN}): tenantA=${ids.tenantA} tenantB=${ids.tenantB}`);
});

after(async () => {
  try {
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// ── T1: tenant isolation ───────────────────────────────────────────────────────
describe('T1 RLS tenant isolation', () => {
  it('tenant A context sees only tenant A users, never tenant B', async () => {
    const rows = await withTenantContext(ids.tenantA, async (c) => {
      const r = await c.query(
        'SELECT id FROM anvatrix.users WHERE id = ANY($1::uuid[])',
        [[ids.userA, ids.userB]]
      );
      return r.rows.map((x) => x.id);
    });
    assert.deepEqual(rows, [ids.userA], 'should return ONLY user A');
  });

  it('tenant B context sees only tenant B users, never tenant A', async () => {
    const rows = await withTenantContext(ids.tenantB, async (c) => {
      const r = await c.query(
        'SELECT id FROM anvatrix.users WHERE id = ANY($1::uuid[])',
        [[ids.userA, ids.userB]]
      );
      return r.rows.map((x) => x.id);
    });
    assert.deepEqual(rows, [ids.userB], 'should return ONLY user B');
  });
});

// ── T2: loud-fail + WITH CHECK ───────────────────────────────────────────────────
describe('T2 loud-fail on missing tenant context', () => {
  it('a tenant-table query without SET LOCAL raises insufficient_privilege (42501), never silent-empty', async () => {
    await assert.rejects(
      pool.query('SELECT id FROM anvatrix.users LIMIT 1'),
      (err) => {
        assert.equal(err.code, '42501', `expected SQLSTATE 42501, got ${err.code}`);
        return true;
      }
    );
  });

  it('anvatrix_app cannot INSERT a row for a DIFFERENT tenant (WITH CHECK enforced)', async () => {
    await withTenantContext(ids.tenantA, async (c) => {
      await assert.rejects(
        c.query(
          `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
           VALUES ($1, 'user', 'evil', '9000009999', $2, $3)`,
          [ids.tenantB, `evil@${PREFIX}${RUN}.zztest.invalid`, FAKE_HASH]
        ),
        (err) => {
          assert.equal(err.code, '42501', `expected RLS WITH CHECK violation 42501, got ${err.code}`);
          return true;
        }
      );
    });
  });
});

// ── T3: refresh token rotation + reuse detection ────────────────────────────────
describe('T3 refresh token rotation + reuse detection', () => {
  it('rotates a valid token (new token issued, old revoked) and detects replay of a spent token', async () => {
    // Issue T1, rotate it → T2.
    const t1 = await issueRefreshToken(adminPool, {
      userId: ids.userA,
      tenantId: ids.tenantA,
      userType: 'tenant',
    });
    const rotated = await rotateRefreshToken(adminPool, t1.token);
    assert.equal(rotated.ok, true, 'first rotation should succeed');
    assert.ok(rotated.token && rotated.token !== t1.token, 'a fresh, different token is issued');

    // Replay the now-spent T1 → reuse detected.
    const replay = await rotateRefreshToken(adminPool, t1.token);
    assert.equal(replay.ok, false);
    assert.equal(replay.reason, 'reuse_detected', 'replaying a rotated token must be reuse_detected');

    // Reuse detection revokes the WHOLE active chain, so T2 is now dead too.
    const afterReuse = await rotateRefreshToken(adminPool, rotated.token);
    assert.equal(afterReuse.ok, false);
    assert.equal(afterReuse.reason, 'reuse_detected', 'the chain must be killed after reuse');
  });

  it('an unknown token is not_found (not a server error)', async () => {
    const unknown = await rotateRefreshToken(adminPool, 'f'.repeat(64));
    assert.equal(unknown.ok, false);
    assert.equal(unknown.reason, 'not_found');
  });
});

// ── T4: platform audit log storage layer ────────────────────────────────────────
// NOTE: the impersonation/comp-grant endpoints that WRITE these rows ship in a
// later sprint. This test validates the storage foundation those endpoints rely
// on — partition routing through the DEFAULT partition + the platform_user/tenant
// FKs — so when impersonation lands, the audit write is already proven sound.
describe('T4 platform_audit_log storage', () => {
  it('accepts an audit row (default partition) and returns it on read', async () => {
    const jti = crypto.randomUUID();
    const ins = await adminPool.query(
      `INSERT INTO anvatrix.platform_audit_log
         (platform_user_id, action, target_tenant_id, jwt_jti, ip_address, reason)
       VALUES ($1, 'impersonate_tenant', $2, $3, '127.0.0.1', 'sprint1 audit infra test')
       RETURNING id, created_at`,
      [ids.platformUser, ids.tenantA, jti]
    );
    assert.ok(ins.rows[0].id, 'audit row should be inserted with a generated id');

    const sel = await adminPool.query(
      `SELECT action, jwt_jti, target_tenant_id
         FROM anvatrix.platform_audit_log
        WHERE platform_user_id = $1`,
      [ids.platformUser]
    );
    assert.equal(sel.rows.length, 1, 'exactly one audit row for the test platform user');
    assert.equal(sel.rows[0].action, 'impersonate_tenant');
    assert.equal(sel.rows[0].jwt_jti, jti);
    assert.equal(sel.rows[0].target_tenant_id, ids.tenantA);
  });
});
