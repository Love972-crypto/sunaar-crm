// Idempotent bootstrap of the first platform_owner from PLATFORM_OWNER_* env vars.
// Safe to re-run — does nothing if a row with that email already exists.
//
//   npm run seed:platform
//
// The owner is created with totp_enabled = FALSE. They CANNOT get a full session
// JWT until they enroll 2FA on first login:
//   POST /platform/auth/login  (email+password)  → { setup_token }
//   POST /platform/auth/2fa/setup   (Bearer setup_token)  → otpauth_url (scan it)
//   POST /platform/auth/2fa/enable  (Bearer setup_token, { totp }) → full session + recovery codes
const bcrypt = require('bcryptjs');
const { makeOwnerPool } = require('../src/db');
const { config } = require('../src/config');
const logger = require('../src/logger');

// Schema mandates bcrypt cost 12 minimum for platform passwords.
const BCRYPT_ROUNDS = 12;

async function main() {
  const o = config.platformOwner;
  if (!o.email || !o.password) {
    logger.error('[seed-platform] PLATFORM_OWNER_EMAIL and PLATFORM_OWNER_PASSWORD are required');
    process.exit(1);
  }

  // DDL/bootstrap connects as the owner role (neondb_owner) on demand — the
  // long-running server never holds owner creds (least-privilege).
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    const existing = await client.query(
      `SELECT id, totp_enabled FROM anvatrix.platform_users WHERE email = $1`,
      [o.email]
    );
    if (existing.rows.length > 0) {
      logger.info(
        { id: existing.rows[0].id, email: o.email, totp_enabled: existing.rows[0].totp_enabled },
        '[seed-platform] platform owner already exists — nothing to do'
      );
      return;
    }

    const passwordHash = await bcrypt.hash(o.password, BCRYPT_ROUNDS);
    const { rows } = await client.query(
      `INSERT INTO anvatrix.platform_users
         (email, name, mobile, password_hash, role, permissions, totp_enabled, is_active)
       VALUES ($1, $2, $3, $4, 'platform_owner', '{}', FALSE, TRUE)
       RETURNING id`,
      [o.email, o.name, o.mobile, passwordHash]
    );
    logger.info(
      { id: rows[0].id, email: o.email },
      '[seed-platform] platform owner created — enroll 2FA on first login before any session is granted'
    );
  } catch (e) {
    logger.error({ err: e.message }, '[seed-platform] failed');
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
