const jwt = require('jsonwebtoken');
const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');
const { tagRequestIdentity } = require('../sentry');
const { capabilitiesAllowPurpose } = require('../services/mobileReliability');

// Build & sign a short-lived access token for a tenant user. Claim keys are kept
// short (3 letters) because this rides on every authenticated request.
function signAccessToken(user) {
  const payload = {
    tid: user.tenant_id,
    bid: user.branch_id || null,
    rol: user.role,
    name: user.name,
    email: user.email,
    ver: user.token_version,
    is_platform_user: false,
  };
  return jwt.sign(payload, config.jwt.tenantSecret, {
    subject: String(user.id),
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
    expiresIn: config.jwt.accessTtl,
  });
}

function verifyAccessToken(token) {
  const claims = jwt.verify(token, config.jwt.tenantSecret, {
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
  });
  // HARDENING (Phase-7 bug-bash): a purpose-scoped token (call_sync / movement_tracking) is a valid
  // JWT signed with the SAME secret/audience/issuer, but it is NOT a general access token — it must be
  // accepted ONLY by its dedicated middleware (callSyncAuth / movementSyncAuth), which re-validate
  // token_version for revocation. authRequired has NO such fallback, so returning these claims here
  // would let a LONG-LIVED purpose token (180d call_sync / 2d movement) act as a full session for its
  // whole TTL — bypassing revocation (deactivation / role-or-branch change / password reset) and, for
  // an admin/manager movement token, retaining stale elevated `rol` claims. callSyncAuth +
  // movementSyncAuth try verifyAccessToken FIRST then fall back to their own purpose verify, so
  // throwing here does NOT break them (the fallback catches it); softDecodeTid (tenantRateLimit) also
  // catches → null. Only authRequired (+ any plain-access route) is hardened. This exact hardening was
  // anticipated at routes/calls.js (recording upload deliberately uses callSyncAuth, not authRequired).
  if (claims.purpose) {
    const err = new Error('purpose_scoped_token');
    err.code = 'wrong_purpose';
    throw err;
  }
  return claims;
}

// Day 101 — a LONG-LIVED, single-purpose token for the native background call-sync worker.
// Why a separate token (not the normal access/refresh pair): the background worker fires on
// call-end with the app possibly closed; refreshing the rotating session token concurrently with
// a warm foreground session trips refresh-token reuse-detection → the agent gets logged out
// (see app/.../call_sync_scheduler.dart). This token carries NO refresh/rotation — the worker just
// presents it as a Bearer on /v1/calls/sync (+ /heartbeat), so there is no rotation collision.
// Scope is deliberately narrow: it is accepted ONLY by callSyncAuth-gated routes (purpose check),
// never by authRequired. It cannot read or mutate anything but the agent's OWN call sync.
const DEVICE_SYNC_TTL = '180d';

function signDeviceSyncToken(user, { expiresIn = DEVICE_SYNC_TTL, deviceInstallId = null } = {}) {
  const payload = {
    tid: user.tenant_id,
    bid: user.branch_id || null,
    rol: user.role,
    ver: user.token_version,
    purpose: 'call_sync',
  };
  if (deviceInstallId) payload.did = deviceInstallId;
  return jwt.sign(payload, config.jwt.tenantSecret, {
    subject: String(user.id),
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
    expiresIn,
  });
}

function verifyDeviceSyncToken(token) {
  const claims = jwt.verify(token, config.jwt.tenantSecret, {
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
  });
  if (claims.purpose !== 'call_sync') {
    const err = new Error('not_a_call_sync_token');
    err.code = 'wrong_purpose';
    throw err;
  }
  return claims;
}

function bearer(req) {
  const h = req.headers.authorization || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  return m ? m[1] : null;
}

// Gate a route behind a valid access token. On success attaches req.auth.
// The `ver` claim is carried for the refresh flow; access tokens are short-lived
// (15m) so we don't hit the DB to re-check token_version on every request.
function authRequired(req, res, next) {
  const token = bearer(req);
  if (!token) return res.status(401).json({ error: 'missing_token' });
  let claims;
  try {
    claims = verifyAccessToken(token);
  } catch {
    return res.status(401).json({ error: 'invalid_token' });
  }
  req.auth = {
    userId: claims.sub,
    tenantId: claims.tid,
    branchId: claims.bid || null,
    role: claims.rol,
    name: claims.name,
    email: claims.email,
    tokenVersion: claims.ver,
  };
  req.accessClaims = claims;
  // Day 204 — authed JSON must never be stored by a browser/kiosk/proxy/CDN: the app's
  // only sanctioned caches are its own (planCache etc.). Set here (the auth gate) so
  // EVERY authed response carries it — tenantContext is not sufficient (several authed
  // routers skip it).
  res.set('Cache-Control', 'private, no-store');
  // Day 201 — stamp tenant/user/role onto the active span + Sentry scope HERE, where
  // req.auth is born (a /v1-mounted middleware runs before per-route auth and sees nothing).
  tagRequestIdentity(req);
  next();
}

// Day 107 — REVOCATION for the long-lived (180-day) device-sync token. An access token skips the
// DB check (15-min TTL — see authRequired), but a device-sync token must be re-validated against the
// live users row so deactivating an agent, a role/branch change, or a password reset — all of which
// bump token_version (users.js / auth.js), and is_active=false on deactivation — STOPS that agent's
// background worker (else it keeps uploading call metadata + recordings for up to 180 days). Cached
// briefly so the worker's frequent /sync + /heartbeat hits don't DB-check every request; revocation
// propagates within DEVICE_SYNC_REVALIDATE_MS. Uses adminPool (RLS-bypass, cross-tenant) because
// this runs BEFORE tenantContext attaches req.db; the query is tenant-scoped by the token's claim.
const DEVICE_SYNC_REVALIDATE_MS = 60 * 1000;
// Bound purpose tokens (did claim) deliberately re-check the credential row itself, so their
// cache is shorter: half the unbound window keeps worst-case revocation latency inside the
// already-documented 60s while shedding the 3-query load of 60-second movement heartbeats.
const BOUND_DEVICE_REVALIDATE_MS = 30 * 1000;

// Explicit session teardown bumps the live user token version. Drop this process's short
// revalidation caches immediately so purpose tokens do not retain an avoidable grace minute.
function invalidatePurposeTokenRevalidation(userId) {
  if (userId == null) return;
  _deviceSyncRevalidate.delete(String(userId));
  const prefix = `${String(userId)}|`;
  for (const key of _boundDeviceRevalidate.keys()) {
    if (key.startsWith(prefix)) _boundDeviceRevalidate.delete(key);
  }
}
const _deviceSyncRevalidate = new Map(); // userId → { ver, at }
const _boundDeviceRevalidate = new Map(); // `userId|did|ver|purpose` → { at } — positives ONLY
let _mobileCredentialsTableSeen = false; // one-way latch: tables are never dropped at runtime

async function deviceSyncTokenLive(claims) {
  const userId = claims.sub;
  const boundDeviceId = claims.did || null;
  const now = Date.now();
  const boundKey = boundDeviceId
    ? `${String(userId)}|${boundDeviceId}|${Number(claims.ver)}|${claims.purpose || ''}`
    : null;
  if (boundKey) {
    const boundCached = _boundDeviceRevalidate.get(boundKey);
    if (boundCached && now - boundCached.at < BOUND_DEVICE_REVALIDATE_MS) return true;
  }
  const cached = boundDeviceId ? null : _deviceSyncRevalidate.get(userId);
  if (cached && now - cached.at < DEVICE_SYNC_REVALIDATE_MS) {
    return cached.ver === Number(claims.ver);
  }
  let rows;
  try {
    ({ rows } = await adminPool.query(
      `SELECT token_version FROM anvatrix.users
        WHERE id = $1 AND tenant_id = $2 AND is_active = TRUE`,
      [userId, claims.tid]
    ));
  } catch (e) {
    // A DB blip is neither proof of revocation nor authority to fail open. The
    // middleware maps null to a retryable 503, so native workers retain their
    // credential and retry without allowing an unchecked purpose token through.
    logger.warn({ err: e.message }, '[auth] device-sync revalidation DB error');
    return null;
  }
  const row = rows[0];
  if (!row) return false; // deactivated / wrong tenant → revoked (do NOT cache a negative)
  const live = Number(row.token_version) === Number(claims.ver);
  if (!live) return false;
  if (boundDeviceId) {
    try {
      if (!_mobileCredentialsTableSeen) {
        const ready = (await adminPool.query(
          "SELECT to_regclass('anvatrix.mobile_device_credentials') AS t"
        )).rows[0]?.t != null;
        if (!ready) return false;
        _mobileCredentialsTableSeen = true;
      }
      const enrolled = await adminPool.query(
        `SELECT capabilities FROM anvatrix.mobile_device_credentials
          WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
            AND status='active' AND token_version=$4 AND expires_at>now()
          LIMIT 1`,
        [claims.tid, userId, boundDeviceId, claims.ver]
      );
      const live = enrolled.rowCount > 0
        && capabilitiesAllowPurpose(enrolled.rows[0].capabilities, claims.purpose);
      if (live) _boundDeviceRevalidate.set(boundKey, { at: now });
      return live;
    } catch (e) {
      logger.warn({ err: e.message }, '[auth] bound-device revalidation DB error');
      return null;
    }
  }
  _deviceSyncRevalidate.set(userId, { ver: Number(row.token_version), at: now });
  return true;
}

// Day 101 — gate the call-sync collection routes (/v1/calls/sync, /heartbeat) + the recording-upload
// routes behind EITHER a normal short-lived access token (the foreground app) OR the long-lived
// device-sync token (the native background worker). Attaches the same req.auth shape so downstream
// (tenantContext, the owner-not-tracked block, RLS) behaves identically; req.auth.isDeviceSync flags
// the worker path. A device-sync token is additionally revalidated for revocation (see above).
async function callSyncAuth(req, res, next) {
  const token = bearer(req);
  if (!token) return res.status(401).json({ error: 'missing_token' });
  let claims;
  try {
    claims = verifyAccessToken(token);
  } catch {
    try {
      claims = verifyDeviceSyncToken(token);
      claims.__deviceSync = true;
    } catch {
      return res.status(401).json({ error: 'invalid_token' });
    }
  }
  // A device-sync token carries purpose='call_sync' — detect it whether it arrived via the
  // device-sync verify OR the access-token verify (which ignores `purpose`), so the revocation
  // check + isDeviceSync flag are reliable on either path. Normal access tokens skip the DB check.
  const isDeviceSync = claims.__deviceSync === true || claims.purpose === 'call_sync';
  if (isDeviceSync) {
    const live = await deviceSyncTokenLive(claims);
    if (live == null) return res.status(503).json({ error: 'token_validation_unavailable' });
    if (!live) return res.status(401).json({ error: 'token_revoked' });
  }
  req.auth = {
    userId: claims.sub,
    tenantId: claims.tid,
    branchId: claims.bid || null,
    role: claims.rol,
    name: claims.name,
    email: claims.email,
    tokenVersion: claims.ver,
    isDeviceSync,
    deviceInstallId: claims.did || null,
  };
  req.accessClaims = claims;
  res.set('Cache-Control', 'private, no-store'); // Day 204 — same rationale as authRequired
  tagRequestIdentity(req); // Day 201 — same attribution as authRequired
  next();
}

// ── GPStacking Phase 0 — the movement-tracking background-GPS upload token ──────────────────────────
// A LONG-LIVED, single-purpose token for the Android foreground-service movement collector, minted at
// POST /v1/movement/requests/:id/start. Same rationale as signDeviceSyncToken above: the collector
// uploads GPS point batches while the app may be backgrounded, and it must NOT ride the rotating refresh
// session (refreshing it concurrently with a warm foreground session trips reuse-detection → the user is
// logged out). So this token carries NO refresh/rotation and is SESSION-INDEPENDENT (of the LOGIN
// session). It is accepted ONLY by movementSyncAuth-gated routes (purpose check) and carries the exact
// movement-session id. Ingest requires that matching active row. Employee completion alone permits the
// same token to drain fixes recorded before ended_at for a bounded 24-hour window; force-stop, consent
// revoke, another session, and every other ended state remain hard-revoked. User-level revocation
// (deactivate / role-branch change / password reset all bump token_version) reuses deviceSyncTokenLive.
const MOVEMENT_TOKEN_TTL = '2d'; // covers one trip plus its bounded 24-hour employee-completion drain

function signMovementToken(user, sessionId, { deviceInstallId = null } = {}) {
  const payload = {
    tid: user.tenant_id,
    bid: user.branch_id || null,
    rol: user.role,
    ver: user.token_version,
    // The movement_sessions.id this token uploads for. The ingest route rejects once that session
    // leaves 'active' (complete / force-stop), so a stale token can never write to a NEW trip.
    mid: sessionId,
    purpose: 'movement_tracking',
  };
  if (deviceInstallId) payload.did = deviceInstallId;
  return jwt.sign(payload, config.jwt.tenantSecret, {
    subject: String(user.id),
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
    expiresIn: MOVEMENT_TOKEN_TTL,
  });
}

function verifyMovementToken(token) {
  const claims = jwt.verify(token, config.jwt.tenantSecret, {
    audience: config.jwt.tenantAudience,
    issuer: config.jwt.issuer,
  });
  if (claims.purpose !== 'movement_tracking') {
    const err = new Error('not_a_movement_token');
    err.code = 'wrong_purpose';
    throw err;
  }
  return claims;
}

// Gate the movement point-ingestion routes behind EITHER a normal access token (the foreground app) OR
// the long-lived movement token (the background collector). Mirrors callSyncAuth: same req.auth shape;
// req.auth.isMovementSync flags the collector path; a movement token is revalidated for USER-level
// revocation via deviceSyncTokenLive. The per-SESSION check ("this user has an active, non-force-stopped
// movement") is enforced in the ingest route, where req.db + RLS apply.
async function movementSyncAuth(req, res, next) {
  const token = bearer(req);
  if (!token) return res.status(401).json({ error: 'missing_token' });
  let claims;
  try {
    claims = verifyAccessToken(token);
  } catch {
    try {
      claims = verifyMovementToken(token);
      claims.__movementSync = true;
    } catch {
      return res.status(401).json({ error: 'invalid_token' });
    }
  }
  const isMovementSync = claims.__movementSync === true || claims.purpose === 'movement_tracking';
  if (isMovementSync) {
    const live = await deviceSyncTokenLive(claims);
    if (live == null) return res.status(503).json({ error: 'token_validation_unavailable' });
    if (!live) return res.status(401).json({ error: 'token_revoked' });
  }
  req.auth = {
    userId: claims.sub,
    tenantId: claims.tid,
    branchId: claims.bid || null,
    role: claims.rol,
    name: claims.name,
    email: claims.email,
    tokenVersion: claims.ver,
    isMovementSync,
    movementSessionId: claims.mid || null,
    deviceInstallId: claims.did || null,
  };
  req.accessClaims = claims;
  res.set('Cache-Control', 'private, no-store'); // Day 204 — same rationale as authRequired
  tagRequestIdentity(req); // Day 201 — same attribution as authRequired
  next();
}

// Restrict a route to specific tenant roles. Must run after authRequired.
function requireRole(...roles) {
  return (req, res, next) => {
    if (!req.auth) return res.status(401).json({ error: 'unauthenticated' });
    if (!roles.includes(req.auth.role)) {
      return res.status(403).json({ error: 'forbidden' });
    }
    next();
  };
}

module.exports = {
  signAccessToken,
  verifyAccessToken,
  signDeviceSyncToken,
  verifyDeviceSyncToken,
  signMovementToken,
  verifyMovementToken,
  authRequired,
  callSyncAuth,
  movementSyncAuth,
  invalidatePurposeTokenRevalidation,
  requireRole,
};
