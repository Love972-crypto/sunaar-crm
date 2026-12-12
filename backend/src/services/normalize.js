// ============================================================================
// Anvatrix AI CRM — lead ingest normalization (Finalblueprint §7.2)
// ============================================================================
// Pure, DB-free helpers that run at EVERY ingest point (manual form, Excel/CSV
// import, webhook, WhatsApp inbound) BEFORE dedup + insert. They produce the
// canonical values stored in customers.phone_e164 / customers.email_normalized,
// which the dedup tiers (§7.3) then match on.
//
// We require libphonenumber-js/max (NOT the default 'min' bundle): only /max
// ships the number-type patterns getType() needs to distinguish MOBILE /
// FIXED_LINE / TOLL_FREE. With the min bundle getType() returns undefined and
// both the TOLL_FREE reject and the is_mobile flag would silently break.

const { parsePhoneNumberFromString } = require('libphonenumber-js/max');

// Normalize a raw phone string to canonical E.164. Handles the messy real-world
// inputs §7.2 calls out: separators/spaces/dashes/parens, the international "00"
// prefix, the Indian STD leading "0", and the Excel float/scientific-notation
// artifacts that wreck a spreadsheet import. Returns { e164, type, is_mobile }
// or null when the input is empty / unparseable / invalid / toll-free.
function normalizePhone(raw, defaultRegion = 'IN') {
  if (raw === null || raw === undefined) return null;
  let s = String(raw).trim();
  if (s === '') return null;

  // Excel mangles long numbers into floats ("9876543210.0") or scientific
  // notation ("9.87654321e9"). Fix that FIRST — before stripping non-digits —
  // otherwise the "." is removed and "9876543210.0" becomes the corrupt 11-digit
  // "98765432100". (Blueprint §7.2 stripped first and checked after, which is a
  // no-op; we reorder so the artifact is actually handled.)
  const sign = s.startsWith('+') ? '+' : '';
  const body = sign ? s.slice(1) : s;
  if (/^\d+(\.\d+)?[eE][+-]?\d+$/.test(body) || /^\d+\.\d+$/.test(body)) {
    const n = Number(body);
    if (Number.isFinite(n)) s = sign + n.toFixed(0);
  }

  // Strip everything except digits and a single leading '+'.
  let cleaned = s.replace(/[^\d+]/g, '');
  cleaned = (cleaned.startsWith('+') ? '+' : '') + cleaned.replace(/\+/g, '');

  if (cleaned.startsWith('00')) cleaned = '+' + cleaned.slice(2);   // intl 00 → +
  if (/^0\d{10}$/.test(cleaned)) cleaned = cleaned.slice(1);        // strip Indian STD 0

  const parsed = parsePhoneNumberFromString(cleaned, defaultRegion);
  if (!parsed || !parsed.isValid()) return null;

  const type = parsed.getType() || null;
  if (type === 'TOLL_FREE') return null;                           // reject 1800 / 1860 / 8XX

  return {
    e164: parsed.number,                                           // e.g. +919876543210
    type,                                                          // MOBILE | FIXED_LINE | ...
    is_mobile: type === 'MOBILE' || type === 'FIXED_LINE_OR_MOBILE',
  };
}

// Normalize an email for dedup matching → customers.email_normalized. Always
// lowercase + trim. For Gmail (and googlemail.com, its alias) also strip the
// "+tag" subaddress and the dots in the local part, because Gmail ignores both —
// so "Jane.Doe+promo@googlemail.com" and "janedoe@gmail.com" are the SAME inbox
// and must dedupe together. Other providers are only lowercased/trimmed (we
// don't assume their dot/+tag semantics). Returns null if it isn't email-shaped.
function normalizeEmail(raw) {
  if (raw === null || raw === undefined) return null;
  const s = String(raw).trim().toLowerCase();
  const m = /^([^@\s]+)@([^@\s]+\.[^@\s]+)$/.exec(s);
  if (!m) return null;
  let local = m[1];
  let domain = m[2];
  if (domain === 'googlemail.com') domain = 'gmail.com';
  if (domain === 'gmail.com') {
    local = local.split('+')[0].replace(/\./g, '');
  }
  if (!local) return null;
  return `${local}@${domain}`;
}

module.exports = { normalizePhone, normalizeEmail };
