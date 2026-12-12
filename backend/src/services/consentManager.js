'use strict';
// ============================================================================
// Day 78 §10.3 — consentManager: the SINGLE writer that keeps all 3 consent layers
// consistent, in the CALLER's transaction (no BEGIN/COMMIT here — req.db / the webhook
// client owns the txn boundary):
//   (1) the 7 flat boolean columns      — the LIVE pre-send gate (whatsappPolicy.js reads these)
//   (2) consent_status JSONB, EXACTLY 2 keys {marketing, transactional} — the TTL/expiry source
//       (whatsappPolicy.consentGrantedAt reads ONLY these 2 keys — NEVER restructure to 7 keys)
//   (3) consent_audit_log                — per-change audit (T4) + ConsentManagerPage timestamps
//
// Channel→category map: *_promo → marketing ; *_txn / call → transactional.
// `granted` is ALWAYS the permissive direction (true = opted-in / contactable) so the route's
// RBAC gate is uniform: granting requires admin; withdrawing is open to every scoped role.
// `do_not_contact` is its own column (no consent_status category): granted=true ⇒ contactable.
// ============================================================================

const CONSENT_CHANNELS = [
  'whatsapp_promo', 'whatsapp_txn', 'sms_promo', 'sms_txn', 'email_promo', 'email_txn', 'call',
];
const CHANNEL_COL = {
  whatsapp_promo: 'consent_whatsapp_promo', whatsapp_txn: 'consent_whatsapp_txn',
  sms_promo: 'consent_sms_promo', sms_txn: 'consent_sms_txn',
  email_promo: 'consent_email_promo', email_txn: 'consent_email_txn', call: 'consent_call',
};
const categoryOf = (ch) => (ch.endsWith('_promo') ? 'marketing' : 'transactional');

// to_regclass latches (never cache a MISS): a pre-migration env no-ops the audit/suppression
// writes instead of 500ing, mirroring slaColumnsReady() in routes/customers.js. Once the table
// exists the latch sticks true forever (DDL is one-way).
let _auditReady = false;
async function auditReady(db) {
  if (_auditReady) return true;
  try {
    const r = await db.query("SELECT to_regclass('anvatrix.consent_audit_log') AS t");
    if (r.rows[0] && r.rows[0].t) _auditReady = true;
  } catch (_) { /* never cache a miss */ }
  return _auditReady;
}
let _supprReady = false;
async function suppressionReady(db) {
  if (_supprReady) return true;
  try {
    const r = await db.query("SELECT to_regclass('anvatrix.whatsapp_phone_suppressions') AS t");
    if (r.rows[0] && r.rows[0].t) _supprReady = true;
  } catch (_) { /* never cache a miss */ }
  return _supprReady;
}
// The T5 reminder-claim column ships in the same Day-78 migration. Until it exists, applyConsent
// must NOT reference it (else a 42703 would 500 a normal create/edit pre-migration). Latch like the
// slaColumnsReady() pattern in routes/customers.js — cache only a confirmed true.
let _remReady = false;
async function reminderColumnReady(db) {
  if (_remReady) return true;
  try {
    const r = await db.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'customers'
          AND column_name = 'consent_reminder_sent_at' LIMIT 1`,
    );
    if (r.rowCount > 0) _remReady = true;
  } catch (_) { /* never cache a miss */ }
  return _remReady;
}

// Append ONE consent_audit_log row (guarded — silently no-ops pre-migration).
async function writeAudit(db, row) {
  if (!(await auditReady(db))) return;
  await db.query(
    `INSERT INTO anvatrix.consent_audit_log
       (tenant_id, customer_id, phone_e164, channel, action, source, effective_at,
        proof_url, ip, user_agent, changed_by, external_id)
     VALUES ($1,$2,$3,$4::anvatrix.consent_channel,$5,$6,COALESCE($7::timestamptz, now()),
             $8,$9,$10,$11,$12)`,
    [row.tenantId, row.customerId || null, row.phoneE164 || null, row.channel || null,
      row.action, row.source, row.effectiveAt || null, row.proofUrl || null,
      row.ip || null, row.userAgent || null, row.changedBy || null, row.externalId || null],
  );
}

// Apply ONE consent change atomically (boolean + consent_status[cat] + consent_logged_at + audit).
// channel ∈ CONSENT_CHANNELS | 'do_not_contact'. Returns true iff a live customer row matched.
// effectiveAt: the consent's effective instant — now() for ui/stop, the CSV's historical
// consented_at for bulk imports (passing now() for an import would MANUFACTURE consent, DPDP-toxic).
async function applyConsent(db, opts) {
  const {
    tenantId, customerId, channel, granted, source,
    ip = null, userAgent = null, changedBy = null, externalId = null,
    effectiveAt = null, proofUrl = null,
  } = opts;
  // ISO string so whatsappPolicy.consentGrantedAt's `new Date(at)` round-trips reliably.
  const atIso = effectiveAt ? new Date(effectiveAt).toISOString() : new Date().toISOString();

  let matched;
  if (channel === 'do_not_contact') {
    // granted=true ⇒ contactable ⇒ do_not_contact=false. Never touches consent_status.
    const r = await db.query(
      `UPDATE anvatrix.customers
          SET do_not_contact = $3, consent_logged_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL
        RETURNING id`,
      [tenantId, customerId, !granted],
    );
    matched = r.rows.length > 0;
  } else {
    const col = CHANNEL_COL[channel];
    if (!col) throw new Error(`unknown consent channel: ${channel}`);
    const cat = categoryOf(channel);
    // ONE update: the boolean + the matching 2-key consent_status category + the timestamp.
    // Reset the T5 reminder marker on a (re-)grant so the customer is eligible again next cycle —
    // but only once that column exists (pre-migration safe; the boolean + consent_status still write).
    const remReady = await reminderColumnReady(db);
    const remClause = remReady
      ? ', consent_reminder_sent_at = CASE WHEN $3 THEN NULL ELSE consent_reminder_sent_at END'
      : '';
    const r = await db.query(
      `UPDATE anvatrix.customers
          SET ${col} = $3,
              consent_status = jsonb_set(
                COALESCE(consent_status, '{}'::jsonb),
                ARRAY[$4]::text[],
                jsonb_build_object('granted', $3::boolean, 'at', $5::text,
                                   'ip', $6::text, 'source', $7::text, 'version', '1'),
                true),
              consent_logged_at = now()${remClause},
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL
        RETURNING id`,
      [tenantId, customerId, granted, cat, atIso, ip, source],
    );
    matched = r.rows.length > 0;
  }

  if (matched) {
    await writeAudit(db, {
      tenantId, customerId, channel: channel === 'do_not_contact' ? null : channel,
      action: granted ? 'granted' : 'withdrawn', source, effectiveAt: atIso,
      proofUrl, ip, userAgent, changedBy, externalId,
    });
  }
  return matched;
}

// Phone-keyed WhatsApp suppression (D3) — survives no-customer-row / soft-delete / re-import.
async function suppressPhone(db, tenantId, phoneE164, source = 'whatsapp_stop') {
  if (!phoneE164 || !(await suppressionReady(db))) return;
  await db.query(
    `INSERT INTO anvatrix.whatsapp_phone_suppressions (tenant_id, phone_e164, source)
     VALUES ($1, $2, $3)
     ON CONFLICT (tenant_id, phone_e164) DO NOTHING`,
    [tenantId, phoneE164, source],
  );
}
async function isPhoneSuppressed(db, tenantId, phoneE164) {
  if (!phoneE164 || !(await suppressionReady(db))) return false;
  const r = await db.query(
    `SELECT 1 FROM anvatrix.whatsapp_phone_suppressions
      WHERE tenant_id = $1 AND phone_e164 = $2 LIMIT 1`,
    [tenantId, phoneE164],
  );
  return r.rows.length > 0;
}

// STOP keyword (T3): full WhatsApp opt-out (promo + txn), do NOT touch do_not_contact (leaving it
// out — never =FALSE, which would clear a global block). Also records a phone-keyed suppression so
// the withdrawal is honored even with no customer row (cap-orphan / soft-deleted / never-stored —
// DPDP §14). The CALLER must SAVEPOINT-isolate this so a failure can't roll back the message log.
async function applyStopOptOut(db, { tenantId, customerId, phoneE164, externalId = null }) {
  if (customerId) {
    await applyConsent(db, {
      tenantId, customerId, channel: 'whatsapp_promo', granted: false, source: 'whatsapp_stop', externalId,
    });
    await applyConsent(db, {
      tenantId, customerId, channel: 'whatsapp_txn', granted: false, source: 'whatsapp_stop', externalId,
    });
  } else {
    // No customer row to flip — record the withdrawal at the phone level (honest customer_id=null),
    // one row PER channel to mirror the customer path (both WhatsApp channels are withdrawn).
    await writeAudit(db, {
      tenantId, customerId: null, phoneE164, channel: 'whatsapp_promo',
      action: 'withdrawn', source: 'whatsapp_stop', externalId,
    });
    await writeAudit(db, {
      tenantId, customerId: null, phoneE164, channel: 'whatsapp_txn',
      action: 'withdrawn', source: 'whatsapp_stop', externalId,
    });
  }
  await suppressPhone(db, tenantId, phoneE164, 'whatsapp_stop');
}

module.exports = {
  CONSENT_CHANNELS, CHANNEL_COL, categoryOf,
  applyConsent, applyStopOptOut, suppressPhone, isPhoneSuppressed, auditReady,
};
