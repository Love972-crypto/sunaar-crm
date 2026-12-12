const crypto = require('crypto');
const jwt = require('jsonwebtoken');
const { config } = require('../config');

// Platform auth is deliberately a SEPARATE keyspace from tenant auth:
//  • signed with config.jwt.platformSecret (not tenantSecret)
//  • audience = config.jwt.platformAudience ('anvatrix-platform')
// so a tenant token can never be replayed against a platform route and vice
// versa — jwt.verify() rejects on audience mismatch.
//
// Every token carries an `mfa` flag. Login against a 2FA-enabled account mints
// mfa:true. The half-authenticated token issued during 2FA enrollment is
// mfa:false and is ONLY accepted by routes that opt in with { allowSetup:true } —
// it can never reach real platform operations (schema §7.18.1: "no session JWT
// until totp_enabled = TRUE"). A random jti is embedded for the platform audit log.
function signPlatformAccessToken(pUser, { mfaVerified = false } = {}) {
  const jti = crypto.randomUUID();
  const payload = {
    rol: pUser.role,
    name: pUser.name,
    email: pUser.email,
    ver: pUser.token_version,
    is_platform_user: true,
    mfa: mfaVerified === true,
  };
  const token = jwt.sign(payload, config.jwt.platformSecret, {
    subject: String(pUser.id),
    audience: config.jwt.platformAudience,
    issuer: config.jwt.issuer,
    expiresIn: config.jwt.platformAccessTtl,
    jwtid: jti,
  });
  return { token, jti };
}

function verifyPlatformAccessToken(token) {
  return jwt.verify(token, config.jwt.platformSecret, {
    audience: config.jwt.platformAudience,
    issuer: config.jwt.issuer,
  });
}

function bearer(req) {
  const h = req.headers.authorization || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  return m ? m[1] : null;
}

// Factory (unlike tenant authRequired, which is middleware directly) so callers
// can opt into the setup phase. On success attaches req.platform.
//   platformAuthRequired()                  → full session, requires mfa:true
//   platformAuthRequired({ allowSetup:true }) → also accepts the mfa:false setup token
function platformAuthRequired({ allowSetup = false } = {}) {
  return (req, res, next) => {
    const token = bearer(req);
    if (!token) return res.status(401).json({ error: 'missing_token' });
    let claims;
    try {
      claims = verifyPlatformAccessToken(token);
    } catch {
      return res.status(401).json({ error: 'invalid_token' });
    }
    // Audience already pins this to platform tokens; the marker is belt-and-braces.
    if (claims.is_platform_user !== true) {
      return res.status(401).json({ error: 'invalid_token' });
    }
    if (!allowSetup && claims.mfa !== true) {
      return res.status(401).json({ error: 'mfa_required' });
    }
    req.platform = {
      userId: claims.sub,
      role: claims.rol,
      name: claims.name,
      email: claims.email,
      tokenVersion: claims.ver,
      mfa: claims.mfa === true,
      jti: claims.jti,
    };
    req.platformClaims = claims;
    // Day 204 — platform responses are the most sensitive JSON in the system; never cacheable.
    res.set('Cache-Control', 'private, no-store');
    next();
  };
}

// Restrict a platform route to specific platform roles. Run after platformAuthRequired().
function requirePlatformRole(...roles) {
  return (req, res, next) => {
    if (!req.platform) return res.status(401).json({ error: 'unauthenticated' });
    if (!roles.includes(req.platform.role)) {
      return res.status(403).json({ error: 'forbidden' });
    }
    next();
  };
}

module.exports = {
  signPlatformAccessToken,
  verifyPlatformAccessToken,
  platformAuthRequired,
  requirePlatformRole,
};
