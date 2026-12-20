'use strict';
// ============================================================================
// Shared lead-create pipeline for NON-WhatsApp inbound sources (Day 113 website form; Day 116 Google
// Sheets; reusable by future sources). Mirrors the review-hardened ordering of
// jobs/leadgenSweeper.createLead so the create paths never drift on consent / dedup / source
// invariants:
//   advisory-lock idempotency → dup probe → suppress-first → lead-cap → route → upsert/insert →
//   consent (DPDP) → source attribution. Runs INSIDE a caller-managed txn on `client`.
//
// Source-generic (Day 116): `source` (the customer_sources.source tag) and `consentSource` (the
// consent_audit_log.source) default to 'web_form' for backward-compat, and are overridden by other
// callers (e.g. 'google_sheets'). The submissionId is the per-source idempotency key:
//   • web form  → a client-generated submission uuid; consent is an explicit checkbox.
//   • Sheets    → a STABLE content-hash row_key; consent is FALSE (bulk-import posture).
// Any non-default `consentSource` MUST be present in consent_audit_log_source_check (a migration) or
// applyConsent 23514-violates and aborts the create txn.
// ============================================================================
const leadRouter = require('./leadRouter');
const { upsertCustomerByPhone, dedupCustomer } = require('./dedup');
const consentManager = require('./consentManager');
const { assertLeadCapacity, PlanLimitError } = require('./planLimits');

// Create (or merge) the customer for one inbound submission/row. Returns
// { customerId, inserted, skipped, agentId, leadName } (+ suppressed/atCap flags on a skip).
async function ingestWebFormLead(client, {
  tenantId, submissionId, formId, formKey,
  name, phoneE164, phoneType, email, emailNormalized, city,
  customFields = {}, consentGranted = false, metadata = {},
  source = 'web_form', consentSource = 'web_form',
  eventNote = null,
  // Structured fields the richer Google-Sheets column mapping (Day 116) can carry. All default null,
  // so existing callers (web form, FB lead ads) are byte-identical — the enrichment UPDATE below is
  // skipped entirely when none are supplied. dob/doa are pre-parsed ISO strings; tags a string[];
  // lifecycleStage/temperature pre-validated against their enums (or null) by the caller.
  state = null, pincode = null, country = null, notes = null,
  dob = null, doa = null, gender = null, lifecycleStage = null, temperature = null, tags = null,
  // Source attribution (Day 118): optional UTM/campaign/referrer captured at ingest → written into
  // the customer_sources columns that have existed unused since schema.sql. Default null = unchanged
  // behaviour for the web-form / Sheets callers; the webhook source threads them from the payload.
  utmSource = null, utmMedium = null, utmCampaign = null, campaignId = null, referrerUrl = null,
}) {
  // Serialize a double-submit race for this exact submission within the create window.
  await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [`${tenantId}:${source}:${submissionId}`]);

  // Durable idempotency for ALL paths: a prior submission with this id already created the lead → no-op.
  const dup = await client.query(
    `SELECT customer_id FROM anvatrix.customer_sources
      WHERE tenant_id = $1 AND source = $2 AND source_subtype = $3 LIMIT 1`,
    [tenantId, source, submissionId],
  );
  if (dup.rows.length) return { customerId: dup.rows[0].customer_id, inserted: false, skipped: true };

  // Suppress-first: a phone that sent STOP must never be re-created as a lead.
  if (phoneE164 && (await consentManager.isPhoneSuppressed(client, tenantId, phoneE164))) {
    return { customerId: null, inserted: false, skipped: true, suppressed: true };
  }

  // Plan lead cap (same txn as the insert → the anti-TOCTOU advisory lock holds).
  try {
    await assertLeadCapacity(client, tenantId);
  } catch (e) {
    if (e instanceof PlanLimitError) return { customerId: null, inserted: false, skipped: true, atCap: true };
    throw e;
  }

  // Route → branch + agent (the owner's source rule first, then city-based, else router fallback).
  const { branchId, agentId } = await leadRouter.assignLead(client, { tenantId, city, source });

  let customerId;
  let inserted;
  if (phoneE164) {
    const r = await upsertCustomerByPhone(client, {
      tenantId,
      name,
      phoneE164,
      phoneType,
      email,
      emailNormalized,
      assignedAgentId: agentId,
      branchId,
      consentSource,
    });
    customerId = r.customer.id;
    inserted = r.inserted;
  } else {
    // Phone-less (email-only) web lead: dedup on email/name, else INSERT directly.
    const match = await dedupCustomer(client, { tenantId, emailNormalized, name, city });
    if (match && match.action === 'auto_merge') {
      customerId = match.customer.id;
      inserted = false;
    } else {
      const ins = await client.query(
        `INSERT INTO anvatrix.customers
           (tenant_id, name, email, email_normalized, city, assigned_agent_id, branch_id,
            lifecycle_stage, consent_source, consent_whatsapp_txn, consent_whatsapp_promo,
            custom_fields, first_contacted_at, last_contacted_at, last_engaged_at)
         VALUES ($1,$2,$3,$4,$5,$6,$7,'lead',$8,FALSE,FALSE,$9::jsonb,now(),now(),now())
         RETURNING id`,
        [tenantId, name, email, emailNormalized, city, agentId, branchId, consentSource, JSON.stringify(customFields || {})],
      );
      customerId = ins.rows[0].id;
      inserted = true;
    }
  }

  // Consent (DPDP): the form's checkbox grants TRANSACTIONAL WhatsApp contact only when ticked;
  // promo is always FALSE (separate opt-in). Only write on a genuinely-new row (don't regress an
  // existing customer's real consent). applyConsent source MUST be in consent_audit_log_source_check.
  if (inserted) {
    const granted = consentGranted === true;
    if (await consentManager.auditReady(client)) {
      await consentManager.applyConsent(client, { tenantId, customerId, channel: 'whatsapp_txn', granted, source: consentSource });
      await consentManager.applyConsent(client, { tenantId, customerId, channel: 'whatsapp_promo', granted: false, source: consentSource });
    } else {
      await client.query(
        `UPDATE anvatrix.customers SET consent_whatsapp_txn = $3, consent_whatsapp_promo = FALSE, updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [tenantId, customerId, granted],
      );
    }
    // For a phone-upsert lead, custom_fields aren't set by upsertCustomerByPhone — persist them.
    if (phoneE164 && customFields && Object.keys(customFields).length) {
      await client.query(
        `UPDATE anvatrix.customers
            SET custom_fields = COALESCE(custom_fields, '{}'::jsonb) || $3::jsonb, updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [tenantId, customerId, JSON.stringify(customFields)],
      );
    }
  }

  // Structured-field enrichment (Day 116 multi-field sheet sync): fill the address / personal / CRM
  // columns the phone-upsert + email-insert paths don't set. COALESCE-only — a later sync FILLS blanks
  // but never overwrites a value already on the lead (identical merge posture to the CSV import). Runs
  // for inserts AND merges so a sheet can enrich an existing lead; lifecycle_stage only advances from
  // the default 'lead'; tags only set when empty. The web-form/FB callers pass none → skipped.
  const hasEnrich = !!(city || state || pincode || country || notes || dob || doa || gender
    || lifecycleStage || temperature || (Array.isArray(tags) && tags.length));
  if (customerId && hasEnrich) {
    await client.query(
      `UPDATE anvatrix.customers SET
          city            = COALESCE(city, $3),
          state           = COALESCE(state, $4),
          pincode         = COALESCE(pincode, $5),
          country         = COALESCE(country, $6),
          notes           = COALESCE(notes, $7),
          dob             = COALESCE(dob, $8::date),
          doa             = COALESCE(doa, $9::date),
          gender          = COALESCE(gender, $10),
          temperature     = COALESCE(temperature, $11),
          lifecycle_stage = CASE WHEN lifecycle_stage = 'lead' AND $12::text IS NOT NULL THEN $12::text ELSE lifecycle_stage END,
          tags            = CASE WHEN tags IS NULL OR tags = '{}' THEN $13::text[] ELSE tags END,
          updated_at      = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, customerId, city, state, pincode, country, notes, dob, doa, gender, temperature, lifecycleStage,
        Array.isArray(tags) && tags.length ? tags : null],
    );
  }

  // Append notes on both create and merge in the receipt transaction, so retries
  // cannot duplicate a note and failed attribution cannot leave a partial write.
  if (eventNote) {
    await client.query(
      `UPDATE anvatrix.customers
          SET notes = concat_ws(chr(10) || chr(10), NULLIF(notes, ''), $3::text), updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, customerId, eventNote],
    );
  }

  // Source attribution (inline recordSource pattern — private in routes/customers.js).
  // source_subtype = submissionId doubles as the idempotency key probed above.
  await client.query(
    `UPDATE anvatrix.customer_sources SET is_last_touch = FALSE
      WHERE tenant_id = $1 AND customer_id = $2 AND is_last_touch = TRUE`,
    [tenantId, customerId],
  );
  await client.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, source_subtype, campaign_id, utm_source, utm_medium, utm_campaign,
        referrer_url, is_first_touch, is_last_touch, captured_at, metadata)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, TRUE, now(), $11::jsonb)`,
    [tenantId, customerId, source, submissionId,
      campaignId || null, utmSource || null, utmMedium || null, utmCampaign || null, referrerUrl || null,
      inserted, JSON.stringify({ form_id: formId || null, form_key: formKey || null, ...metadata })],
  );

  return { customerId, inserted, skipped: false, agentId, leadName: name };
}

// `ingestLead` is the source-generic alias new callers (e.g. the Google Sheets sweeper) import; the
// `ingestWebFormLead` name is kept for the Day-113 web-form caller + its tests (no behavior change).
module.exports = { ingestWebFormLead, ingestLead: ingestWebFormLead };
