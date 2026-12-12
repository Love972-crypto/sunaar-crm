'use strict';
// ============================================================================
// "Did the request actually leave this process?" — one answer, shared by every outbound client
// (23-Aug-2026).
//
// It decides whether a failed send may be retried. Get it wrong in one direction and a customer is
// messaged twice; get it wrong in the other and their message is never answered at all. bspClient
// (WhatsApp) has had this classification since Day 108; metaGraph (Messenger / Instagram) treated
// EVERY rejection as "may already have been delivered", so a DNS blip or a refused connection —
// which provably sent nothing — dead-lettered the reply instead of retrying it. The two copies must
// never drift, so there is only one.
// ============================================================================

// Reject codes that prove the request NEVER left this process — safe to retry. Anything else (a
// reset/broken pipe mid-flight, an unrecognised cause) is treated as "may already have been sent".
const PRE_CONNECT_CODES = new Set([
  'ENOTFOUND', 'EAI_AGAIN', 'ECONNREFUSED', 'EHOSTUNREACH', 'ENETUNREACH', 'UND_ERR_CONNECT_TIMEOUT',
  'CERT_HAS_EXPIRED', 'DEPTH_ZERO_SELF_SIGNED_CERT', 'ERR_TLS_CERT_ALTNAME_INVALID', 'EPROTO',
  'ERR_SSL_WRONG_VERSION_NUMBER', 'SELF_SIGNED_CERT_IN_CHAIN', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE',
  'ERR_TLS_HANDSHAKE_TIMEOUT',
]);

// undici nests the real failure under .cause, and uses AggregateError.errors when every
// happy-eyeballs attempt failed.
function causeCodes(err) {
  const out = [];
  const seen = new Set();
  const walk = (e) => {
    if (!e || typeof e !== 'object' || seen.has(e)) return;
    seen.add(e);
    if (typeof e.code === 'string') out.push(e.code);
    if (Array.isArray(e.errors)) e.errors.forEach(walk);
    walk(e.cause);
  };
  walk(err);
  return out;
}

// TRUE only when every reason we can read is a connect-phase failure. An unreadable cause is
// deliberately not proof of anything.
function neverSent(err) {
  const codes = causeCodes(err);
  return codes.length > 0 && codes.every((c) => PRE_CONNECT_CODES.has(c));
}

module.exports = { PRE_CONNECT_CODES, causeCodes, neverSent };
