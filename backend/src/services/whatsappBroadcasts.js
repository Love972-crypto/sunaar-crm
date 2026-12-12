'use strict';
// ============================================================================
// WhatsApp bulk-send queue (V1).
//
// Scope: selected customers + one approved template. No segment scheduler, no
// campaign automation, no Redis. The in-process sweeper claims recipients one at
// a time, runs the same compliance gate as one-to-one sends, then records the
// conversation row and cost ledger.
// ============================================================================
const logger = require('../logger');
const { config } = require('../config');
const { adminPool, withTenant } = require('../db');
const bsp = require('./bspClient');
const { canSendWhatsApp } = require('./whatsappPolicy');
const { consentGate } = require('./parentalConsent');
const { getTenantCommsConfig } = require('./whatsapp');
const { recordCost } = require('./messagingCosts');
const {
  templateVariables, isPositionalKey, buildSendComponents, templateValueMap, renderTemplateText, templateSendRequirements,
  headerBinding,
} = require('./whatsappTemplates');

let tickRunning = false;

const REG = `
  SELECT
    to_regclass('anvatrix.wa_broadcast_jobs') AS jobs,
    to_regclass('anvatrix.wa_broadcast_recipients') AS recipients,
    EXISTS (
      SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'variable_map'
    ) AS has_variable_map,
    EXISTS (
      SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'header_type'
    ) AS has_header_type,
    EXISTS (
      SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'header_media_url'
    ) AS has_header_media_url`;

const OUTCOME_REG = `
  SELECT
    to_regclass('anvatrix.wa_broadcast_jobs') AS jobs,
    to_regclass('anvatrix.wa_broadcast_recipients') AS recipients,
    (
      SELECT COUNT(*) = 6
        FROM information_schema.columns
       WHERE table_schema = 'anvatrix'
         AND table_name = 'wa_broadcast_recipients'
         AND column_name = ANY(ARRAY[
           'delivery_status', 'delivered_at', 'read_at', 'delivery_failed_at',
           'delivery_error_code', 'delivery_error_detail'
         ])
    ) AS has_recipient_outcomes,
    (
      SELECT COUNT(*) = 4
        FROM information_schema.columns
       WHERE table_schema = 'anvatrix'
         AND table_name = 'wa_broadcast_jobs'
         AND column_name = ANY(ARRAY[
           'delivered_count', 'read_count', 'unknown_count', 'delivery_failed_count'
         ])
    ) AS has_job_outcomes`;

async function broadcastTablesReady(queryable) {
  const { rows } = await queryable.query(REG);
  const row = rows[0] || {};
  return !!(row.jobs && row.recipients && row.has_variable_map && row.has_header_type && row.has_header_media_url);
}

let outcomeReadyCache = { value: null, expiresAt: 0 };

async function broadcastOutcomeColumnsReady(queryable, { force = false } = {}) {
  const now = Date.now();
  if (!force && outcomeReadyCache.value !== null && outcomeReadyCache.expiresAt > now) {
    return outcomeReadyCache.value;
  }
  const { rows } = await queryable.query(OUTCOME_REG);
  const row = rows[0] || {};
  const value = !!(row.jobs && row.recipients && row.has_recipient_outcomes && row.has_job_outcomes);
  // A missing migration should become visible soon after the owner runs it; a ready schema is stable.
  outcomeReadyCache = { value, expiresAt: now + (value ? 300_000 : 30_000) };
  return value;
}

function inferredMessageType(category) {
  return String(category || '').toUpperCase() === 'MARKETING' ? 'promo' : 'transactional';
}

function categoryMatchesMessageType(category, messageType) {
  return inferredMessageType(category) === messageType;
}

function displayDate(value) {
  if (!value) return '';
  if (value instanceof Date && !Number.isNaN(value.getTime())) {
    const y = value.getFullYear().toString().padStart(4, '0');
    const m = (value.getMonth() + 1).toString().padStart(2, '0');
    const d = value.getDate().toString().padStart(2, '0');
    return `${y}-${m}-${d}`;
  }
  return String(value).slice(0, 10);
}

function normalizeText(value) {
  if (value === null || value === undefined) return null;
  if (Array.isArray(value)) return value.map((v) => String(v).trim()).filter(Boolean).join(', ') || null;
  if (typeof value === 'object') return JSON.stringify(value);
  const s = String(value).trim();
  return s || null;
}

function splitName(name) {
  const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
  return {
    first: parts[0] || '',
    last: parts.length > 1 ? parts.slice(1).join(' ') : '',
  };
}

function valueForBinding(customer, binding) {
  if (!binding || binding === '__manual__') return null;
  if (binding.startsWith('cf:')) {
    const key = binding.slice(3);
    return normalizeText((customer.custom_fields || {})[key]);
  }
  const names = splitName(customer.name);
  const values = {
    name: customer.name,
    first_name: customer.first_name || names.first,
    last_name: customer.last_name || names.last,
    phone: customer.phone_e164,
    email: customer.email,
    city: customer.city,
    state: customer.state,
    dob: displayDate(customer.dob),
    doa: displayDate(customer.doa),
    gender: customer.gender,
    marital_status: customer.marital_status,
    lifecycle_stage: customer.lifecycle_stage,
    temperature: customer.temperature,
  };
  return normalizeText(values[binding]);
}

function missingValueError(key, binding) {
  const field = binding && binding !== '__manual__' ? binding : key;
  const err = new Error(`Missing template value for ${field}`);
  err.code = 'missing_template_value';
  err.detail = field;
  return err;
}

// Body values in variable order ({{1}},{{2}} or {{first_name}},…), each resolved from the
// variable's binding on this customer. Throws missing_template_value for an empty/unbound one.
function paramsForCustomer(template, customer) {
  const keys = templateVariables(template.body);
  if (!keys.length) return [];
  const vm = template.variable_map || {};
  return keys.map((key) => {
    const binding = vm[String(key)];
    const value = valueForBinding(customer, binding);
    if (!value) throw missingValueError(isPositionalKey(key) ? `{{${key}}}` : key, binding);
    return value;
  });
}

// The one text-header variable (if any), resolved the same way under its own key.
function headerParamForCustomer(template, customer) {
  const reqs = templateSendRequirements(template);
  if (!reqs.headerVariable) return null;
  const key = reqs.headerVariable;
  const binding = headerBinding(template.variable_map, key);
  const value = valueForBinding(customer, binding);
  if (!value) throw missingValueError(isPositionalKey(key) ? 'header {{1}}' : key, binding);
  return value;
}

// Bulk sends must be fully automatic: every body/header variable needs a CRM binding. Returns the
// list of unbound variables, or null when the template can be sent without per-recipient input.
function validateBulkTemplate(template) {
  const reqs = templateSendRequirements(template);
  const vm = template.variable_map || {};
  const unbound = (key) => {
    const binding = vm[String(key)];
    return !binding || binding === '__manual__';
  };
  const missing = reqs.bodyKeys.filter(unbound).map((k) => (isPositionalKey(k) ? `{{${k}}}` : k));
  if (reqs.headerVariable) {
    const hb = headerBinding(vm, reqs.headerVariable);
    if (!hb || hb === '__manual__') missing.push(isPositionalKey(reqs.headerVariable) ? 'header {{1}}' : reqs.headerVariable);
  }
  return missing.length ? missing : null;
}

// Per-send inputs a campaign cannot supply for every recipient (a map pin, a dynamic link
// suffix, an OTP code). Returns a short reason or null.
function bulkUnsupportedReason(template) {
  const reqs = templateSendRequirements(template);
  if (reqs.headerLocation) return 'location header';
  if (reqs.buttonInputs.length) return reqs.buttonInputs.map((b) => (b.kind === 'url' ? 'dynamic link button' : 'copy-code button')).join(', ');
  return null;
}

function renderTemplateBody(body, params) {
  return renderTemplateText(body, templateValueMap(templateVariables(body), params));
}

function buildTemplatePayload(template, customer, params, { headerParam } = {}) {
  const components = buildSendComponents(template, { bodyParams: params, headerParam });
  return {
    messaging_product: 'whatsapp',
    to: String(customer.phone_e164 || '').replace(/^\+/, ''),
    type: 'template',
    template: { name: template.name, language: { code: template.language }, components },
  };
}

async function logComm(db, { tenantId, customerId, status, content, reason, messageId, by, extraMeta }) {
  try {
    await db.query('SAVEPOINT wa_broadcast_log');
    const { rows } = await db.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', $3, $4, $5, $6::jsonb)
       RETURNING id, created_at`,
      [
        tenantId,
        customerId,
        status,
        content || null,
        messageId || null,
        JSON.stringify({ reason: reason || null, sent_by: by || null, ...(extraMeta || {}) }),
      ],
    );
    await db.query('RELEASE SAVEPOINT wa_broadcast_log');
    return rows[0] || null;
  } catch (e) {
    try {
      await db.query('ROLLBACK TO SAVEPOINT wa_broadcast_log');
    } catch (_) {
      /* transaction already gone */
    }
    logger.error({ err: e.message, tenantId, customerId, status }, '[wa-broadcast] comms-log write failed');
    return null;
  }
}

async function refreshJobStatus(db, tenantId, jobId, { preserveCancelled = true, lastError = null } = {}) {
  const { rows } = await db.query(
    `SELECT
        COUNT(*)::int AS total,
        COUNT(*) FILTER (WHERE status IN ('queued','sending'))::int AS remaining,
        COUNT(*) FILTER (WHERE status = 'sent')::int AS sent,
        COUNT(*) FILTER (WHERE status = 'failed')::int AS failed,
        COUNT(*) FILTER (WHERE status = 'blocked')::int AS blocked,
        COUNT(*) FILTER (WHERE status = 'cancelled')::int AS cancelled
       FROM anvatrix.wa_broadcast_recipients
      WHERE tenant_id = $1 AND job_id = $2`,
    [tenantId, jobId],
  );
  const c = rows[0] || { total: 0, remaining: 0, sent: 0, failed: 0, blocked: 0, cancelled: 0 };
  const job = await db.query(
    'SELECT status FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1 AND id = $2 FOR UPDATE',
    [tenantId, jobId],
  );
  const current = job.rows[0] && job.rows[0].status;
  let status = current || 'queued';
  let finishedAt = null;
  if (preserveCancelled && current === 'cancelled') {
    status = 'cancelled';
    finishedAt = 'now()';
  } else if (c.remaining > 0) {
    status = current === 'queued' ? 'queued' : 'running';
  } else {
    status = c.sent > 0 ? 'completed' : (c.total > 0 && c.cancelled === c.total ? 'cancelled' : 'failed');
    finishedAt = 'now()';
  }

  const { rows: updated } = await db.query(
    `UPDATE anvatrix.wa_broadcast_jobs
        SET status = $3,
            total_count = $4,
            queued_count = $5,
            sent_count = $6,
            failed_count = $7,
            blocked_count = $8,
            finished_at = CASE WHEN $9::boolean THEN now() ELSE finished_at END,
            last_error = COALESCE($10, last_error),
            updated_at = now()
      WHERE tenant_id = $1 AND id = $2
      RETURNING *`,
    [
      tenantId,
      jobId,
      status,
      c.total,
      c.remaining,
      c.sent,
      c.failed,
      c.blocked,
      !!finishedAt,
      lastError,
    ],
  );
  return updated[0] || null;
}

const DELIVERY_RECEIPT_STATUSES = new Set(['sent', 'delivered', 'read', 'failed']);

function receiptTimestamp(value, now = () => new Date()) {
  if (value === null || value === undefined || value === '') return now();
  const numeric = Number(value);
  if (Number.isFinite(numeric) && numeric > 0) {
    const millis = numeric > 1_000_000_000_000 ? numeric : numeric * 1000;
    const parsed = new Date(millis);
    if (!Number.isNaN(parsed.getTime())) return parsed;
  }
  const parsed = new Date(String(value));
  return Number.isNaN(parsed.getTime()) ? now() : parsed;
}

function receiptFailure(errors) {
  const first = Array.isArray(errors) && errors.length ? errors[0] : null;
  if (!first || typeof first !== 'object') return { code: null, detail: null };
  const errorData = first.error_data && typeof first.error_data === 'object' ? first.error_data : null;
  const code = first.code ?? first.error_code ?? null;
  // Meta usually answers with the SAME sentence as title, message AND details — keep the first
  // wording and drop anything that repeats it, so the report shows one line instead of three.
  const seen = [];
  const parts = [];
  for (const raw of [first.title, first.message, errorData && errorData.details]) {
    if (raw === null || raw === undefined) continue;
    const value = String(raw).trim();
    if (!value) continue;
    const key = value.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
    if (seen.some((s) => s === key || s.includes(key) || key.includes(s))) continue;
    seen.push(key);
    parts.push(value);
  }
  const detail = parts
    .join(' · ')
    .replace(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi, '[redacted email]')
    .replace(/\+?\d[\d\s().-]{6,}\d/g, '[redacted number]')
    .slice(0, 1000) || null;
  return { code: code === null ? null : String(code).slice(0, 120), detail };
}

async function refreshJobOutcomeCounters(db, tenantId, jobId) {
  const { rows } = await db.query(
    `SELECT
       COUNT(*) FILTER (WHERE delivery_status IN ('delivered','read'))::int AS delivered,
       COUNT(*) FILTER (WHERE delivery_status = 'read')::int AS read,
       COUNT(*) FILTER (
         WHERE status = 'sent' AND COALESCE(delivery_status, 'sent') = 'sent'
       )::int AS unknown,
       COUNT(*) FILTER (
         WHERE status = 'sent' AND delivery_status = 'failed'
       )::int AS delivery_failed
       FROM anvatrix.wa_broadcast_recipients
      WHERE tenant_id = $1 AND job_id = $2`,
    [tenantId, jobId],
  );
  const counts = rows[0] || { delivered: 0, read: 0, unknown: 0, delivery_failed: 0 };
  await db.query(
    `UPDATE anvatrix.wa_broadcast_jobs
        SET delivered_count = $3,
            read_count = $4,
            unknown_count = $5,
            delivery_failed_count = $6,
            updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, jobId, counts.delivered, counts.read, counts.unknown, counts.delivery_failed],
  );
}

// Persist a Meta delivery receipt directly on the broadcast recipient. This is independent of
// customer_communications, so a best-effort communication-log failure no longer destroys campaign
// analytics. `ready=false` is the graceful legacy path before the additive migration is run.
async function applyBroadcastDeliveryStatus(
  db,
  tenantId,
  receipt,
  { ready = null, refreshCounters = true, touchedJobIds = null } = {},
) {
  if (!receipt || !receipt.messageId || !DELIVERY_RECEIPT_STATUSES.has(receipt.status)) return false;
  const outcomeReady = ready === null ? await broadcastOutcomeColumnsReady(db) : ready;
  if (!outcomeReady) return false;

  const at = receiptTimestamp(receipt.timestamp);
  const failure = receipt.status === 'failed'
    ? receiptFailure(receipt.errors)
    : { code: null, detail: null };
  const { rows } = await db.query(
    `UPDATE anvatrix.wa_broadcast_recipients
        SET delivery_status = $3,
            delivered_at = CASE
              WHEN $3 = 'delivered' THEN COALESCE(delivered_at, $4)
              ELSE delivered_at
            END,
            read_at = CASE WHEN $3 = 'read' THEN COALESCE(read_at, $4) ELSE read_at END,
            delivery_failed_at = CASE
              WHEN $3 = 'failed' THEN COALESCE(delivery_failed_at, $4)
              ELSE delivery_failed_at
            END,
            delivery_error_code = CASE WHEN $3 = 'failed' THEN $5 ELSE delivery_error_code END,
            delivery_error_detail = CASE WHEN $3 = 'failed' THEN $6 ELSE delivery_error_detail END,
            updated_at = now()
      WHERE tenant_id = $1 AND external_id = $2
        AND (CASE COALESCE(delivery_status, CASE WHEN status = 'sent' THEN 'sent' END)
               WHEN 'sent' THEN 1 WHEN 'delivered' THEN 2 WHEN 'read' THEN 3
               WHEN 'failed' THEN 99 ELSE 0 END)
          < (CASE $3 WHEN 'sent' THEN 1 WHEN 'delivered' THEN 2
                     WHEN 'read' THEN 3 WHEN 'failed' THEN 2 ELSE 99 END)
      RETURNING job_id`,
    [tenantId, receipt.messageId, receipt.status, at, failure.code, failure.detail],
  );
  if (!rows.length) return false;
  for (const jobId of new Set(rows.map((row) => row.job_id))) {
    if (touchedJobIds) touchedJobIds.add(jobId);
    if (refreshCounters) {
      // eslint-disable-next-line no-await-in-loop
      await refreshJobOutcomeCounters(db, tenantId, jobId);
    }
  }
  return true;
}

async function failRecipient(db, { tenantId, recipientId, jobId, status, reason, detail, content, by, extraMeta }) {
  const logged = await logComm(db, {
    tenantId,
    customerId: extraMeta.customer_id,
    status: status === 'blocked' ? 'blocked' : 'failed',
    content,
    reason,
    by,
    extraMeta,
  });
  await db.query(
    `UPDATE anvatrix.wa_broadcast_recipients
        SET status = $3, reason = $4, detail = $5, comm_id = $6, updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, recipientId, status, reason, detail || null, logged ? logged.id : null],
  );
  await refreshJobStatus(db, tenantId, jobId, { lastError: `${reason}${detail ? `: ${detail}` : ''}` });
  return status;
}

async function processClaimedRecipient({ tenantId, recipientId }) {
  return withTenant({ tenantId, role: 'super_admin' }, async (db) => {
    const { rows } = await db.query(
      `SELECT r.id AS recipient_id, r.job_id, r.customer_id,
              j.template_name, j.language, j.message_type, j.created_by,
              t.id AS template_id, t.name, t.body, t.category, t.status AS template_status,
              t.header_type, t.header_text, t.header_media_url, t.buttons, t.variable_map,
              c.name AS customer_name, c.first_name, c.last_name, c.phone_e164, c.email, c.city, c.state,
              c.dob, c.doa, c.gender, c.marital_status, c.lifecycle_stage, c.temperature, c.custom_fields
         FROM anvatrix.wa_broadcast_recipients r
         JOIN anvatrix.wa_broadcast_jobs j ON j.id = r.job_id AND j.tenant_id = r.tenant_id
         JOIN anvatrix.whatsapp_templates t ON t.tenant_id = r.tenant_id
          AND t.id = j.template_id
         JOIN anvatrix.customers c ON c.id = r.customer_id AND c.tenant_id = r.tenant_id
        WHERE r.tenant_id = $1 AND r.id = $2 AND r.status = 'sending'
        FOR UPDATE OF r`,
      [tenantId, recipientId],
    );
    const row = rows[0];
    if (!row) return 'empty';
    const template = {
      id: row.template_id,
      name: row.name,
      language: row.language,
      body: row.body,
      category: row.category,
      status: row.template_status,
      header_type: row.header_type,
      header_text: row.header_text,
      header_media_url: row.header_media_url,
      buttons: Array.isArray(row.buttons) ? row.buttons : [],
      variable_map: row.variable_map || {},
    };
    const customer = {
      id: row.customer_id,
      name: row.customer_name,
      first_name: row.first_name,
      last_name: row.last_name,
      phone_e164: row.phone_e164,
      email: row.email,
      city: row.city,
      state: row.state,
      dob: row.dob,
      doa: row.doa,
      gender: row.gender,
      marital_status: row.marital_status,
      lifecycle_stage: row.lifecycle_stage,
      temperature: row.temperature,
      custom_fields: row.custom_fields || {},
    };
    const baseMeta = {
      template_name: row.template_name,
      template_language: row.language,
      broadcast_job_id: row.job_id,
      broadcast_recipient_id: row.recipient_id,
      customer_id: row.customer_id,
    };

    if (template.status !== 'approved') {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'blocked',
        reason: 'template_not_approved',
        detail: template.status,
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }
    if (!categoryMatchesMessageType(template.category, row.message_type)) {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'blocked',
        reason: 'template_category_message_type_mismatch',
        detail: template.category,
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }

    // DPDP §9 — block a broadcast to an edu-tech (minor) lead without verified parental consent.
    // consentGate fails OPEN (null) pre-migration / for non-edutech tenants, so other verticals are
    // unaffected. Mirrors the manual-send gate in routes/messages.js + the automation path.
    const parental = await consentGate(db, tenantId, row.customer_id);
    if (parental) {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'blocked',
        reason: parental.reason,
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }

    const gate = await canSendWhatsApp(db, {
      tenantId,
      customerId: row.customer_id,
      messageType: row.message_type,
      templateName: row.template_name,
    });
    if (!gate.allowed) {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'blocked',
        reason: gate.reason || 'send_blocked',
        detail: gate.detail,
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }

    const cfg = await getTenantCommsConfig(tenantId);
    const configured = cfg && (cfg.activeBsp === 'cloud_api'
      ? !!(cfg.cloudAccessToken && cfg.cloudPhoneNumberId)
      : !!cfg.apiKey);
    if (!configured) {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'failed',
        reason: 'whatsapp_not_configured',
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }

    let params;
    let payload;
    try {
      params = paramsForCustomer(template, customer);
      const headerParam = headerParamForCustomer(template, customer);
      payload = buildTemplatePayload(template, customer, params, { headerParam });
    } catch (e) {
      return failRecipient(db, {
        tenantId,
        recipientId,
        jobId: row.job_id,
        status: 'blocked',
        reason: e.code || 'template_params_mismatch',
        detail: e.detail || e.message,
        content: `[template] ${row.template_name}`,
        by: row.created_by,
        extraMeta: baseMeta,
      });
    }

    let result;
    try {
      result = await bsp.send(tenantId, payload);
    } catch (e) {
      if (e instanceof bsp.BspError) {
        return failRecipient(db, {
          tenantId,
          recipientId,
          jobId: row.job_id,
          status: 'failed',
          reason: e.code || 'bsp_error',
          detail: e.detail || e.message,
          content: renderTemplateBody(template.body, params),
          by: row.created_by,
          extraMeta: { ...baseMeta, template_params: params },
        });
      }
      throw e;
    }

    const content = renderTemplateBody(template.body, params);
    const meta = { ...baseMeta, ...(params.length ? { template_params: params } : {}) };
    const logged = await logComm(db, {
      tenantId,
      customerId: row.customer_id,
      status: 'sent',
      content,
      messageId: result.messageId,
      by: row.created_by,
      extraMeta: meta,
    });
    if (logged) {
      await recordCost(db, {
        tenantId,
        customerId: row.customer_id,
        commId: logged.id,
        commCreatedAt: logged.created_at,
        category: String(template.category || '').toLowerCase() || 'service',
        provider: result.provider,
      });
    }
    await db.query(
      `UPDATE anvatrix.wa_broadcast_recipients
          SET status = 'sent',
              comm_id = $3,
              external_id = $4,
              provider = $5,
              sent_at = now(),
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, recipientId, logged ? logged.id : null, result.messageId || null, result.provider || null],
    );
    await refreshJobStatus(db, tenantId, row.job_id);
    return 'sent';
  });
}

async function claimOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const params = [];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND r.tenant_id = $${params.length}`;
    }
    const { rows } = await client.query(
      `SELECT r.id, r.tenant_id, r.job_id
         FROM anvatrix.wa_broadcast_recipients r
         JOIN anvatrix.wa_broadcast_jobs j ON j.id = r.job_id AND j.tenant_id = r.tenant_id
        WHERE r.status = 'queued' AND j.status IN ('queued','running')${tenantClause}
        ORDER BY r.created_at, r.id
        LIMIT 1
        FOR UPDATE OF r SKIP LOCKED`,
      params,
    );
    const row = rows[0];
    if (!row) {
      await client.query('ROLLBACK');
      return null;
    }
    await client.query(
      `UPDATE anvatrix.wa_broadcast_jobs
          SET status = 'running',
              started_at = COALESCE(started_at, now()),
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status IN ('queued','running')`,
      [row.tenant_id, row.job_id],
    );
    await client.query(
      `UPDATE anvatrix.wa_broadcast_recipients
          SET status = 'sending',
              attempts = attempts + 1,
              last_attempt_at = now(),
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [row.tenant_id, row.id],
    );
    await client.query('COMMIT');
    return row;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

async function processOne(opts = {}) {
  if (!opts.skipReadyCheck && !(await broadcastTablesReady(adminPool))) return 'empty';
  const row = await claimOne(opts);
  if (!row) return 'empty';
  try {
    await processClaimedRecipient({ tenantId: row.tenant_id, recipientId: row.id });
    return 'handled';
  } catch (e) {
    logger.error({ err: e.message, recipientId: row.id, tenantId: row.tenant_id }, '[wa-broadcast] recipient failed');
    await withTenant({ tenantId: row.tenant_id, role: 'super_admin' }, async (db) => {
      await db.query(
        `UPDATE anvatrix.wa_broadcast_recipients
            SET status = 'failed', reason = 'worker_error', detail = $3, updated_at = now()
          WHERE tenant_id = $1 AND id = $2`,
        [row.tenant_id, row.id, e.message],
      );
      await refreshJobStatus(db, row.tenant_id, row.job_id, { lastError: e.message });
    });
    return 'error';
  }
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function tick(opts = {}) {
  if (tickRunning) return 0;
  tickRunning = true;
  try {
    if (!(await broadcastTablesReady(adminPool))) return 0;
    let processed = 0;
    const requestedLimit = Number.isInteger(opts.limit) ? opts.limit : config.waBroadcasts.batchLimit;
    const limit = Math.max(0, requestedLimit);
    if (limit < 1) return 0;

    const requestedConcurrency = Number.isInteger(opts.concurrency)
      ? opts.concurrency
      : config.waBroadcasts.concurrency;
    const concurrency = Math.max(1, Math.min(limit, requestedConcurrency || 1));

    let launched = 0;
    while (launched < limit) {
      const size = Math.min(concurrency, limit - launched);
      // processOne claims rows with SKIP LOCKED, so this is safe inside one process and across
      // overlapping timer/create kicks. Each recipient still runs its own compliance gate.
      // eslint-disable-next-line no-await-in-loop
      const outcomes = await Promise.all(
        Array.from({ length: size }, () => processOne({ ...opts, skipReadyCheck: true })),
      );
      launched += size;
      if (outcomes.includes('handled')) {
        processed += outcomes.filter((outcome) => outcome === 'handled').length;
      }
      if (outcomes.includes('empty')) break;
      if (config.waBroadcasts.paceMs > 0 && launched < limit) {
        // eslint-disable-next-line no-await-in-loop
        await sleep(config.waBroadcasts.paceMs);
      }
    }
    return processed;
  } finally {
    tickRunning = false;
  }
}

module.exports = {
  broadcastTablesReady,
  broadcastOutcomeColumnsReady,
  inferredMessageType,
  categoryMatchesMessageType,
  validateBulkTemplate,
  bulkUnsupportedReason,
  paramsForCustomer,
  headerParamForCustomer,
  renderTemplateBody,
  refreshJobStatus,
  refreshJobOutcomeCounters,
  applyBroadcastDeliveryStatus,
  receiptTimestamp,
  receiptFailure,
  processOne,
  tick,
};
