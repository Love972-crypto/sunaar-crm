'use strict';
// ============================================================================
// Day 78 T2 — bulk CONSENT import (§10.3 DPDP). A SEPARATE applier from the
// customer importer: it MATCHES existing customers by phone and UPDATEs consent only.
// It NEVER inserts a customer (so the existing import undo — which deletes by
// import_run_id — can never touch a consent run; consent rows carry no import_run_id
// and the run's undo_token stays NULL → "not_undoable").
//
// DPDP guardrails (this RECORDS pre-existing consent — it must never MANUFACTURE it):
//   • an opt-IN row REQUIRES a proof_url (https) AND a historical consented_at;
//     consented_at (not now()) is written into consent_status[cat].at — a now()
//     timestamp would be a fabricated consent date.
//   • per-row partial failure: an unmatched / invalid row is an error row (surfaced
//     in errors.csv), never a silent skip and never a customer create.
// ============================================================================

const { normalizePhone } = require('./normalize');
const { parseDate } = require('./importApply');
const consentManager = require('./consentManager');

// Mapping targets offered in the wizard for a consent import (channel = the 4 user-settable
// channels, mirroring customers.createSchema; *_txn is service/implied and not bulk-settable).
const CONSENT_FIELD_TARGETS = [
  { field: 'phone', label: 'Phone', required: true },
  { field: 'consented_at', label: 'Consent date (when consent was given)', date: true },
  { field: 'proof_url', label: 'Consent proof URL (https)' },
  { field: 'whatsapp_promo', label: 'WhatsApp marketing consent', bool: true },
  { field: 'sms_promo', label: 'SMS marketing consent', bool: true },
  { field: 'email_promo', label: 'Email marketing consent', bool: true },
  { field: 'call', label: 'Call consent', bool: true },
];
const CHANNEL_FIELDS = new Set(['whatsapp_promo', 'sms_promo', 'email_promo', 'call']);

const CONSENT_ALIASES = {
  phone: ['phone', 'mobile', 'mobile no', 'mobile number', 'phone number', 'whatsapp', 'whatsapp no', 'number', 'contact', 'contact no'],
  consented_at: ['consent date', 'consented at', 'consent given', 'consent on', 'date of consent', 'opt in date', 'optin date'],
  proof_url: ['proof', 'proof url', 'consent proof', 'consent proof url', 'evidence', 'evidence url', 'proof link'],
  whatsapp_promo: ['whatsapp promo', 'whatsapp marketing', 'whatsapp consent', 'wa promo', 'wa marketing'],
  sms_promo: ['sms promo', 'sms marketing', 'sms consent'],
  email_promo: ['email promo', 'email marketing', 'email consent'],
  call: ['call', 'call consent', 'voice', 'voice consent', 'phone consent'],
};
const _norm = (h) => String(h || '').toLowerCase().replace(/[._/\\-]+/g, ' ').replace(/[^a-z0-9 ]+/g, '').replace(/\s+/g, ' ').trim();
function suggestConsentMapping(headers) {
  const out = {};
  const used = new Set();
  for (const header of headers) {
    const n = _norm(header);
    if (!n) continue;
    for (const [field, aliases] of Object.entries(CONSENT_ALIASES)) {
      if (used.has(field)) continue;
      if (aliases.includes(n)) { out[header] = field; used.add(field); break; }
    }
  }
  return out;
}

const TRUE_SET = new Set(['1', 'true', 't', 'yes', 'y', 'granted', 'opted in', 'opted_in', 'optin', 'on']);
const FALSE_SET = new Set(['0', 'false', 'f', 'no', 'n', 'withdrawn', 'opted out', 'opted_out', 'optout', 'off']);
function coerceBool(raw) {
  const s = String(raw).trim().toLowerCase();
  if (TRUE_SET.has(s)) return true;
  if (FALSE_SET.has(s)) return false;
  return null; // unrecognized → row error
}
const isHttpsUrl = (s) => typeof s === 'string' && /^https:\/\/.+/i.test(s.trim());

// One data row → { phone, proof_url, consented_at(ISO|null), channels:{ch:bool}, badValues:[] }.
function buildConsentRow(headers, row, mapping, dateFormats = {}) {
  const out = { channels: {}, badValues: [] };
  headers.forEach((header, i) => {
    const field = mapping[header];
    if (!field) return;
    const raw = row[i] == null ? '' : String(row[i]).trim();
    if (raw === '') return;
    if (field === 'phone') { out.phone = raw; return; }
    if (field === 'proof_url') { out.proof_url = raw; return; }
    if (field === 'consented_at') { out.consented_at = parseDate(raw, dateFormats[header] || 'DMY'); return; }
    if (CHANNEL_FIELDS.has(field)) {
      const b = coerceBool(raw);
      if (b === null) out.badValues.push(field);
      else out.channels[field] = b;
    }
  });
  return out;
}

// Apply ONE consent row. Matches an existing customer by phone (never inserts). All-or-nothing
// per row (validate every channel's requirements before applying any). Returns:
//   { matched:true, applied:N }                      — success
//   { matched:false, error }                         — phone unresolved / no customer / no fields
//   { matched:true, applied:0, error }               — matched but DPDP-invalid (proof/date missing)
async function applyConsentRow(db, ctx, fields) {
  const { tenantId, changedBy, ip = null, userAgent = null } = ctx;
  if (fields.badValues && fields.badValues.length) {
    return { matched: false, error: `invalid_consent_value: ${fields.badValues.join(',')}` };
  }
  const channels = Object.keys(fields.channels);
  if (!channels.length) return { matched: false, error: 'no_consent_fields' };

  const phone = normalizePhone(fields.phone || '');
  if (!phone || !phone.e164) return { matched: false, error: 'unresolvable_phone' };

  const { rows } = await db.query(
    `SELECT id FROM anvatrix.customers
      WHERE tenant_id = $1 AND phone_e164 = $2 AND deleted_at IS NULL
      ORDER BY created_at ASC LIMIT 1`,
    [tenantId, phone.e164],
  );
  if (!rows.length) return { matched: false, error: 'customer_not_found' };
  const customerId = rows[0].id;

  // DPDP pre-validation (all-or-nothing): an opt-IN must carry proof + a historical date.
  for (const ch of channels) {
    if (fields.channels[ch]) {
      if (!isHttpsUrl(fields.proof_url)) return { matched: true, applied: 0, error: 'missing_or_invalid_proof_url' };
      if (!fields.consented_at) return { matched: true, applied: 0, error: 'missing_consented_at' };
    }
  }

  let applied = 0;
  for (const ch of channels) {
    // eslint-disable-next-line no-await-in-loop
    await consentManager.applyConsent(db, {
      tenantId, customerId, channel: ch, granted: fields.channels[ch], source: 'bulk_import',
      effectiveAt: fields.consented_at || null, proofUrl: fields.proof_url || null,
      ip, userAgent, changedBy,
    });
    applied += 1;
  }
  return { matched: true, applied };
}

module.exports = {
  CONSENT_FIELD_TARGETS, CHANNEL_FIELDS, suggestConsentMapping,
  coerceBool, isHttpsUrl, buildConsentRow, applyConsentRow,
};
