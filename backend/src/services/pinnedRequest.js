'use strict';
// ============================================================================
// Anti-DNS-rebinding HTTP for tenant-supplied URLs (audit 26-Aug-2026, P0-6).
//
// THE BUG: both AI paths validated a URL and then connected with `fetch`, which resolves the
// hostname AGAIN, independently:
//   • services/llm/ssrf.js assertSafeBaseUrl() → dns.lookup + screen → then llm/index.js fetch(url)
//   • services/aiKnowledge.js  assertPublicHttpsUrl(url)             → then fetch(url)
// A hostname that answers with a public address on the first lookup and a private one on the second
// reaches an internal service. The validation proves nothing about the socket that is actually opened.
//
// THE FIX: do not re-resolve. `node:https` accepts a `lookup` hook, so the connection is PINNED to an
// address that has already been screened — the exact pattern jobs/webhookDispatcher.js:141 and
// services/actionExecutor.js:427 already use for webhooks. `safeLookup` (actionExecutor) re-screens
// every candidate at connect time and hands the socket only a public one.
//
// TLS is unaffected: the URL keeps the original hostname, so SNI and certificate validation still use
// it — only the IP the socket dials is pinned. The `Host` header is likewise derived from the URL.
//
// Redirects are NEVER followed: node:https does not follow them, so a 3xx can never bounce an
// already-validated request to an internal host. Callers decide what a 3xx means.
//
// Self-hosted deployments (AI_ALLOW_PRIVATE_LLM_HOSTS=true) deliberately point at a private model
// server, so screening is skipped there — but only when that flag is on, never on the SaaS VPS.
// ============================================================================
const https = require('node:https');
const http = require('node:http');
const { safeLookup } = require('./actionExecutor');

class PinnedRequestError extends Error {
  constructor(message, code) {
    super(message);
    this.code = code;
  }
}

/**
 * One request over a connection pinned to a pre-screened address.
 *
 * @param {string} url
 * @param {object} opts
 * @param {string}  [opts.method='POST']
 * @param {object}  [opts.headers]
 * @param {string}  [opts.body]           already-serialised body
 * @param {number}  opts.timeoutMs        covers the response BODY too, not just the headers
 * @param {number}  opts.maxBytes         hard cap; a larger body aborts with `response_too_large`
 * @param {boolean} [opts.allowPrivate]   skip screening (self-hosted only) and permit http://
 * @returns {Promise<{status:number, headers:object, body:Buffer, text:string}>}
 *   `body` is the raw bytes - a URL may serve a PDF/DOCX, and decoding those as utf8 would
 *   corrupt them. `text` is the utf8 view, which is what the JSON API callers want.
 */
function pinnedRequest(url, {
  method = 'POST', headers = {}, body, timeoutMs, maxBytes, allowPrivate = false,
} = {}) {
  return new Promise((resolve, reject) => {
    let u;
    try { u = new URL(url); } catch { return reject(new PinnedRequestError('invalid url', 'invalid_url')); }
    // http:// is reachable ONLY in the self-hosted mode that also allows private hosts; the callers
    // screen the scheme before this, so this is a defence-in-depth stop, not the primary gate.
    if (u.protocol !== 'https:' && !(allowPrivate && u.protocol === 'http:')) {
      return reject(new PinnedRequestError('must be https', 'must_be_https'));
    }
    const mod = u.protocol === 'http:' ? http : https;

    let settled = false;
    let timer = null;
    const finish = (fn, arg) => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      fn(arg);
    };

    // `fetch` did two things node:https does not, and both must be reproduced or the switch to a
    // pinned socket would change the bytes on the wire:
    //
    //   1. content-length. Without it node falls back to `Transfer-Encoding: chunked`, which some
    //      provider gateways reject outright with a 4xx that looks like a bad request.
    //   2. accept-encoding. fetch advertises gzip and TRANSPARENTLY decompresses; node:https does
    //      neither, so a server that compressed anyway would hand us bytes we would then try to
    //      parse as JSON or extract text from. Asking for `identity` makes that impossible.
    const payload = body === undefined || body === null
      ? null
      : (Buffer.isBuffer(body) ? body : Buffer.from(String(body), 'utf8'));
    const hasHeader = (name) => Object.keys(headers).some((k) => k.toLowerCase() === name);
    const outHeaders = { ...headers };
    if (!hasHeader('accept-encoding')) outHeaders['accept-encoding'] = 'identity';
    if (payload && !hasHeader('content-length')) outHeaders['content-length'] = String(payload.length);

    let req;
    try {
      req = mod.request(url, {
        method,
        headers: outHeaders,
        // The whole point: connect to an address that was screened, instead of resolving again.
        // In self-hosted mode a private address is the intended target, so use the default resolver.
        ...(allowPrivate ? {} : { lookup: safeLookup }),
      }, (res) => {
        const chunks = [];
        let total = 0;
        res.on('data', (chunk) => {
          total += chunk.length;
          if (maxBytes && total > maxBytes) {
            res.destroy();
            req.destroy();
            return finish(reject, new PinnedRequestError('response too large', 'response_too_large'));
          }
          chunks.push(chunk);
          return undefined;
        });
        res.on('end', () => {
          const out = {};
          for (const [k, v] of Object.entries(res.headers || {})) {
            out[String(k).toLowerCase()] = Array.isArray(v) ? v.join(', ') : v;
          }
          const buffer = Buffer.concat(chunks);
          finish(resolve, {
            status: res.statusCode || 0,
            headers: out,
            body: buffer,
            text: buffer.toString('utf8'),
          });
        });
        res.on('error', (e) => finish(reject, e));
      });
    } catch (e) {
      return finish(reject, e);
    }

    // One deadline for the WHOLE exchange. `req.timeout` only covers socket inactivity, so a server
    // that trickles one byte at a time would otherwise hold the worker open indefinitely.
    if (timeoutMs) {
      timer = setTimeout(() => {
        req.destroy(new PinnedRequestError('request timed out', 'timeout'));
      }, timeoutMs);
      req.setTimeout(timeoutMs, () => req.destroy(new PinnedRequestError('request timed out', 'timeout')));
    }
    req.on('error', (e) => finish(reject, e));
    if (payload) req.write(payload);
    req.end();
    return undefined;
  });
}

module.exports = { pinnedRequest, PinnedRequestError };
