'use strict';
// Day 179 hardening — the embed token is the SOLE credential for the public GET /v1/embed/:token endpoint
// and it rides in the URL PATH. Redact it before any request URL reaches a long-lived sink (pino access
// logs + Sentry), so a leaked log line / captured error never hands out a working, read-capable credential.
const EMBED_TOKEN_IN_URL = /(\/v1\/embed\/)[^/?#]+/g;

// Day 201 hardening — credentials also ride in QUERY STRINGS: the SSE stream auths with the live
// access JWT as ?token= (GET /v1/events — browser EventSource cannot set headers, by design), the
// email verify/reset links carry ?token=, and the OAuth callbacks carry ?code=/&state=. Before this,
// the pino access log + Sentry request URLs captured those verbatim — a leaked log line handed out a
// LIVE credential. Scrub the VALUE, keep the param name (logs stay debuggable).
const SENSITIVE_QUERY_PARAMS =
  /([?&](?:token|access_token|refresh_token|id_token|otp|code|state|client_secret|fb_exchange_token|signature|hub\.verify_token)=)[^&#]*/gi;

function redactUrl(url) {
  if (typeof url !== 'string') return url;
  return url
    .replace(EMBED_TOKEN_IN_URL, '$1[redacted]')
    .replace(SENSITIVE_QUERY_PARAMS, '$1[redacted]');
}

module.exports = { redactUrl, EMBED_TOKEN_IN_URL };
