'use strict';
// ============================================================================
// §7.6 Day 74 — pre-send WhatsApp compliance gate. canSendWhatsApp(db, {...}) → { allowed, reason,
// detail, customer }. Per the tenant's choice, ALL checks apply to every message (promo + txn):
//   do_not_contact → per-channel consent → consent expiry (if a TTL is set) → quiet hours → freq cap.
// Per-tenant config lives in tenants.settings (wa_*), defaulting to config.waCompliance. Reads via
// the passed `db` — use req.db so RLS scopes customers + customer_communications to the tenant.
// ============================================================================
const { config } = require('../config');
const { isPhoneSuppressed } = require('./consentManager');

const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

// Per-tenant override (tenants.settings JSONB) → falls back to the env-level config default.
function freqCap(s) {
  const n = Number.parseInt(s && s.wa_freq_cap_per_day, 10);
  return n >= 1 && n <= 1000 ? n : config.waCompliance.freqCapPerDay;
}
function consentTtlDays(s) {
  const n = Number.parseInt(s && s.wa_consent_ttl_days, 10);
  return n >= 0 ? n : config.waCompliance.consentTtlDays; // 0 = never expires
}
function quietWindow(s) {
  const start = s && TIME_RE.test(s.wa_quiet_start) ? s.wa_quiet_start : config.waCompliance.quietStart;
  const end = s && TIME_RE.test(s.wa_quiet_end) ? s.wa_quiet_end : config.waCompliance.quietEnd;
  return { start, end };
}

// The consent grant timestamp for a category, from the structured consent_status JSONB ONLY. The
// flat consent_logged_at is intentionally NOT a fallback — it's category-agnostic, so using it for a
// promo TTL check could apply a transactional grant's age. Null ⇒ unknown age ⇒ the TTL check is
// skipped (the consent boolean is the real gate).
function consentGrantedAt(customer, isPromo) {
  const cs = customer.consent_status || {};
  const cat = isPromo ? cs.marketing : cs.transactional;
  return (cat && cat.at) || null;
}

const QUIET_SQL = `SELECT CASE WHEN $1::time <= $2::time
                            THEN lt BETWEEN $1::time AND $2::time
                            ELSE (lt >= $1::time OR lt <= $2::time) END AS in_quiet
                     FROM (SELECT date_trunc('minute', now() AT TIME ZONE $3)::time AS lt) s`;

// Is "now" within the quiet window, in the tenant's timezone? An invalid tenant settings.timezone
// must not 500 the send — SAVEPOINT-isolate the AT-TIME-ZONE cast so a bad zone rolls back without
// aborting the request txn, then fall back to IST. (db is req.db — a transaction — here.)
async function quietNow(db, start, end, tz) {
  try {
    await db.query('SAVEPOINT wa_tz');
    const { rows } = await db.query(QUIET_SQL, [start, end, tz]);
    await db.query('RELEASE SAVEPOINT wa_tz');
    return rows[0].in_quiet === true;
  } catch (_) {
    try { await db.query('ROLLBACK TO SAVEPOINT wa_tz'); } catch (_) { /* txn already gone */ }
    const { rows } = await db.query(QUIET_SQL, [start, end, 'Asia/Kolkata']);
    return rows[0].in_quiet === true;
  }
}

// serviceReply (22-Aug-2026, AI agents; extended 23-Aug-2026 to templates): a reply to a message the
// customer JUST sent inside the open 24h service window. Quiet hours and the daily frequency cap exist
// for business-initiated traffic; answering a customer who is chatting right now is neither, so those
// two checks are skipped — for free-form text AND for a UTILITY/AUTHENTICATION template the agent sends
// as that same answer (otherwise a 2am question would get the plain-text reply but not the price list
// it asked for, which is a worse experience, not a safer one). A MARKETING template stays fully gated:
// promotional content is business-initiated even when it rides on a service reply.
// Suppression, do-not-contact, consent, consent expiry, the 24h window itself and the parental gate
// are never bypassed.
async function canSendWhatsApp(db, { tenantId, customerId, messageType, templateName, serviceReply = false }) {
  const isPromo = messageType === 'promo';

  const { rows } = await db.query(
    `SELECT id, name, phone_e164, do_not_contact,
            consent_whatsapp_promo, consent_whatsapp_txn, consent_logged_at, consent_status
       FROM anvatrix.customers
      WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
    [tenantId, customerId],
  );
  const customer = rows[0] || null;
  if (!customer) return { allowed: false, reason: 'customer_not_found', detail: null, customer: null };
  if (!customer.phone_e164) return { allowed: false, reason: 'no_phone', detail: null, customer };

  // 0) phone-level WhatsApp suppression (Day 78 D3) — a customer STOP is honored even after a
  // soft-delete + re-import (the new row carries the same phone). Guarded: no-ops pre-migration.
  if (await isPhoneSuppressed(db, tenantId, customer.phone_e164)) {
    return { allowed: false, reason: 'opted_out', detail: 'suppressed', customer };
  }

  // 1) global do-not-contact (applies to every channel + message type)
  if (customer.do_not_contact) return { allowed: false, reason: 'do_not_contact', detail: null, customer };

  // 2) per-channel consent for this message type
  const consented = isPromo ? customer.consent_whatsapp_promo : customer.consent_whatsapp_txn;
  if (!consented) return { allowed: false, reason: 'opted_out', detail: null, customer };

  // one tenant-config fetch for the remaining checks
  const { rows: tr } = await db.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId]);
  const settings = (tr[0] && tr[0].settings) || {};

  // 3) consent expiry — only when a TTL is configured AND we have a grant timestamp
  const ttl = consentTtlDays(settings);
  if (ttl > 0) {
    const at = consentGrantedAt(customer, isPromo);
    if (at) {
      const ageDays = (Date.now() - new Date(at).getTime()) / 86400000;
      if (ageDays > ttl) {
        return { allowed: false, reason: 'consent_expired', detail: `${Math.floor(ageDays)}d > ${ttl}d`, customer };
      }
    }
  }

  // 4) 24h service window — a FREE-FORM (non-template) WhatsApp send is only allowed within 24h of
  //    the customer's last INBOUND message (Meta's rule). An approved-template send (templateName)
  //    bypasses it. The window is DERIVED from customer_communications (no stored column).
  if (!templateName) {
    const { rows: wr } = await db.query(
      `SELECT 1 FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'inbound'
          AND created_at >= now() - INTERVAL '24 hours'
          AND COALESCE(metadata->>'type', '') NOT IN ('reaction', 'system', 'unsupported')
        LIMIT 1`,
      [tenantId, customerId],
    );
    if (!wr.length) {
      return { allowed: false, reason: 'whatsapp_window_expired', detail: null, customer };
    }
  }

  if (serviceReply && !isPromo) return { allowed: true, reason: null, detail: 'service_reply', customer };

  // 5) quiet hours — evaluated in the tenant's timezone (settings.timezone, default Asia/Kolkata).
  // The window wraps midnight when start > end (e.g. 21:00–09:00). Mirrors notifyPrefs.pushAllowed.
  const { start, end } = quietWindow(settings);
  const tz = typeof settings.timezone === 'string' && settings.timezone ? settings.timezone : 'Asia/Kolkata';
  if (await quietNow(db, start, end, tz)) {
    return { allowed: false, reason: 'quiet_hours', detail: `${start}-${end} ${tz}`, customer };
  }

  // 5) frequency cap — rolling 24h outbound WhatsApp (real attempts only; 'blocked' rows excluded)
  const cap = freqCap(settings);
  const { rows: cr } = await db.query(
    `SELECT COUNT(*)::int AS n
       FROM anvatrix.customer_communications
      WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'outbound'
        AND status IN ('queued','sent','delivered','read','failed')
        AND created_at >= now() - INTERVAL '24 hours'`,
    [tenantId, customerId],
  );
  if (cr[0].n >= cap) {
    return { allowed: false, reason: 'frequency_cap', detail: `${cr[0].n}/${cap} in 24h`, customer };
  }

  return { allowed: true, reason: null, detail: null, customer };
}

module.exports = { canSendWhatsApp, freqCap, consentTtlDays, quietWindow };
