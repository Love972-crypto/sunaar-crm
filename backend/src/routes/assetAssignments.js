'use strict';

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const realtime = require('../services/realtime');
const eventBus = require('../services/eventBus');
const { safeAssetEventPayload } = require('../services/assetEventPayload');
const { dispatch } = require('../services/notify');
const logger = require('../logger');
const assets = require('../services/assets');

const router = express.Router();
const READ = requireRole('super_admin', 'admin', 'manager', 'user');
const ADMIN = requireRole('super_admin', 'admin');
// Self-service is available to every tenant employee persona, including an
// admin/manager acting on their own custody. The super-admin owner is excluded.
const SELF = requireRole('admin', 'manager', 'user');

const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((value) => {
  const date = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}, 'invalid_date');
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
const boolQuery = z.enum(['true', 'false']).transform((value) => value === 'true');
const listSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
  own_only: boolQuery.optional(),
  employee_id: z.string().uuid().optional(),
  asset_record_id: z.string().uuid().optional(),
  asset_type_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  status: z.enum([
    'pending_acknowledgement', 'active', 'return_pending',
    'replacement_pending', 'closed',
  ]).optional(),
  issue_date: ymd.optional(),
  issue_from: ymd.optional(),
  issue_to: ymd.optional(),
  q: z.string().trim().max(160).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.issue_date && (value.issue_from || value.issue_to)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['issue_date'],
      message: 'issue_date cannot be combined with issue_from or issue_to',
    });
  }
  if (value.issue_from && value.issue_to && value.issue_from > value.issue_to) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['issue_to'],
      message: 'issue_to must not precede issue_from',
    });
  }
});
const issueLineSchema = z.object({
  asset_record_id: z.string().uuid(),
  expected_revision: z.number().int().min(1),
  schema_version_id: z.string().uuid().optional(),
  quantity: z.coerce.number().positive().max(999999999).optional(),
  expected_return_date: ymd.nullable().optional(),
  field_values: fieldValues,
}).strict().superRefine((value, ctx) => requireRenderedSchema(value, ctx));
const batchSchema = z.object({
  employee_id: z.string().uuid(),
  issue_date: ymd,
  expected_return_date: ymd.nullable().optional(),
  note: z.string().trim().max(500).optional(),
  lines: z.array(issueLineSchema).min(1).max(50),
}).strict().superRefine((value, ctx) => {
  if (value.expected_return_date && value.expected_return_date < value.issue_date) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['expected_return_date'],
      message: 'must not precede issue_date',
    });
  }
  value.lines.forEach((line, index) => {
    if (line.expected_return_date && line.expected_return_date < value.issue_date) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['lines', index, 'expected_return_date'],
        message: 'must not precede issue_date',
      });
    }
  });
});
const acknowledgeSchema = z.object({
  expected_revision: z.number().int().min(1),
  response: z.enum(['acknowledge', 'dispute']),
  note: z.string().trim().max(500).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.response === 'dispute' && !value.note) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['note'], message: 'required on dispute' });
  }
});
const returnSchema = z.object({
  expected_revision: z.number().int().min(1),
  expected_asset_revision: z.number().int().min(1),
  schema_version_id: z.string().uuid().optional(),
  outcome: z.enum([
    'returned_to_stock', 'sent_for_repair', 'written_off', 'lost', 'employee_keeps',
  ]),
  note: z.string().trim().max(500).optional(),
  field_values: fieldValues,
}).strict().superRefine((value, ctx) => {
  requireRenderedSchema(value, ctx);
  if (value.outcome === 'employee_keeps' && (!value.note || value.note.length < 2)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['note'],
      message: 'waiver_reason_required',
    });
  }
});
const transferSchema = z.object({
  expected_revision: z.number().int().min(1),
  expected_asset_revision: z.number().int().min(1),
  employee_id: z.string().uuid(),
  expected_return_date: ymd.nullable().optional(),
  note: z.string().trim().max(500).optional(),
}).strict();
const recoverySchema = z.object({
  amount: z.union([z.string(), z.number()]),
  reason: z.string().trim().min(2).max(1000),
}).strict();
const replaceSchema = z.object({
  old_asset_record_id: z.string().uuid(),
  new_asset_record_id: z.string().uuid(),
  expected_revision: z.number().int().min(1),
  expected_old_asset_revision: z.number().int().min(1),
  expected_new_asset_revision: z.number().int().min(1),
  old_item_outcome: z.enum([
    'returned_to_stock', 'sent_for_repair', 'written_off', 'lost', 'employee_keeps',
  ]),
  expected_return_date: ymd.nullable().optional(),
  note: z.string().trim().max(500).optional(),
  return_schema_version_id: z.string().uuid().optional(),
  replacement_schema_version_id: z.string().uuid().optional(),
  return_field_values: fieldValues,
  replacement_field_values: fieldValues,
  recovery: recoverySchema.optional(),
}).strict().superRefine((value, ctx) => {
  requireRenderedSchema(value, ctx, 'return_field_values', 'return_schema_version_id');
  requireRenderedSchema(
    value, ctx, 'replacement_field_values', 'replacement_schema_version_id',
  );
  if (value.old_item_outcome === 'employee_keeps' && (!value.note || value.note.length < 2)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['note'],
      message: 'waiver_reason_required',
    });
  }
});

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

async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT asset_assignment_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT asset_assignment_notify');
  } catch (error) {
    await req.db.query('ROLLBACK TO SAVEPOINT asset_assignment_notify').catch(() => {});
    logger.warn({ err: error.message }, '[asset assignment notify] soft-failed');
  }
}

async function notifyIssued(req, assignment) {
  if (!assignment.employee_id) return;
  await notifySafe(req, () => dispatch(req, {
    recipients: [assignment.employee_id],
    eventType: 'asset.issued',
    title: 'Asset assigned',
    body: 'A company asset has been assigned to you. Please review the handover.',
    deepLink: `anvatrix://asset-assignment/${assignment.id}`,
    payload: { assignment_id: assignment.id, status: assignment.status },
  }));
}

async function emit(req, eventType, entityId, payload) {
  const { revision, ...metadata } = payload;
  await eventBus.emit(req, {
    eventType,
    entityType: 'asset_assignment',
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
    return res.json(await assets.listAssignments(req.db, req.auth, parsed.data));
  } catch (error) { return domainFailure(error, res, next); }
});

router.get('/filter-options', readLimiter, authRequired, tenantContext, READ,
  async (req, res, next) => {
    try {
      if (!(await ready(req, res))) return undefined;
      return res.json(await assets.assetFilterOptions(req.db, req.auth, 'assignments'));
    } catch (error) { return domainFailure(error, res, next); }
  });

router.get('/:id', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await ready(req, res))) return undefined;
    const assignment = await assets.getAssignmentDetail(req.db, req.auth, req.params.id);
    return res.json({ assignment });
  } catch (error) { return domainFailure(error, res, next); }
});

router.post('/batch', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    const parsed = batchSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.issueBatch(req.db, req.auth, parsed.data);
      for (const assignment of result.assignments) {
        // eslint-disable-next-line no-await-in-loop
        await emit(req, 'asset.issued', assignment.id, {
          assignment_id: assignment.id, status: assignment.status, revision: assignment.revision,
        });
        // eslint-disable-next-line no-await-in-loop
        await notifyIssued(req, assignment);
      }
      realtime.emitAfterCommit(req, 'assets');
      return res.status(201).json({ assignments: result.assignments });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/acknowledge', writeLimiter, authRequired, tenantContext, SELF,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = acknowledgeSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const assignment = await assets.acknowledgeAssignment(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.acknowledged', assignment.id, {
        assignment_id: assignment.id,
        status: assignment.acknowledgement_state,
        revision: assignment.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ assignment });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/return', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = returnSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.returnAssignment(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.returned', result.assignment.id, {
        assignment_id: result.assignment.id,
        status: 'closed',
        reason_category: parsed.data.outcome,
        revision: result.assignment.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json(result);
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/transfer', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = transferSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.transferAssignment(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.transferred', result.assignment.id, {
        from_assignment_id: req.params.id,
        assignment_id: result.assignment.id,
        status: result.assignment.status,
        revision: result.assignment.revision,
      });
      await notifyIssued(req, result.assignment);
      realtime.emitAfterCommit(req, 'assets');
      return res.json(result);
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/replace', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = replaceSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.replaceAssignment(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.replaced', result.assignment.id, {
        replaced_assignment_id: req.params.id,
        assignment_id: result.assignment.id,
        status: result.assignment.status,
        revision: result.assignment.revision,
      });
      await notifyIssued(req, result.assignment);
      if (result.recovery && result.recovery.employee_id) {
        await notifySafe(req, () => dispatch(req, {
          recipients: [result.recovery.employee_id],
          eventType: 'asset.recovery_proposed',
          title: 'Asset recovery proposed',
          body: 'A recovery was proposed for an asset incident. Please review and respond.',
          deepLink: `anvatrix://asset-recovery/${result.recovery.id}`,
          payload: { recovery_id: result.recovery.id, status: result.recovery.status },
        }));
      }
      realtime.emitAfterCommit(req, 'assets');
      return res.json(result);
    } catch (error) { return domainFailure(error, res, next); }
  });

router.__assetTest = Object.freeze({ listSchema, batchSchema, acknowledgeSchema, returnSchema, replaceSchema });

module.exports = router;
