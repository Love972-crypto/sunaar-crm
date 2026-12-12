'use strict';

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const { once } = require('node:events');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const realtime = require('../services/realtime');
const eventBus = require('../services/eventBus');
const { safeAssetEventPayload } = require('../services/assetEventPayload');
const assets = require('../services/assets');

const router = express.Router();
const READ = requireRole('super_admin', 'admin', 'manager');
const METRICS_READ = requireRole('super_admin', 'admin', 'manager', 'user');
const ADMIN = requireRole('super_admin', 'admin');

const readLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 120,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const writeLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 30,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const own = (value) => value === 'true' || value === true;
const FIELD_FILTER_OPERATORS = [
  'equals', 'not_equals', 'contains', 'greater_than', 'greater_than_or_equal',
  'less_than', 'less_than_or_equal', 'is_set', 'is_not_set', 'any_of',
];
const fieldFilterSchema = z.object({
  field_id: z.string().uuid(),
  operator: z.enum(FIELD_FILTER_OPERATORS).default('equals'),
  value: z.unknown().optional(),
}).strict().superRefine((value, ctx) => {
  if (!['is_set', 'is_not_set'].includes(value.operator) && value.value === undefined) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['value'], message: 'value is required' });
  }
});

function decodeFieldFilters(value) {
  if (value === undefined) return undefined;
  let parsed = value;
  if (typeof value === 'string') {
    if (value.length > 12000) return null;
    try { parsed = JSON.parse(value); } catch (_) { return null; }
  }
  if (parsed && !Array.isArray(parsed) && typeof parsed === 'object') {
    parsed = Object.entries(parsed).map(([fieldId, rule]) => {
      if (rule && typeof rule === 'object' && !Array.isArray(rule)
          && Object.prototype.hasOwnProperty.call(rule, 'operator')) {
        return { field_id: fieldId, ...rule };
      }
      return { field_id: fieldId, operator: 'equals', value: rule };
    });
  }
  return parsed;
}

const boolQuery = z.enum(['true', 'false']).transform((value) => value === 'true');
const ymdQuery = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((value) => {
  const date = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}, 'invalid_date');
const metricsSchema = z.object({
  own_only: boolQuery.optional(),
  mine: boolQuery.optional(),
  // Reserved for the typed client/Employee 360. V1 overview metrics remain
  // branch/company scoped unless the caller explicitly requests their own data.
  employee_id: z.string().uuid().optional(),
}).strict();
const listSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
  q: z.string().trim().max(160).optional(),
  asset_type_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  tracking_mode: z.enum(['serialized', 'quantity']).optional(),
  available_only: boolQuery.optional(),
  operational_status: z.enum([
    'available', 'partially_assigned', 'fully_assigned', 'assigned',
    'return_pending', 'in_repair', 'lost', 'written_off', 'retired',
  ]).optional(),
  updated_on: ymdQuery.optional(),
  updated_from: ymdQuery.optional(),
  updated_to: ymdQuery.optional(),
  field_filters: z.preprocess(decodeFieldFilters,
    z.array(fieldFilterSchema).max(20)).optional(),
  sort_field_id: z.string().uuid().optional(),
  sort_direction: z.enum(['asc', 'desc']).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.updated_on && (value.updated_from || value.updated_to)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['updated_on'],
      message: 'updated_on cannot be combined with updated_from or updated_to',
    });
  }
  if (value.updated_from && value.updated_to && value.updated_from > value.updated_to) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['updated_to'],
      message: 'updated_to must not precede updated_from',
    });
  }
  if ((value.field_filters?.length || value.sort_field_id) && !value.asset_type_id) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['asset_type_id'],
      message: 'asset_type_id is required for custom field filters and sorting',
    });
  }
  if (value.sort_direction && !value.sort_field_id) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['sort_field_id'],
      message: 'sort_field_id is required with sort_direction',
    });
  }
});
const timelineSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(100).default(50),
}).strict();
const fieldValues = z.record(z.string().uuid(), z.unknown()).optional();
function requireRenderedSchema(value, ctx, valuesKey = 'field_values', versionKey = 'schema_version_id') {
  if (value[valuesKey] !== undefined && value[versionKey] === undefined) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: [versionKey],
      message: `${versionKey} is required with ${valuesKey}`,
    });
  }
}
const createSchema = z.object({
  asset_type_id: z.string().uuid(),
  schema_version_id: z.string().uuid().optional(),
  asset_code: z.string().trim().min(1).max(80)
    .regex(/^[A-Za-z0-9][A-Za-z0-9._\/-]*$/).optional(),
  branch_id: z.string().uuid().nullable().optional(),
  location: z.string().trim().max(200).nullable().optional(),
  opening_quantity: z.coerce.number().min(0).max(999999999).optional(),
  opening_reason: z.string().trim().max(500).optional(),
  field_values: fieldValues,
}).strict().superRefine((value, ctx) => requireRenderedSchema(value, ctx));
const patchSchema = z.object({
  expected_revision: z.number().int().min(1),
  schema_version_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().nullable().optional(),
  location: z.string().trim().max(200).nullable().optional(),
  operational_status: z.enum(['available', 'in_repair', 'lost', 'written_off']).optional(),
  field_values: fieldValues,
}).strict().superRefine((value, ctx) => requireRenderedSchema(value, ctx))
  .refine((value) => Object.keys(value).some((key) => key !== 'expected_revision'), {
  message: 'empty_patch',
  });
const adjustmentSchema = z.object({
  expected_revision: z.number().int().min(1),
  movement_type: z.enum(['stock_in', 'adjustment', 'write_off']),
  quantity_delta: z.coerce.number().min(-999999999).max(999999999),
  reason: z.string().trim().min(2).max(500),
}).strict().superRefine((value, ctx) => {
  if (value.quantity_delta === 0) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['quantity_delta'], message: 'must be non-zero' });
  }
  if (value.movement_type === 'stock_in' && value.quantity_delta < 0) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['quantity_delta'], message: 'stock_in must be positive' });
  }
  if (value.movement_type === 'write_off' && value.quantity_delta > 0) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['quantity_delta'], message: 'write_off must be negative' });
  }
});
const repairCompleteSchema = z.object({
  assignment_id: z.string().uuid(),
  expected_revision: z.number().int().min(1),
  reason: z.string().trim().min(2).max(500),
}).strict();
const retireSchema = z.object({
  expected_revision: z.number().int().min(1),
  reason: z.string().trim().min(2).max(500),
  reason_category: z.string().trim().min(1).max(80).optional(),
}).strict();

function requireIdempotencyKey(req, res, next) {
  if (!req.get('Idempotency-Key')) return res.status(400).json({ error: 'idempotency_key_required' });
  return next();
}

function invalid(res, kind, parsed) {
  return res.status(400).json({ error: `invalid_${kind}`, details: parsed.error.flatten() });
}

function domainFailure(error, res, next) {
  if (!(error instanceof assets.AssetDomainError)) return next(error);
  const body = { error: error.code };
  if (error.details !== undefined) body.details = error.details;
  return res.status(error.status).json(body);
}

async function ready(req, res) {
  if (await assets.tablesReady(req.db)) return true;
  res.status(503).json({ error: 'not_migrated' });
  return false;
}

async function emit(req, eventType, entityId, payload) {
  const { revision, ...metadata } = payload;
  await eventBus.emit(req, {
    eventType,
    entityType: 'asset',
    entityId,
    payload: safeAssetEventPayload(metadata),
    dedupeKey: `${eventType}:${entityId}:${revision || payload.status || 'once'}`,
  });
}

router.get('/', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return invalid(res, 'query', parsed);
  try {
    if (!(await ready(req, res))) return undefined;
    return res.json(await assets.listAssets(req.db, req.auth, parsed.data));
  } catch (error) { return domainFailure(error, res, next); }
});

router.get('/metrics', readLimiter, authRequired, tenantContext, METRICS_READ, async (req, res, next) => {
  const parsed = metricsSchema.safeParse(req.query);
  if (!parsed.success) return invalid(res, 'query', parsed);
  try {
    if (!(await ready(req, res))) return undefined;
    const requestedOwn = parsed.data.own_only === true || parsed.data.mine === true;
    return res.json(await assets.assetMetrics(req.db, req.auth, { own_only: requestedOwn }));
  } catch (error) { return domainFailure(error, res, next); }
});

router.get('/filter-options', readLimiter, authRequired, tenantContext, READ,
  async (req, res, next) => {
    try {
      if (!(await ready(req, res))) return undefined;
      return res.json(await assets.assetFilterOptions(req.db, req.auth, 'register'));
    } catch (error) { return domainFailure(error, res, next); }
  });

// Literal route must remain above /:id. It deliberately ignores page/limit and
// streams every row matching the same register filters.
router.get('/export.csv', readLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) return invalid(res, 'query', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const exported = await assets.prepareAssetExport(req.db, req.auth, parsed.data);
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', 'attachment; filename="asset-register.csv"');
      res.write(`\uFEFF${exported.header}\r\n`);
      for (const row of exported.rows) {
        if (res.destroyed) break;
        if (!res.write(`${exported.line(row)}\r\n`)) {
          // eslint-disable-next-line no-await-in-loop
          await once(res, 'drain');
        }
      }
      return res.end();
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const asset = await assets.createAsset(req.db, req.auth, parsed.data);
      await emit(req, 'asset.created', asset.id, { status: asset.operational_status, revision: asset.revision });
      realtime.emitAfterCommit(req, 'assets');
      return res.status(201).json({ asset });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.get('/:id', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await ready(req, res))) return undefined;
    return res.json({ asset: await assets.getAssetDetail(req.db, req.auth, req.params.id) });
  } catch (error) { return domainFailure(error, res, next); }
});

router.patch('/:id', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const asset = await assets.patchAsset(req.db, req.auth, req.params.id, parsed.data);
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ asset });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.get('/:id/timeline', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  const parsed = timelineSchema.safeParse(req.query);
  if (!parsed.success) return invalid(res, 'query', parsed);
  try {
    if (!(await ready(req, res))) return undefined;
    return res.json(await assets.getAssetTimeline(req.db, req.auth, req.params.id, parsed.data));
  } catch (error) { return domainFailure(error, res, next); }
});

router.post('/:id/stock-adjustments', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = adjustmentSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const asset = await assets.adjustStock(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.stock_adjusted', asset.id, {
        reason_category: parsed.data.movement_type,
        status: asset.operational_status,
        revision: asset.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ asset });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/repair-complete', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = repairCompleteSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.completeRepair(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.repair_completed', result.asset.id, {
        assignment_id: result.repair.assignment_id,
        reason_category: 'repair_completed',
        status: result.asset.operational_status,
        revision: result.asset.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json(result);
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/retire', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = retireSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const asset = await assets.retireAsset(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.retired', asset.id, {
        reason_category: parsed.data.reason_category || 'retired',
        status: 'retired',
        revision: asset.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ asset });
    } catch (error) { return domainFailure(error, res, next); }
  });

// Exported only for focused route tests; ignored by server wiring.
router.__assetTest = Object.freeze({
  own,
  metricsSchema,
  listSchema,
  fieldFilterSchema,
  decodeFieldFilters,
  createSchema,
  patchSchema,
  adjustmentSchema,
  repairCompleteSchema,
  exportAdminGuard: ADMIN,
});

module.exports = router;
