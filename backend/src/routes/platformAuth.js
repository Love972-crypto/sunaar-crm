const express = require('express');
const rateLimit = require('express-rate-limit');
const bcrypt = require('bcryptjs');
const { z } = require('zod');

const { adminPool } = require('../db');
const logger = require('../logger');
const { signPlatformAccessToken, platformAuthRequired } = require('../middleware/platformAuth');
const { issueRefreshToken, rotateRefreshToken, revokeRefreshToken } = require('../services/tokens');
const {
  newTotpSecret,
  totpKeyUri,
  verifyTotp,
  hashRecoveryCode,
  generateRecoveryCodes,
} = require('../services/totp');

const router = express.Router();

// These handlers run with NO tenant context (pre-auth, cross-tenant), so they use the
// cross-tenant adminPool (anvatrix_platform_app — full cross-tenant visibility via the
// permissive platform_all_* RLS policies, NOT a BYPASSRLS attribute) directly — never
// tenantContext. Note
// refresh_tokens IS RLS-scoped, but platform refresh rows carry tenant_id = NULL,
// which no tenant policy can match — so those reads/writes must also use adminPool.

// Tighter than the tenant limiter — the platform admin set is tiny, so legitimate
// traffic is low and brute-force attempts should be choked harder.
const sensitiveLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 20,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Schema mandates bcrypt cost 12 minimum for platform passwords (vs 10 for tenant).
const BCRYPT_ROUNDS = 12;

const PUSER_COLS = `id, email, name, mobile, role, permissions,
  totp_secret, totp_enabled, recovery_codes, is_active, token_version`;

// Never leaks password_hash, totp_secret, or recovery_codes.
function publicPlatformUser(u) {
  return {
    id: u.id,
    email: u.email,
    name: u.name,
    mobile: u.mobile,
    role: u.role,
    permissions: u.permissions || [],
    totp_enabled: u.totp_enabled,
    is_active: u.is_active,
  };
}

// Mint a full (mfa:true) platform session + a rotating refresh token, and stamp
// last-login. Used by login (post-2FA), 2fa/enable, and refresh.
async function issuePlatformSession(pUser, req) {
  const { token: accessToken } = signPlatformAccessToken(pUser, { mfaVerified: true });
  const refresh = await issueRefreshToken(adminPool, {
    userId: pUser.id,
    tenantId: null, // platform tokens are tenant-less
    userType: 'platform',
    userAgent: req.headers['user-agent'] || null,
    ip: req.ip || null,
  });
  await adminPool.query(
    `UPDATE anvatrix.platform_users SET last_login_at = now(), last_login_ip = $2 WHERE id = $1`,
    [pUser.id, req.ip || null]
  );
  return {
    access_token: accessToken,
    refresh_token: refresh.token,
    refresh_expires_at: refresh.expiresAt,
    user: publicPlatformUser(pUser),
  };
}

async function findActiveByEmail(email) {
  // Platform logins are case-insensitive too (emails are stored lowercase).
  email = String(email || '').trim().toLowerCase();
  const { rows } = await adminPool.query(
    `SELECT ${PUSER_COLS}, password_hash
       FROM anvatrix.platform_users
      WHERE email = $1 AND is_active = TRUE AND deleted_at IS NULL`,
    [email]
  );
  return rows[0] || null;
}

// ── login ───────────────────────────────────────────────────────────────────────

const loginSchema = z.object({
  email: z.string().email(),
  password: z.string().min(1),
  // 6-digit TOTP OR an xxxxx-xxxxx recovery code; absent on the first leg.
  totp: z.string().min(1).max(40).optional(),
});

// Two-leg login:
//   1. Wrong creds              → 401 invalid_credentials
//   2. Creds ok, 2FA NOT set up → 200 { mfa_setup_required, setup_token }
//                                 (setup_token is mfa:false, only valid on /2fa/*)
//   3. Creds ok, 2FA on, no code→ 200 { mfa_required: true }  (client prompts)
//   4. Creds ok, code ok        → 200 full session
//   5. Creds ok, code bad       → 401 invalid_totp
router.post('/login', sensitiveLimiter, async (req, res, next) => {
  const parsed = loginSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const { email, password, totp } = parsed.data;
  try {
    const user = await findActiveByEmail(email);
    // Compare even on miss would be ideal for timing; keep it simple but generic.
    if (!user || !(await bcrypt.compare(password, user.password_hash))) {
      return res.status(401).json({ error: 'invalid_credentials' });
    }

    // 2FA not yet enrolled → hand back a setup-scoped token, nothing else.
    if (!user.totp_enabled) {
      const { token: setupToken } = signPlatformAccessToken(user, { mfaVerified: false });
      return res.json({ mfa_setup_required: true, setup_token: setupToken });
    }

    // 2FA enrolled but no code presented → tell the client to collect one.
    if (!totp) return res.json({ mfa_required: true });

    // Accept either a TOTP code or a one-time recovery code.
    if (verifyTotp(totp, user.totp_secret)) {
      return res.json(await issuePlatformSession(user, req));
    }

    const codeHash = hashRecoveryCode(totp);
    const codes = user.recovery_codes || [];
    if (codes.includes(codeHash)) {
      const remaining = codes.filter((c) => c !== codeHash);
      await adminPool.query(
        `UPDATE anvatrix.platform_users SET recovery_codes = $2 WHERE id = $1`,
        [user.id, remaining]
      );
      logger.warn({ platformUserId: user.id }, '[platform-auth] login via recovery code');
      const session = await issuePlatformSession(user, req);
      return res.json({ ...session, recovery_code_used: true, recovery_codes_remaining: remaining.length });
    }

    return res.status(401).json({ error: 'invalid_totp' });
  } catch (e) {
    next(e);
  }
});

// ── 2FA enrollment ────────────────────────────────────────────────────────────────

// Step 1: generate + persist a pending secret, return the otpauth URL for the QR.
// Accepts the mfa:false setup token. Refuses if 2FA is already on (must be reset
// through an admin flow, out of scope here).
router.post('/2fa/setup', sensitiveLimiter, platformAuthRequired({ allowSetup: true }), async (req, res, next) => {
  try {
    const { rows } = await adminPool.query(
      `SELECT email, totp_enabled FROM anvatrix.platform_users WHERE id = $1 AND is_active = TRUE`,
      [req.platform.userId]
    );
    const u = rows[0];
    if (!u) return res.status(404).json({ error: 'not_found' });
    if (u.totp_enabled) return res.status(409).json({ error: 'totp_already_enabled' });

    const secret = newTotpSecret();
    await adminPool.query(
      `UPDATE anvatrix.platform_users SET totp_secret = $2, updated_at = now() WHERE id = $1`,
      [req.platform.userId, secret]
    );
    res.json({ secret, otpauth_url: totpKeyUri(secret, u.email) });
  } catch (e) {
    next(e);
  }
});

const enableSchema = z.object({ totp: z.string().min(1).max(10) });

// Step 2: verify the first code against the pending secret, flip totp_enabled,
// hand back one-time recovery codes (shown ONCE), and start a full session.
router.post('/2fa/enable', sensitiveLimiter, platformAuthRequired({ allowSetup: true }), async (req, res, next) => {
  const parsed = enableSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  try {
    const { rows } = await adminPool.query(
      `SELECT ${PUSER_COLS} FROM anvatrix.platform_users WHERE id = $1 AND is_active = TRUE`,
      [req.platform.userId]
    );
    const user = rows[0];
    if (!user) return res.status(404).json({ error: 'not_found' });
    if (user.totp_enabled) return res.status(409).json({ error: 'totp_already_enabled' });
    if (!user.totp_secret) return res.status(400).json({ error: 'no_pending_secret' });
    if (!verifyTotp(parsed.data.totp, user.totp_secret)) {
      return res.status(401).json({ error: 'invalid_totp' });
    }

    const recovery = generateRecoveryCodes();
    const { rows: updated } = await adminPool.query(
      `UPDATE anvatrix.platform_users
          SET totp_enabled = TRUE, recovery_codes = $2, updated_at = now()
        WHERE id = $1
      RETURNING ${PUSER_COLS}`,
      [user.id, recovery.hashes]
    );

    const session = await issuePlatformSession(updated[0], req);
    res.json({ ...session, recovery_codes: recovery.plain });
  } catch (e) {
    next(e);
  }
});

// ── session: me / refresh / logout ──────────────────────────────────────────────────

router.get('/me', platformAuthRequired(), async (req, res, next) => {
  try {
    const { rows } = await adminPool.query(
      `SELECT ${PUSER_COLS} FROM anvatrix.platform_users WHERE id = $1`,
      [req.platform.userId]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    res.json({ user: publicPlatformUser(rows[0]) });
  } catch (e) {
    next(e);
  }
});

const refreshSchema = z.object({ refresh_token: z.string().min(1) });

router.post('/refresh', sensitiveLimiter, async (req, res, next) => {
  const parsed = refreshSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  try {
    const result = await rotateRefreshToken(adminPool, parsed.data.refresh_token, {
      userAgent: req.headers['user-agent'] || null,
      ip: req.ip || null,
    });
    if (!result.ok) return res.status(401).json({ error: result.reason });
    // A platform refresh token only ever exists for a fully-authed (post-2FA)
    // session, but guard against a tenant token being replayed here regardless.
    if (result.userType !== 'platform') return res.status(401).json({ error: 'wrong_token_type' });

    const { rows } = await adminPool.query(
      `SELECT ${PUSER_COLS} FROM anvatrix.platform_users
        WHERE id = $1 AND is_active = TRUE AND deleted_at IS NULL`,
      [result.userId]
    );
    const user = rows[0];
    if (!user) return res.status(401).json({ error: 'user_inactive' });

    const { token: accessToken } = signPlatformAccessToken(user, { mfaVerified: true });
    res.json({
      access_token: accessToken,
      refresh_token: result.token,
      refresh_expires_at: result.expiresAt,
      user: publicPlatformUser(user),
    });
  } catch (e) {
    next(e);
  }
});

router.post('/logout', async (req, res) => {
  const parsed = refreshSchema.safeParse(req.body);
  if (!parsed.success) return res.json({ ok: true }); // idempotent / best-effort
  try {
    await revokeRefreshToken(adminPool, parsed.data.refresh_token, 'logout');
  } catch (e) {
    logger.warn({ err: e.message }, '[platform-auth] logout revoke failed');
  }
  res.json({ ok: true });
});

module.exports = router;
