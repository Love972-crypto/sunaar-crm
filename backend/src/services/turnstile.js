'use strict';
// ============================================================================
// Cloudflare Turnstile server-side verification (Day 113 website form spam control).
// The widget on the tenant's page mints a token; we POST it to Cloudflare siteverify with the
// secret. If TURNSTILE_SECRET is UNSET, verification is SKIPPED (returns ok) so internal/test forms
// still work — production sets the secret to actually gate bot spam. Bounded by an AbortController.
// ============================================================================
const { config } = require('../config');

const SITEVERIFY_URL = 'https://challenges.cloudflare.com/turnstile/v0/siteverify';

// Returns { ok:boolean, skipped?:boolean, error?:any }. Never throws (a verify failure must not 500
// the public endpoint — the caller treats !ok as a clean 400 captcha rejection).
async function verifyTurnstile(token, remoteIp) {
  const secret = config.turnstile && config.turnstile.secret;
  if (!secret) return { ok: true, skipped: true }; // not configured → don't block (dev/test/internal)
  if (!token) return { ok: false, error: 'missing_token' };

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), (config.bsp && config.bsp.sendTimeoutMs) || 5000);
  try {
    const body = new URLSearchParams();
    body.set('secret', secret);
    body.set('response', String(token));
    if (remoteIp) body.set('remoteip', String(remoteIp));
    const res = await fetch(SITEVERIFY_URL, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
      signal: ctrl.signal,
    });
    const data = await res.json().catch(() => ({}));
    return { ok: data && data.success === true, error: data && data['error-codes'] };
  } catch (e) {
    return { ok: false, error: e.message };
  } finally {
    clearTimeout(timer);
  }
}

module.exports = { verifyTurnstile };
