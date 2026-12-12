'use strict';
// ============================================================================
// Outbound webhook HMAC signing (Day 133 · Sprint 27 · W27). A Stripe-style signed header:
//
//     Anvatrix-Signature: t=<unixSeconds>,v1=<hex HMAC-SHA256>
//
// where v1 = HMAC-SHA256(secret, `${t}.${rawBody}`). The TIMESTAMP is folded INTO the MAC
// (not just the body), so a receiver that pins a tolerance window can reject a captured-and-
// replayed delivery. The tenant verifies by recomputing the MAC over `${t}.${rawBody}` with
// their shared secret and timing-safe comparing the v1 hex — see verify() (also the test oracle).
//
// Mirrors the codebase's existing HMAC-SHA256 verify pattern (services/leadWebhook.js,
// services/whatsapp.js) — crypto.createHmac + crypto.timingSafeEqual, no external lib — but
// PRODUCES the signature (outbound) and adds the t= replay guard the inbound paths don't need.
// ============================================================================
const crypto = require('node:crypto');

// The HTTP header carrying the signature on every outbound delivery.
const HEADER = 'Anvatrix-Signature';

function nowSeconds() {
  return Math.floor(Date.now() / 1000);
}

// Build the signed payload string the MAC is computed over: "<t>.<rawBody>".
function signedPayload(timestampSec, rawBody) {
  return `${timestampSec}.${rawBody == null ? '' : rawBody}`;
}

// Produce the "t=<ts>,v1=<hex>" header value for a secret + raw body string.
// timestampSec defaults to the current unix second.
function signature(secret, rawBody, timestampSec = nowSeconds()) {
  const mac = crypto.createHmac('sha256', secret).update(signedPayload(timestampSec, rawBody)).digest('hex');
  return `t=${timestampSec},v1=${mac}`;
}

// Parse a "t=...,v1=..." header into { t: <number>, v1: <hex> }, or null if malformed.
function parseHeader(header) {
  if (!header || typeof header !== 'string') return null;
  let t = null;
  let v1 = null;
  for (const part of header.split(',')) {
    const eq = part.indexOf('=');
    if (eq < 0) continue;
    const k = part.slice(0, eq).trim();
    const v = part.slice(eq + 1).trim();
    if (k === 't') t = v;
    else if (k === 'v1') v1 = v;
  }
  if (!t || !v1) return null;
  const ts = Number(t);
  if (!Number.isFinite(ts)) return null;
  return { t: ts, v1 };
}

// Timing-safe verification for a RECEIVER (and the unit tests). Rejects a stale/early timestamp
// (|now - t| > toleranceSec) and any MAC mismatch. nowSec is injectable for deterministic tests.
function verify(secret, header, rawBody, { toleranceSec = 300, nowSec = nowSeconds() } = {}) {
  if (!secret) return false;
  const parsed = parseHeader(header);
  if (!parsed) return false;
  if (!Number.isFinite(toleranceSec) || Math.abs(nowSec - parsed.t) > toleranceSec) return false;
  const expected = crypto.createHmac('sha256', secret).update(signedPayload(parsed.t, rawBody)).digest('hex');
  const a = Buffer.from(parsed.v1, 'hex');
  const b = Buffer.from(expected, 'hex');
  if (a.length === 0 || a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

module.exports = { HEADER, signature, parseHeader, verify, signedPayload, nowSeconds };
