'use strict';
// ============================================================================
// WhatsApp bulk-send jobs (V1). Mounted at /v1/whatsapp/broadcasts.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { normalizePhone } = require('../services/normalize');
const { upsertCustomerByPhone } = require('../services/dedup');
const consentManager = require('../services/consentManager');
const { getTenantCommsConfig } = require('../services/whatsapp');
const { assertLeadCapacity, PlanLimitError } = require('../services/planLimits');
const {
  broadcastTablesReady,
  inferredMessageType,
  categoryMatchesMessageType,
  validateBulkTemplate,
  bulkUnsupportedReason,
  refreshJobStatus,
  tick: tickBroadcasts,
} = require('../services/whatsappBroadcasts');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 20, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const createSchema = z
  .object({
    // Day 92: optional admin-chosen campaign name (falls back to the template name).
    campaignName: z.string().trim().min(1).max(120).optional(),
    templateId: z.string().uuid().optional(),
    templateName: z.string().trim().min(1).max(512).optional(),
    language: z.string().trim().min(2).max(15).optional(),
    messageType: z.enum(['promo', 'transactional']).optional(),
    customerIds: z.array(z.string().uuid()).max(500).default([]),
    uploadedRecipients: z.array(z.object({
      phone: z.coerce.string().trim().min(1).max(40),
      name: z.string().trim().min(1).max(120).optional(),
    })).max(500).default([]),
    confirmConsent: z.boolean().optional().default(false),
  })
  .refine((d) => !!d.templateId || (!!d.templateName && !!d.language), {
    message: 'template_required',
  })
  .refine((d) => (d.customerIds.length + d.uploadedRecipients.length) > 0, {
    message: 'recipients_required',
  })
  .refine((d) => (d.customerIds.length + d.uploadedRecipients.length) <= 500, {
    message: 'too_many_recipients',
  });

function normalizePage(v) {
  const n = Number.parseInt(String(v || ''), 10);
  return Number.isInteger(n) && n >= 1 ? Math.min(n, 1_000_000) : 1;
}

const RECIPIENT_STATUSES = new Set([
  'queued', 'sending', 'sent', 'delivered', 'read', 'failed', 'blocked', 'cancelled', 'unknown',
]);
const JOB_STATUSES = ['queued', 'running', 'completed', 'failed', 'cancelled'];

function whatsappConfigReady(comms) {
  return !!(
    comms
    && comms.activeBsp === 'cloud_api'
    && comms.cloudAccessToken
    && comms.cloudPhoneNumberId
  );
}

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

function normalizeDate(v) {
  const s = String(v || '').trim();
  return DATE_RE.test(s) ? s : null;
}

function validDateValue(value) {
  if (!DATE_RE.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00.000Z`);
  return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

const historyDateParam = z.string().refine(validDateValue, { message: 'invalid_date' });
const historyPositiveInteger = z.string().regex(/^[1-9]\d*$/).refine(
  (value) => Number.isSafeInteger(Number(value)),
  { message: 'invalid_integer' },
);
const historyFilterShape = {
  q: z.string().trim().max(160).optional(),
  template: z.string().trim().min(1).max(512).optional(),
  status: z.enum(JOB_STATUSES).optional(),
  from: historyDateParam.optional(),
  to: historyDateParam.optional(),
};
function validateHistoryRange(query, ctx) {
  if (query.from && query.to && query.from > query.to) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['to'], message: 'invalid_date_range' });
  }
}
const historyListQuerySchema = z.object({
  ...historyFilterShape,
  page: historyPositiveInteger.optional(),
  limit: historyPositiveInteger.optional(),
}).strict().superRefine((query, ctx) => {
  validateHistoryRange(query, ctx);
  if (query.limit && Number(query.limit) > 100) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['limit'], message: 'limit_too_large' });
  }
});
const historyExportQuerySchema = z.object(historyFilterShape)
  .strict()
  .superRefine(validateHistoryRange);

function historyFilters(query) {
  return {
    search: query.q || '',
    template: query.template || null,
    status: query.status || null,
    range: { from: query.from || null, to: query.to || null },
  };
}

function dateRange(req) {
  const from = normalizeDate(req.query.from);
  const to = normalizeDate(req.query.to);
  return { from, to };
}

function appendDateWhere(params, where, range, alias = 'created_at') {
  if (range.from) {
    params.push(range.from);
    where.push(`${alias} >= $${params.length}::date`);
  }
  if (range.to) {
    params.push(range.to);
    where.push(`${alias} < ($${params.length}::date + INTERVAL '1 day')`);
  }
}

function normalizeUploadedRecipients(rows) {
  const valid = [];
  const invalid = [];
  const seen = new Set();
  for (let i = 0; i < rows.length; i += 1) {
    const row = rows[i];
    const norm = normalizePhone(row.phone);
    if (!norm || !norm.e164) {
      invalid.push({ row: i + 1, phone: row.phone });
      continue;
    }
    if (seen.has(norm.e164)) continue;
    seen.add(norm.e164);
    valid.push({
      e164: norm.e164,
      type: norm.type || null,
      name: row.name || `WA upload ${norm.e164.slice(-4)}`,
    });
  }
  return { valid, invalid };
}

async function resolveUploadedCustomers(db, tenantId, rows, { userId }) {
  if (!rows.length) return [];
  const phones = rows.map((r) => r.e164);
  const existing = await db.query(
    `SELECT phone_e164
       FROM anvatrix.customers
      WHERE tenant_id = $1 AND deleted_at IS NULL AND phone_e164 = ANY($2::text[])`,
    [tenantId, phones],
  );
  const existingPhones = new Set(existing.rows.map((r) => r.phone_e164));
  const newCount = phones.filter((p) => !existingPhones.has(p)).length;
  if (newCount > 0) await assertLeadCapacity(db, tenantId, newCount);

  const ids = [];
  for (const row of rows) {
    // eslint-disable-next-line no-await-in-loop
    const { customer, inserted } = await upsertCustomerByPhone(db, {
      tenantId,
      name: row.name,
      phoneE164: row.e164,
      phoneType: row.type,
      lifecycleStage: 'lead',
      consentSource: 'whatsapp_bulk_upload',
      createdBy: userId,
    });
    ids.push(customer.id);
    if (inserted) {
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `INSERT INTO anvatrix.customer_sources
           (tenant_id, customer_id, source, source_subtype, is_first_touch, is_last_touch, captured_at)
         VALUES ($1, $2, 'whatsapp_bulk_upload', 'broadcast', TRUE, TRUE, now())
         ON CONFLICT DO NOTHING`,
        [tenantId, customer.id],
      );
    }
  }
  return ids;
}

async function grantBroadcastConsent(db, tenantId, customerIds, { messageType, userId }) {
  if (!customerIds.length) return;
  const channel = messageType === 'promo' ? 'whatsapp_promo' : 'whatsapp_txn';
  for (const customerId of customerIds) {
    // eslint-disable-next-line no-await-in-loop
    await consentManager.applyConsent(db, {
      tenantId,
      customerId,
      channel,
      granted: true,
      source: 'ui',
      changedBy: userId,
    });
  }
}

function csvCell(value) {
  let s = value === null || value === undefined ? '' : String(value);
  // Spreadsheet formula-injection protection for names/phones/provider details.
  if (/^[=+\-@]/.test(s)) s = `'${s}`;
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

const DELIVERY_STATUS_SQL = `CASE
  WHEN NULLIF(to_jsonb(r)->>'delivery_status', '') = 'read' OR cc.status::text = 'read' THEN 'read'
  WHEN NULLIF(to_jsonb(r)->>'delivery_status', '') = 'delivered' OR cc.status::text = 'delivered' THEN 'delivered'
  WHEN NULLIF(to_jsonb(r)->>'delivery_status', '') = 'failed' OR cc.status::text = 'failed' THEN 'failed'
  WHEN NULLIF(to_jsonb(r)->>'delivery_status', '') = 'sent' OR cc.status::text = 'sent' OR r.status = 'sent' THEN 'sent'
  WHEN r.status = 'failed' THEN 'failed'
END`;

function jobRollupSql(where) {
  return `
    SELECT j.id, j.template_id, j.name, j.template_name, j.language, j.message_type, j.status,
           GREATEST(j.total_count, COUNT(r.id)::int)::int AS total_count,
           GREATEST(
             j.queued_count,
             COUNT(r.id) FILTER (WHERE r.status IN ('queued','sending'))::int
           )::int AS queued_count,
           GREATEST(
             j.sent_count,
             COUNT(r.id) FILTER (WHERE r.status = 'sent')::int
           )::int AS sent_count,
           GREATEST(
             j.failed_count + COALESCE(
               NULLIF(to_jsonb(j)->>'delivery_failed_count', '')::int,
               0
             ),
             COUNT(r.id) FILTER (
               WHERE r.status = 'failed' OR (r.status = 'sent' AND ${DELIVERY_STATUS_SQL} = 'failed')
             )::int
           )::int AS failed_count,
           GREATEST(
             j.blocked_count,
             COUNT(r.id) FILTER (WHERE r.status = 'blocked')::int
           )::int AS blocked_count,
           j.created_by, j.created_at, j.started_at, j.finished_at, j.updated_at, j.last_error,
           GREATEST(
             COALESCE(NULLIF(to_jsonb(j)->>'delivered_count', '')::int, 0),
             COUNT(r.id) FILTER (WHERE ${DELIVERY_STATUS_SQL} IN ('delivered','read'))::int
           )::int AS delivered_count,
           GREATEST(
             COALESCE(NULLIF(to_jsonb(j)->>'read_count', '')::int, 0),
             COUNT(r.id) FILTER (WHERE ${DELIVERY_STATUS_SQL} = 'read')::int
           )::int AS read_count,
           GREATEST(
             COALESCE(NULLIF(to_jsonb(j)->>'unknown_count', '')::int, 0),
             COUNT(r.id) FILTER (
               WHERE r.status = 'sent' AND COALESCE(${DELIVERY_STATUS_SQL}, 'sent') = 'sent'
             )::int,
             GREATEST(
               j.sent_count
                 - GREATEST(
                     COALESCE(NULLIF(to_jsonb(j)->>'delivered_count', '')::int, 0),
                     COUNT(r.id) FILTER (
                       WHERE ${DELIVERY_STATUS_SQL} IN ('delivered','read')
                     )::int
                   )
                 - GREATEST(
                     COALESCE(NULLIF(to_jsonb(j)->>'delivery_failed_count', '')::int, 0),
                     COUNT(r.id) FILTER (
                       WHERE r.status = 'sent' AND ${DELIVERY_STATUS_SQL} = 'failed'
                     )::int
                   ),
               0
             )
           )::int AS unknown_count,
           COUNT(r.id) FILTER (
             WHERE r.customer_id IS NOT NULL
               AND EXISTS (
                 SELECT 1
                   FROM anvatrix.customer_communications inbound
                  WHERE inbound.tenant_id = r.tenant_id
                    AND inbound.customer_id = r.customer_id
                    AND inbound.channel = 'whatsapp'
                    AND inbound.direction = 'inbound'
                    AND inbound.created_at >= COALESCE(r.sent_at, j.created_at)
                    AND inbound.created_at < COALESCE(r.sent_at, j.created_at) + INTERVAL '14 days'
                  LIMIT 1
               )
           )::int AS response_count
      FROM anvatrix.wa_broadcast_jobs j
      LEFT JOIN anvatrix.wa_broadcast_recipients r
        ON r.tenant_id = j.tenant_id AND r.job_id = j.id
      LEFT JOIN anvatrix.customer_communications cc
        ON cc.tenant_id = r.tenant_id AND cc.id = r.comm_id
     WHERE ${where.join(' AND ')}
     GROUP BY j.id`;
}

function appendHistoryWhere(params, where, {
  search = '', template = null, status = null, range = {},
}, alias = 'j') {
  if (search) {
    params.push(`%${search}%`);
    where.push(`COALESCE(NULLIF(${alias}.name, ''), ${alias}.template_name) ILIKE $${params.length}`);
  }
  if (template) {
    params.push(template);
    where.push(`${alias}.template_name = $${params.length}`);
  }
  if (status) {
    params.push(status);
    where.push(`${alias}.status = $${params.length}`);
  }
  appendDateWhere(params, where, range, `${alias}.created_at`);
}

function jobsQuery({
  tenantId, limit, range = {}, page = 1, search = '', template = null, status = null,
}) {
  const params = [tenantId];
  const where = ['j.tenant_id = $1'];
  appendHistoryWhere(params, where, { search, template, status, range });
  let pagingClause = '';
  if (limit) {
    params.push(limit);
    const limitParam = params.length;
    params.push((page - 1) * limit);
    pagingClause = `LIMIT $${limitParam} OFFSET $${params.length}`;
  }
  return {
    params,
    sql: `
       ${jobRollupSql(where)}
       ORDER BY j.created_at DESC, j.id DESC
       ${pagingClause}`,
  };
}

function historyCountQuery({
  tenantId, range = {}, search = '', template = null, status = null,
}) {
  const params = [tenantId];
  const where = ['j.tenant_id = $1'];
  appendHistoryWhere(params, where, { search, template, status, range });
  return {
    params,
    sql: `SELECT COUNT(*)::int AS total
            FROM anvatrix.wa_broadcast_jobs j
           WHERE ${where.join(' AND ')}`,
  };
}

function historyTemplateOptionsQuery(tenantId) {
  return {
    params: [tenantId],
    sql: `SELECT template_name AS value, template_name AS label, COUNT(*)::int AS count
            FROM anvatrix.wa_broadcast_jobs
           WHERE tenant_id = $1
           GROUP BY template_name
           ORDER BY lower(template_name), template_name`,
  };
}

const RECIPIENT_DELIVERY_SQL = `COALESCE(
  ${DELIVERY_STATUS_SQL},
  CASE r.status
    WHEN 'blocked' THEN 'blocked'
    WHEN 'cancelled' THEN 'cancelled'
    ELSE 'pending'
  END
)`;

function normalizeRecipientLimit(v) {
  const n = Number.parseInt(String(v || ''), 10);
  return Number.isInteger(n) && n >= 1 && n <= 100 ? n : 50;
}

function recipientQuery({ tenantId, jobId, status = null, search = '', page = null, limit = null }) {
  const params = [tenantId, jobId];
  const where = ['r.tenant_id = $1', 'r.job_id = $2'];
  if (status) {
    if (status === 'failed') {
      params.push('failed');
      where.push(`(r.status = $${params.length} OR ${RECIPIENT_DELIVERY_SQL} = $${params.length})`);
    } else if (status === 'sent' || status === 'delivered' || status === 'read') {
      params.push(status);
      where.push(`${RECIPIENT_DELIVERY_SQL} = $${params.length}`);
    } else if (status === 'unknown') {
      params.push('sent');
      where.push(`${RECIPIENT_DELIVERY_SQL} = $${params.length}`);
    } else {
      params.push(status);
      where.push(`r.status = $${params.length}`);
    }
  }
  if (search) {
    params.push(`%${search}%`);
    where.push(`(
      COALESCE(c.name, '') ILIKE $${params.length}
      OR COALESCE(c.phone_e164, '') ILIKE $${params.length}
      OR COALESCE(r.reason, '') ILIKE $${params.length}
      OR COALESCE(r.detail, '') ILIKE $${params.length}
      OR COALESCE(to_jsonb(r)->>'delivery_error_code', '') ILIKE $${params.length}
      OR COALESCE(to_jsonb(r)->>'delivery_error_detail', '') ILIKE $${params.length}
    )`);
  }
  const fromWhere = `
      FROM anvatrix.wa_broadcast_recipients r
      JOIN anvatrix.wa_broadcast_jobs j
        ON j.tenant_id = r.tenant_id AND j.id = r.job_id
      LEFT JOIN anvatrix.customers c
        ON c.tenant_id = r.tenant_id AND c.id = r.customer_id
      LEFT JOIN anvatrix.customer_communications cc
        ON cc.tenant_id = r.tenant_id AND cc.id = r.comm_id
     WHERE ${where.join(' AND ')}`;
  const filterParams = [...params];
  let paging = '';
  if (page !== null && limit !== null) {
    params.push(limit);
    const limitParam = params.length;
    params.push((page - 1) * limit);
    paging = ` LIMIT $${limitParam} OFFSET $${params.length}`;
  }
  return {
    params,
    filterParams,
    countSql: `SELECT COUNT(*)::int AS total ${fromWhere}`,
    sql: `SELECT r.id,
                 r.customer_id,
                 c.name,
                 c.phone_e164 AS phone,
                 r.status,
                 ${RECIPIENT_DELIVERY_SQL} AS delivery_status,
                 COALESCE(r.reason, NULLIF(to_jsonb(r)->>'delivery_error_code', '')) AS reason,
                 COALESCE(r.detail, NULLIF(to_jsonb(r)->>'delivery_error_detail', '')) AS detail,
                 r.sent_at,
                 NULLIF(to_jsonb(r)->>'delivered_at', '')::timestamptz AS delivered_at,
                 NULLIF(to_jsonb(r)->>'read_at', '')::timestamptz AS read_at,
                 r.updated_at
            ${fromWhere}
           ORDER BY r.created_at DESC, r.id DESC${paging}`,
  };
}

// GET /v1/whatsapp/broadcasts - recent jobs for the tenant.
router.get('/', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = historyListQuerySchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const page = parsed.data.page ? Number(parsed.data.page) : 1;
  const limit = parsed.data.limit ? Number(parsed.data.limit) : 25;
  const filters = historyFilters(parsed.data);
  try {
    if (!(await broadcastTablesReady(req.db))) {
      return res.json({ jobs: [], page, limit, total: 0 });
    }
    const q = jobsQuery({ tenantId: req.auth.tenantId, limit, page, ...filters });
    const countQ = historyCountQuery({ tenantId: req.auth.tenantId, ...filters });
    const totalResult = await req.db.query(countQ.sql, countQ.params);
    const { rows } = await req.db.query(q.sql, q.params);
    return res.json({
      jobs: rows,
      page,
      limit,
      total: totalResult.rows[0] ? totalResult.rows[0].total : 0,
    });
  } catch (e) {
    return next(e);
  }
});

// Complete tenant-scoped Template catalogue for the history filter. Historical names are read from
// jobs so a deleted or renamed template remains filterable; never infer options from the visible page.
router.get('/filter-options', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await broadcastTablesReady(req.db))) return res.json({ templates: [] });
    const q = historyTemplateOptionsQuery(req.auth.tenantId);
    const { rows } = await req.db.query(q.sql, q.params);
    return res.json({ templates: rows });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/whatsapp/broadcasts/metrics - date-range KPI summary.
router.get('/metrics', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    if (!(await broadcastTablesReady(req.db))) {
      return res.json({ metrics: {
        total_jobs: 0, total_recipients: 0, queued_count: 0, sent_count: 0,
        delivered_count: 0, read_count: 0, unknown_count: 0, response_count: 0, failed_count: 0, blocked_count: 0,
      } });
    }
    const q = jobsQuery({ tenantId: req.auth.tenantId, limit: null, range: dateRange(req) });
    const { rows } = await req.db.query(
      `WITH job_rollup AS (${q.sql})
       SELECT COUNT(*)::int AS total_jobs,
              COALESCE(SUM(total_count), 0)::int AS total_recipients,
              COALESCE(SUM(queued_count), 0)::int AS queued_count,
              COALESCE(SUM(sent_count), 0)::int AS sent_count,
              COALESCE(SUM(delivered_count), 0)::int AS delivered_count,
              COALESCE(SUM(read_count), 0)::int AS read_count,
              COALESCE(SUM(unknown_count), 0)::int AS unknown_count,
              COALESCE(SUM(response_count), 0)::int AS response_count,
              COALESCE(SUM(failed_count), 0)::int AS failed_count,
              COALESCE(SUM(blocked_count), 0)::int AS blocked_count
         FROM job_rollup`,
      q.params,
    );
    return res.json({ metrics: rows[0] || {} });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/whatsapp/broadcasts/export - date-range CSV report.
router.get('/export', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = historyExportQuerySchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const filters = historyFilters(parsed.data);
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const q = jobsQuery({ tenantId: req.auth.tenantId, limit: null, ...filters });
    const { rows } = await req.db.query(q.sql, q.params);
    const header = [
      'campaign_id', 'campaign_name', 'created_at', 'template', 'language', 'message_type', 'status',
      'total', 'queued', 'sent', 'delivered', 'read', 'unknown', 'responses', 'failed', 'blocked', 'last_error',
    ];
    const lines = [header.join(',')];
    for (const row of rows) {
      lines.push([
        row.id,
        row.name || row.template_name,
        row.created_at ? new Date(row.created_at).toISOString() : '',
        row.template_name,
        row.language,
        row.message_type,
        row.status,
        row.total_count,
        row.queued_count,
        row.sent_count,
        row.delivered_count,
        row.read_count,
        row.unknown_count,
        row.response_count,
        row.failed_count,
        row.blocked_count,
        row.last_error,
      ].map(csvCell).join(','));
    }
    res.setHeader('content-type', 'text/csv; charset=utf-8');
    res.setHeader('content-disposition', 'attachment; filename="whatsapp-campaign-report.csv"');
    return res.send(lines.join('\n'));
  } catch (e) {
    return next(e);
  }
});

// GET /v1/whatsapp/broadcasts/:id/recipients/export - all matching recipient outcomes.
router.get('/:id/recipients/export', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_broadcast_id' });
  const rawStatus = String(req.query.status || '').trim().toLowerCase();
  if (rawStatus && !RECIPIENT_STATUSES.has(rawStatus)) {
    return res.status(400).json({ error: 'invalid_status' });
  }
  const search = String(req.query.search || '').trim().slice(0, 160);
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const job = await req.db.query(
      `SELECT id FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1 AND id = $2 LIMIT 1`,
      [req.auth.tenantId, id],
    );
    if (!job.rows.length) return res.status(404).json({ error: 'not_found' });

    const q = recipientQuery({
      tenantId: req.auth.tenantId,
      jobId: id,
      status: rawStatus || null,
      search,
    });
    const { rows } = await req.db.query(q.sql, q.params);
    const header = [
      'recipient_id', 'customer_id', 'name', 'phone', 'send_status', 'delivery_status',
      'reason', 'detail', 'sent_at', 'delivered_at', 'read_at', 'updated_at',
    ];
    const lines = [header.join(',')];
    for (const row of rows) {
      lines.push([
        row.id,
        row.customer_id,
        row.name,
        row.phone,
        row.status,
        row.delivery_status,
        row.reason,
        row.detail,
        row.sent_at ? new Date(row.sent_at).toISOString() : '',
        row.delivered_at ? new Date(row.delivered_at).toISOString() : '',
        row.read_at ? new Date(row.read_at).toISOString() : '',
        row.updated_at ? new Date(row.updated_at).toISOString() : '',
      ].map(csvCell).join(','));
    }
    res.setHeader('content-type', 'text/csv; charset=utf-8');
    res.setHeader(
      'content-disposition',
      `attachment; filename="whatsapp-campaign-${id}-recipients.csv"`,
    );
    return res.send(lines.join('\n'));
  } catch (e) {
    return next(e);
  }
});

// GET /v1/whatsapp/broadcasts/:id/recipients - tenant-scoped, paged delivery ledger.
router.get('/:id/recipients', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_broadcast_id' });
  const rawStatus = String(req.query.status || '').trim().toLowerCase();
  if (rawStatus && !RECIPIENT_STATUSES.has(rawStatus)) {
    return res.status(400).json({ error: 'invalid_status' });
  }
  const page = normalizePage(req.query.page);
  const limit = normalizeRecipientLimit(req.query.limit);
  const search = String(req.query.search || '').trim().slice(0, 160);
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const job = await req.db.query(
      `SELECT id FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1 AND id = $2 LIMIT 1`,
      [req.auth.tenantId, id],
    );
    if (!job.rows.length) return res.status(404).json({ error: 'not_found' });

    const q = recipientQuery({
      tenantId: req.auth.tenantId,
      jobId: id,
      status: rawStatus || null,
      search,
      page,
      limit,
    });
    const totalResult = await req.db.query(q.countSql, q.filterParams);
    const { rows } = await req.db.query(q.sql, q.params);
    return res.json({
      recipients: rows,
      page,
      limit,
      total: totalResult.rows[0] ? totalResult.rows[0].total : 0,
    });
  } catch (e) {
    return next(e);
  }
});

const preflightSchema = z.object({
  messageType: z.enum(['promo', 'transactional']).optional(),
  customerIds: z.array(z.string().uuid()).max(500).default([]),
  uploadedRecipients: z.array(z.object({
    phone: z.coerce.string().trim().min(1).max(40),
    name: z.string().trim().min(1).max(120).optional(),
  })).max(500).default([]),
}).strict();

// POST /v1/whatsapp/broadcasts/preflight — how this audience is likely to receive a MARKETING send.
// Counts, never names: engaged = the person has written to this business at least once; open window
// = they wrote within 24h. Read-only, no side effects, safe to call on every Review render.
router.post('/preflight', readLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = preflightSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  const ids = [...new Set(parsed.data.customerIds)];
  const uploaded = normalizeUploadedRecipients(parsed.data.uploadedRecipients);
  const phones = [...new Set(uploaded.valid.map((r) => r.phone))];
  try {
    if (!ids.length && !phones.length) {
      return res.json({
        total: 0, engaged: 0, never_engaged: 0, window_open: 0, do_not_contact: 0, opted_out: 0,
      });
    }
    // ONE pass over the audience: identity (by id or by phone) → consent flags → inbound history.
    const { rows } = await req.db.query(
      `WITH audience AS (
         SELECT c.id, c.phone_e164, c.do_not_contact, c.consent_whatsapp_promo, c.consent_whatsapp_txn
           FROM anvatrix.customers c
          WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
            AND (c.id = ANY($2::uuid[]) OR (cardinality($3::text[]) > 0 AND c.phone_e164 = ANY($3::text[])))
       ),
       inbound AS (
         SELECT cc.customer_id,
                MAX(cc.created_at) AS last_in
           FROM anvatrix.customer_communications cc
          WHERE cc.tenant_id = $1 AND cc.channel = 'whatsapp' AND cc.direction = 'inbound'
            AND cc.customer_id IN (SELECT id FROM audience)
          GROUP BY cc.customer_id
       )
       SELECT COUNT(*)::int AS known,
              COUNT(*) FILTER (WHERE a.phone_e164 = ANY($3::text[]))::int AS matched_phones,
              COUNT(i.customer_id)::int AS engaged,
              COUNT(*) FILTER (WHERE i.last_in >= now() - INTERVAL '24 hours')::int AS window_open,
              COUNT(*) FILTER (WHERE a.do_not_contact)::int AS do_not_contact,
              COUNT(*) FILTER (
                WHERE NOT (CASE WHEN $4::boolean THEN a.consent_whatsapp_promo ELSE a.consent_whatsapp_txn END)
              )::int AS opted_out
         FROM audience a
         LEFT JOIN inbound i ON i.customer_id = a.id`,
      [tenantId, ids, phones, (parsed.data.messageType || 'promo') === 'promo'],
    );
    const row = rows[0] || {};
    const known = Number(row.known || 0);
    // A pasted number that matches no CRM record has, by definition, never messaged this business.
    // Counting it separately keeps the total exact when the same person is both selected and pasted.
    const unknown = Math.max(0, phones.length - Number(row.matched_phones || 0));
    const total = known + unknown;
    const engaged = Number(row.engaged || 0);
    return res.json({
      total,
      engaged,
      never_engaged: Math.max(0, total - engaged),
      window_open: Number(row.window_open || 0),
      do_not_contact: Number(row.do_not_contact || 0),
      opted_out: Number(row.opted_out || 0),
      not_in_crm: unknown,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/whatsapp/broadcasts - enqueue selected customers for an approved template.
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const tenantId = req.auth.tenantId;
  const requestedIds = [...new Set(parsed.data.customerIds)];
  const uploaded = normalizeUploadedRecipients(parsed.data.uploadedRecipients);
  if (uploaded.invalid.length) {
    return res.status(400).json({ error: 'invalid_uploaded_recipients', invalid: uploaded.invalid.slice(0, 20) });
  }
  if (uploaded.valid.length && !parsed.data.confirmConsent) {
    return res.status(400).json({ error: 'consent_required' });
  }
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    const tplParams = [tenantId];
    let tplWhere;
    if (parsed.data.templateId) {
      tplParams.push(parsed.data.templateId);
      tplWhere = `id = $${tplParams.length}`;
    } else {
      tplParams.push(parsed.data.templateName);
      const nameIdx = tplParams.length;
      tplParams.push(parsed.data.language);
      tplWhere = `name = $${nameIdx} AND LOWER(language) = LOWER($${tplParams.length})`;
    }
    const { rows: templates } = await req.db.query(
      `SELECT id, name, language, category, body, status, variable_map, header_type, header_text, buttons
         FROM anvatrix.whatsapp_templates
        WHERE tenant_id = $1 AND ${tplWhere}
        LIMIT 1`,
      tplParams,
    );
    const template = templates[0];
    if (!template) return res.status(404).json({ error: 'template_not_found' });
    if (template.status !== 'approved') {
      return res.status(422).json({ error: 'template_not_approved', detail: template.status });
    }
    const messageType = parsed.data.messageType || inferredMessageType(template.category);
    if (!categoryMatchesMessageType(template.category, messageType)) {
      return res.status(422).json({
        error: 'template_category_message_type_mismatch',
        detail: `Template category ${template.category} must use ${inferredMessageType(template.category)}.`,
      });
    }
    const perSend = bulkUnsupportedReason(template);
    if (perSend) {
      return res.status(422).json({
        error: 'template_needs_per_send_input',
        detail: `This template needs a ${perSend} filled per message — send it from a conversation instead.`,
      });
    }
    const missing = validateBulkTemplate(template);
    if (missing) {
      return res.status(422).json({
        error: 'template_variables_not_mapped',
        detail: missing.join(', '),
      });
    }

    // Fail the whole launch before creating leads/consent rows or a 100-recipient job that the
    // worker can only fail one recipient at a time. The worker repeats this check at send time.
    const comms = await getTenantCommsConfig(tenantId);
    if (!whatsappConfigReady(comms)) {
      return res.status(409).json({
        error: 'whatsapp_not_configured',
        detail: 'Connect WhatsApp before launching a campaign.',
      });
    }

    let uploadedIds = [];
    try {
      uploadedIds = await resolveUploadedCustomers(req.db, tenantId, uploaded.valid, {
        userId: req.auth.userId,
      });
    } catch (e) {
      if (e instanceof PlanLimitError) {
        return res.status(402).json({
          error: e.message,
          resource: e.resource,
          limit: e.limit,
          current: e.current,
        });
      }
      throw e;
    }

    const found = await req.db.query(
      `SELECT id
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL AND id = ANY($2::uuid[])
        ORDER BY created_at DESC`,
      [tenantId, [...new Set([...requestedIds, ...uploadedIds])]],
    );
    const customerIds = found.rows.map((r) => r.id);
    if (!customerIds.length) return res.status(400).json({ error: 'no_customers' });
    // A1/P6: the consent attestation (confirmConsent) covers ONLY the uploaded numbers the sender
    // vouched for — NEVER CRM-selected leads (requestedIds), whose RECORDED consent must be honored.
    // (Was: force-granted to the full union, silently overriding a CRM lead's opt-out and forging a
    // `granted` audit row.) CRM leads without consent are instead blocked by the per-recipient
    // canSendWhatsApp gate at send time.
    if (parsed.data.confirmConsent) {
      const uploadedSet = new Set(uploadedIds);
      const consentIds = customerIds.filter((cid) => uploadedSet.has(cid));
      await grantBroadcastConsent(req.db, tenantId, consentIds, {
        messageType,
        userId: req.auth.userId,
      });
    }

    const { rows: jobs } = await req.db.query(
      `INSERT INTO anvatrix.wa_broadcast_jobs
         (tenant_id, template_id, name, template_name, language, message_type,
          total_count, queued_count, created_by)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $7, $8)
       RETURNING id, template_id, name, template_name, language, message_type, status,
                 total_count, queued_count, sent_count, failed_count, blocked_count,
                 created_by, created_at, started_at, finished_at, updated_at, last_error`,
      [tenantId, template.id, parsed.data.campaignName || null, template.name,
        template.language, messageType, customerIds.length, req.auth.userId],
    );
    const job = jobs[0];
    await req.db.query(
      `INSERT INTO anvatrix.wa_broadcast_recipients (tenant_id, job_id, customer_id)
       SELECT $1, $2, unnest($3::uuid[])
       ON CONFLICT (job_id, customer_id) DO NOTHING`,
      [tenantId, job.id, customerIds],
    );
    if (config.waBroadcasts.sweeperEnabled && Array.isArray(req.afterCommit)) {
      const kickLimit = Math.min(customerIds.length, config.waBroadcasts.batchLimit);
      req.afterCommit.push(() => tickBroadcasts({ tenantId, limit: kickLimit }));
    }
    return res.status(201).json({
      job,
      requested_count: requestedIds.length + uploaded.valid.length,
      queued_count: customerIds.length,
      uploaded_count: uploaded.valid.length,
      skipped_count: (requestedIds.length + uploaded.valid.length) - customerIds.length,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/whatsapp/broadcasts/:id/cancel - cancel remaining queued recipients.
router.post('/:id/cancel', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_broadcast_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const job = await req.db.query(
      `UPDATE anvatrix.wa_broadcast_jobs
          SET status = 'cancelled', finished_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status IN ('queued','running')
        RETURNING id`,
      [tenantId, id],
    );
    if (!job.rowCount) return res.status(404).json({ error: 'not_found' });
    await req.db.query(
      `UPDATE anvatrix.wa_broadcast_recipients
          SET status = 'cancelled', reason = 'cancelled_by_user', updated_at = now()
        WHERE tenant_id = $1 AND job_id = $2 AND status IN ('queued','sending')`,
      [tenantId, id],
    );
    const updated = await refreshJobStatus(req.db, tenantId, id);
    return res.json({ job: updated });
  } catch (e) {
    return next(e);
  }
});

// DELETE /v1/whatsapp/broadcasts/:id - remove a campaign from history.
// Deleting the job CASCADEs its wa_broadcast_recipients (FK ON DELETE CASCADE). The
// conversation rows in customer_communications are KEPT (they are the real sent
// messages in the thread) — matching delete-campaign-history.js's default. Tenant-scoped.
router.delete('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_broadcast_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await broadcastTablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const del = await req.db.query(
      `DELETE FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1 AND id = $2 RETURNING id`,
      [tenantId, id],
    );
    if (!del.rowCount) return res.status(404).json({ error: 'not_found' });
    return res.json({ ok: true, id });
  } catch (e) {
    return next(e);
  }
});

router._test = {
  jobsQuery,
  historyCountQuery,
  historyTemplateOptionsQuery,
  historyFilters,
  historyListQuerySchema,
  historyExportQuerySchema,
  recipientQuery,
  normalizePage,
  normalizeRecipientLimit,
  whatsappConfigReady,
};

module.exports = router;
