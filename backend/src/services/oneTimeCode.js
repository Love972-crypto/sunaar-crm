'use strict';
// Day 181 — one-time code store for the SSO token hand-off. After the ACS validates the SAML assertion
// and issues Anvatrix tokens, it stashes them under a short random code and redirects the client to a page
// that exchanges the code for the tokens — so tokens NEVER ride a URL / referer / browser history.
// Single-use + short TTL (the redirect + exchange happen immediately).
const crypto = require('crypto');

const TTL_MS = 2 * 60 * 1000; // 2 minutes
const _store = new Map(); // code → { at, payload }

function _sweep() {
  const now = Date.now();
  for (const [code, rec] of _store) {
    if (now - rec.at > TTL_MS) _store.delete(code);
  }
}

function mint(payload) {
  _sweep(); // opportunistic — bounds the Map on a forever-running process
  const code = crypto.randomBytes(24).toString('base64url'); // 192-bit
  _store.set(code, { at: Date.now(), payload });
  return code;
}

function consume(code) {
  const rec = _store.get(String(code || ''));
  if (!rec) return null;
  _store.delete(code); // single-use — a code works exactly once
  if (Date.now() - rec.at > TTL_MS) return null;
  return rec.payload;
}

module.exports = { mint, consume, TTL_MS };
