const crypto = require('crypto');
const { config } = require('../config');
const tenantSecurity = require('./tenantSecurity');

function sha256(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

// 32 random bytes as hex. This plaintext is handed to the client exactly once;
// only its SHA-256 hash is ever stored.
function randomToken() {
  return crypto.randomBytes(32).toString('hex');
}

// Refresh-token lifetime. Day 184 — if the tenant set a session timeout (15m–8h), the token expires
// that long after issue; because a refresh ROTATES (a fresh token is issued each use), the expiry slides
// forward on every use → an IDLE session times out, an active one never does. No policy (or a platform
// token, no tenantId) → the default 30-day lifetime.
// The refresh token must outlive the ACCESS token, or it can never rotate before it expires — a 15-min
// session timeout EQUAL to the 15-min access TTL would otherwise log an ACTIVE user out at exactly 15 min
// (the first /auth/refresh fires only once the access token 401s, by which point the refresh token has
// also expired). So when a timeout is set, the refresh token lives timeout + one access-TTL of headroom.
function ttlToMinutes(ttl) {
  const m = /^(\d+)\s*([smhd])$/.exec(String(ttl).trim());
  if (!m) return 15;
  const n = Number(m[1]);
  return m[2] === 's' ? Math.ceil(n / 60) : m[2] === 'h' ? n * 60 : m[2] === 'd' ? n * 1440 : n;
}
const ACCESS_HEADROOM_MIN = ttlToMinutes(config.jwt.accessTtl) + 1;

async function refreshExpiry(tenantId) {
  const d = new Date();
  let mins = null;
  if (tenantId) {
    try {
      mins = await tenantSecurity.sessionTimeoutMinutes(tenantId);
    } catch {
      mins = null;
    }
  }
  if (mins && mins > 0) d.setMinutes(d.getMinutes() + mins + ACCESS_HEADROOM_MIN);
  else d.setDate(d.getDate() + config.jwt.refreshTtlDays);
  return d;
}

// Persist a new refresh token and return the plaintext for the client. `db` is
// any pg client/pool. parentTokenId links a rotation chain so that replay of a
// spent token can be detected on rotate.
async function issueRefreshToken(
  db,
  { userId, tenantId, userType = 'tenant', parentTokenId = null, userAgent = null, ip = null }
) {
  const plaintext = randomToken();
  const tokenHash = sha256(plaintext);
  const expiresAt = await refreshExpiry(tenantId);
  const { rows } = await db.query(
    `INSERT INTO anvatrix.refresh_tokens
       (tenant_id, user_id, user_type, token_hash, parent_token_id, expires_at, user_agent, ip)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
     RETURNING id, expires_at`,
    [tenantId || null, userId, userType, tokenHash, parentTokenId, expiresAt, userAgent, ip]
  );
  return { token: plaintext, id: rows[0].id, expiresAt: rows[0].expires_at };
}

// Validate a presented refresh token and rotate it: the old token is revoked and
// a fresh one issued, chained to it. Implements reuse detection — replay of an
// already-revoked token revokes every active token for that user (stolen token).
async function rotateRefreshToken(db, plaintext, { userAgent = null, ip = null } = {}) {
  const tokenHash = sha256(plaintext);
  const { rows } = await db.query(
    `SELECT id, tenant_id, user_id, user_type, expires_at, revoked_at
       FROM anvatrix.refresh_tokens
      WHERE token_hash = $1`,
    [tokenHash]
  );
  const row = rows[0];
  if (!row) return { ok: false, reason: 'not_found' };

  if (row.revoked_at) {
    await db.query(
      `UPDATE anvatrix.refresh_tokens
          SET revoked_at = now(), revoked_reason = 'reuse_detected'
        WHERE user_id = $1 AND user_type = $2 AND revoked_at IS NULL`,
      [row.user_id, row.user_type]
    );
    return { ok: false, reason: 'reuse_detected' };
  }

  if (new Date(row.expires_at) <= new Date()) {
    return { ok: false, reason: 'expired' };
  }

  await db.query(
    `UPDATE anvatrix.refresh_tokens
        SET revoked_at = now(), revoked_reason = 'rotated'
      WHERE id = $1`,
    [row.id]
  );
  const next = await issueRefreshToken(db, {
    userId: row.user_id,
    tenantId: row.tenant_id,
    userType: row.user_type,
    parentTokenId: row.id,
    userAgent,
    ip,
  });
  return {
    ok: true,
    token: next.token,
    expiresAt: next.expiresAt,
    userId: row.user_id,
    tenantId: row.tenant_id,
    userType: row.user_type,
  };
}

async function revokeRefreshToken(db, plaintext, reason = 'logout') {
  const tokenHash = sha256(plaintext);
  await db.query(
    `UPDATE anvatrix.refresh_tokens
        SET revoked_at = now(), revoked_reason = $2
      WHERE token_hash = $1 AND revoked_at IS NULL`,
    [tokenHash, reason]
  );
}

// Peek a refresh token's owner WITHOUT rotating it — lets /auth/refresh apply the IP allowlist before
// consuming the token, so a blocked IP can't burn the rotation chain. Returns the row (tenant_id,
// user_type, revoked_at) or null.
async function peekRefreshToken(db, plaintext) {
  const tokenHash = sha256(plaintext);
  const { rows } = await db.query(
    `SELECT tenant_id, user_type, revoked_at FROM anvatrix.refresh_tokens WHERE token_hash = $1`,
    [tokenHash]
  );
  return rows[0] || null;
}

module.exports = { sha256, randomToken, issueRefreshToken, rotateRefreshToken, revokeRefreshToken, peekRefreshToken };
