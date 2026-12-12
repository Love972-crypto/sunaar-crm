// Idempotent bootstrap: creates the first tenant + its super_admin from the
// BOOTSTRAP_* env vars. Safe to re-run — does nothing if the user already exists.
//
//   npm run seed
//
// The super_admin is created already-verified so they can sign in immediately.
const bcrypt = require('bcryptjs');
const { makeOwnerPool } = require('../src/db');
const { config } = require('../src/config');
const logger = require('../src/logger');

async function main() {
  const b = config.bootstrap;
  if (!b.email || !b.password) {
    logger.error('[seed] BOOTSTRAP_EMAIL and BOOTSTRAP_PASSWORD are required');
    process.exit(1);
  }

  // DDL/bootstrap connects as the owner role (neondb_owner) on demand — the
  // long-running server never holds owner creds (least-privilege).
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');

    // 1) Tenant (platform-level, not RLS-scoped).
    const tenantRes = await client.query(
      `INSERT INTO anvatrix.tenants (slug, name, plan, status, billing_email)
       VALUES ($1, $2, 'comp', 'active', $3)
       ON CONFLICT (slug) DO UPDATE SET name = EXCLUDED.name
       RETURNING id`,
      [b.tenantSlug, b.tenantName, b.billingEmail || b.email]
    );
    const tenantId = tenantRes.rows[0].id;

    // Forward-compatible with RLS: set tenant context before touching users so
    // this still works if seeding under an RLS-enabled anvatrix_app connection.
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);

    const existing = await client.query(
      `SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND email = $2`,
      [tenantId, b.email]
    );
    if (existing.rows.length > 0) {
      await client.query('COMMIT');
      logger.info({ tenantId, email: b.email }, '[seed] super_admin already exists — nothing to do');
      return;
    }

    const passwordHash = await bcrypt.hash(b.password, 10);
    const userRes = await client.query(
      `INSERT INTO anvatrix.users
         (tenant_id, role, name, mobile, email, password_hash, partner_type,
          is_crm_user, is_email_verified, is_active)
       VALUES ($1, 'super_admin', $2, $3, $4, $5, 'employee', TRUE, TRUE, TRUE)
       RETURNING id`,
      [tenantId, b.name, b.mobile, b.email, passwordHash]
    );

    await client.query('COMMIT');
    logger.info(
      { tenantId, userId: userRes.rows[0].id, email: b.email },
      '[seed] bootstrap tenant + super_admin created'
    );
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[seed] failed');
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
