'use strict';
// ============================================================================
// Per-tenant in-memory rate limiter (Day 67 · §7.12.2) — the fair, plan-stamped
// throttle that sits on the whole /v1 surface. The global IP limiter in server.js
// is only a coarse anti-DDoS floor; THIS bucket throttles each tenant to its
// subscription plan's `rate_per_min` (free 60 / starter 300 / growth 1000 /
// enterprise 5000), keyed per tenant so one tenant's burst never starves another.
//
// 🔴 Single-process safe. express-rate-limit's default MemoryStore holds the counters
// in this one Node process — CORRECT for V1 (no peers to diverge from). Swap
// MemoryStore → rate-limit-redis + Upstash ONLY before a 2nd app instance.
//
// Why this middleware soft-decodes the JWT itself: there is NO blanket auth on /v1 —
// every router declares its own per-route authRequired (server.js). So at the /v1 mount
// point req.auth does not exist yet. We verify the Bearer token here purely to derive the
// tenant id for the bucket key; we do NOT gate on it. An unauth / bad-token request is
// SKIPPED (the per-route authRequired will 401 it properly, and the IP floor covers abuse).
//
// FAIL-OPEN throughout: a token that won't verify → no per-tenant key → skip. A cap lookup
// error → the Enterprise ceiling. A limiter-backend failure must NEVER 429 or 500 a real user.
//
// express-rate-limit v7 contract: keyGenerator / max / skip / handler must be SYNC, so we
// resolve the async cap FIRST (await getTenantRpm) and stash everything on req, then call the
// pre-built limiter. standardHeaders:true emits the draft-6 `RateLimit-*` headers (incl.
// RateLimit-Remaining) and an automatic Retry-After on a 429; legacyHeaders:false drops the
// stale X-RateLimit-* set.
const rateLimit = require('express-rate-limit');

const { config } = require('../config');
const logger = require('../logger');
const { verifyAccessToken } = require('../middleware/auth');
const { getTenantRpm, HIGH_DEFAULT } = require('../services/planRateCache');

// Verify the `Authorization: Bearer <jwt>` access token and return its `tid` (tenant id)
// claim, or null on ANY failure (no header, malformed, bad signature, expired, wrong
// aud/iss). NEVER throws — an invalid token here just means "no per-tenant key"; the route's
// own authRequired is what actually rejects it with a 401. Reuses auth.js's verifyAccessToken
// (the single HMAC-verify helper) — we do NOT re-implement token parsing/crypto here.
function softDecodeTid(req) {
  try {
    const h = req.headers.authorization || '';
    const m = /^Bearer\s+(.+)$/i.exec(h);
    if (!m) return null;
    const claims = verifyAccessToken(m[1]);
    return claims && claims.tid ? claims.tid : null;
  } catch {
    return null;
  }
}

// The actual limiter. All its callbacks read pre-resolved fields off req (set by the wrapper
// below) so they stay synchronous, as express-rate-limit v7 requires.
const limiter = rateLimit({
  windowMs: 60_000,
  // The tenant's plan ceiling, resolved in the wrapper. The `|| HIGH_DEFAULT` is a final
  // belt: even if req.tenantRpm were somehow unset, we cap high (fail-open), never undefined.
  max: (req) => req.tenantRpm || HIGH_DEFAULT,
  keyGenerator: (req) => req.rlKey,
  standardHeaders: true, // draft-6 RateLimit-* (incl. RateLimit-Remaining) + auto Retry-After
  legacyHeaders: false,
  // Skip = the wrapper decided this request isn't per-tenant throttled (public route, unauth,
  // or the test suite). Returning true makes express-rate-limit a pass-through (no count, no key).
  skip: (req) => req.rlSkip,
  handler: (req, res) => {
    (req.log || logger).warn({ tenant_id: req.rlTid, path: req.path }, 'rate_limited_429');
    res.status(429).json({ error: 'rate_limited' });
  },
});

// The mounted middleware: resolve the per-tenant cap asynchronously, then delegate to the
// synchronous limiter. Self-skips the public unsubscribe route, unauth requests, and the suite.
module.exports = async function tenantRateLimit(req, res, next) {
  // PUBLIC + UNAUTHENTICATED routes that carry no JWT and must never be throttled per-tenant:
  //  • /unsubscribe — hit straight from email clients (RFC-8058 List-Unsubscribe-POST).
  //  • /webhooks/*  — provider callbacks (WhatsApp/Meta, Day-106 Resend); signature-verified, no
  //    Bearer. Explicit (not relying on the incidental no-Bearer skip below) so future auth-by-IP
  //    hardening can't suddenly throttle a provider's event burst.
  if (req.path.startsWith('/unsubscribe') || req.path.startsWith('/webhooks/')) {
    req.rlSkip = true;
    return next();
  }
  // Derive the tenant from the Bearer token. No tenant (unauth / bad token) → skip: the IP floor
  // covers abuse and the per-route authRequired will 401 it. config.isTest → suite bypass (the
  // 560-test suite shares 127.0.0.1 and must not trip the limiter).
  const tid = softDecodeTid(req);
  if (!tid || config.isTest) {
    req.rlSkip = true;
    return next();
  }
  // FAIL-OPEN: a cap-lookup error must never 429/500 — fall back to the Enterprise ceiling.
  try {
    req.tenantRpm = await getTenantRpm(tid);
  } catch {
    req.tenantRpm = HIGH_DEFAULT;
  }
  req.rlKey = `t:${tid}`;
  req.rlTid = tid;
  req.rlSkip = false;
  return limiter(req, res, next);
};
