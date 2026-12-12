'use strict';
// ============================================================================
// Email suppression (Day 106 · T5) — PLATFORM-LEVEL, RLS-FREE.
//
// A Resend bounce/complaint webhook records a dead/abusive address here; mail.send()
// checks it BEFORE dispatching and skips a suppressed address. Keyed on the LOWERCASED
// email (a hard bounce is a GLOBAL fact about an address, not per-tenant). adminPool
// ONLY — both the webhook and the pre-send gate run with NO tenant context, exactly like
// emailMarketingAllowed()/tenants. The table is deliberately kept OUT of db/rls.sql.
//
//   kind 'hard_bounce' → address is dead → suppress ALL mail (incl. OTP/invoice/reset).
//   kind 'complaint'   → spam report     → suppress MARKETING only (NEVER security/billing).
//
// The two kinds have OPPOSITE blast radii on purpose: a spam-complaint on a marketing drip
// must never lock a paying admin out of their own OTP, and a dead address must not keep
// receiving invoices forever. (Reviewed risk: hard_bounce/complaint conflation = lockout.)
//
// A tiny in-process cache (5-min TTL) keeps the OTP hot path off a per-send DB round-trip.
// The set is small and changes slowly, so staleness is acceptable; the admin "remove"
// action and every fresh webhook bust the cache for that address.
// ============================================================================
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');

const CACHE_TTL_MS = 5 * 60 * 1000;
const _cache = new Map(); // normEmail -> { kinds: string[], at: epochMs }

function normEmail(email) {
  return String(email || '').trim().toLowerCase();
}

// Pure decision: given the suppression kinds active for an address, should we block THIS send?
// Transactional (marketing=false) is blocked ONLY by a hard_bounce. Marketing is blocked by either.
// Exported for unit testing the scoping invariant without a DB.
function decideSuppressed(kinds, marketing) {
  if (!Array.isArray(kinds) || !kinds.length) return false;
  if (kinds.includes('hard_bounce')) return true;
  return Boolean(marketing) && kinds.includes('complaint');
}

async function _kindsFor(email) {
  const key = normEmail(email);
  if (!key) return [];
  const hit = _cache.get(key);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.kinds;
  const { rows } = await adminPool.query(
    'SELECT kind FROM anvatrix.email_suppression WHERE email = $1',
    [key],
  );
  const kinds = rows.map((r) => r.kind);
  _cache.set(key, { kinds, at: Date.now() });
  return kinds;
}

// Pre-send gate. `marketing` = true for the marketing senders (welcome/check-in/feature-highlight).
//   TRANSACTIONAL (marketing=false): FAILS OPEN on a DB error — a DB blip must NEVER silence an
//     OTP/reset/invoice (a dead address just bounces, which is acceptable; a blocked login is not).
//   MARKETING (marketing=true): FAILS CLOSED (mirrors emailMarketingAllowed) — better to skip a
//     promo than to mail a known complainer.
// Skipped entirely under isTest so the 64-file suite never touches the DB on a send.
async function isSuppressed(email, { marketing = false } = {}) {
  if (config.isTest) return false;
  try {
    return decideSuppressed(await _kindsFor(email), marketing);
  } catch (e) {
    logger.warn({ err: e.message, marketing }, '[mail] suppression check failed');
    return Boolean(marketing); // marketing fails CLOSED, transactional fails OPEN
  }
}

// Upsert a suppression — called by the Resend webhook INSIDE its transaction (pass that client).
// Idempotent: a re-bounce refreshes last_event_at; a hard_bounce is NEVER downgraded to a complaint.
async function record(client, { email, kind, reason, resendEmailId }) {
  const key = normEmail(email);
  if (!key || !kind) return;
  await client.query(
    `INSERT INTO anvatrix.email_suppression (email, kind, reason, resend_email_id, suppressed_at, last_event_at)
       VALUES ($1, $2, $3, $4, now(), now())
     ON CONFLICT (email) DO UPDATE
       SET last_event_at   = now(),
           reason          = EXCLUDED.reason,
           resend_email_id = COALESCE(EXCLUDED.resend_email_id, anvatrix.email_suppression.resend_email_id),
           kind            = CASE WHEN anvatrix.email_suppression.kind = 'hard_bounce'
                                  THEN 'hard_bounce' ELSE EXCLUDED.kind END`,
    [key, kind, reason || null, resendEmailId || null],
  );
  _cache.delete(key); // bust the cache so the new state is honoured on the very next send
}

function bustCache(email) {
  _cache.delete(normEmail(email));
}

// Test-only: clear the whole cache between cases.
function _resetCache() {
  _cache.clear();
}

module.exports = { isSuppressed, decideSuppressed, record, bustCache, normEmail, _resetCache };
