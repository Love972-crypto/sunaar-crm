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

const boolQuery = z.enum(['true', 'false']).transform((value) => value === 'true');
const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((value) => {
  const date = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}, 'invalid_date');
const fieldValues = z.record(z.string().uuid(), z.unknown()).optional();
function requireRenderedSchema(value, ctx) {
  if (value.field_values !== undefined && value.schema_version_id === undefined) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['schema_version_id'],
      message: 'schema_version_id is required with field_values',
    });
  }
}
const listSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
  own_only: boolQuery.optional(),
  employee_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  request_type: z.enum(['return', 'repair', 'incident', 'replacement']).optional(),
  status: z.enum(['pending', 'approved', 'rejected', 'fulfilled', 'cancelled']).optional(),
  requested_on: ymd.optional(),
  requested_from: ymd.optional(),
  requested_to: ymd.optional(),
  q: z.string().trim().max(160).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.requested_on && (value.requested_from || value.requested_to)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['requested_on'],
      message: 'requested_on cannot be combined with requested_from or requested_to',
    });
  }
  if (value.requested_from && value.requested_to && value.requested_from > value.requested_to) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['requested_to'],
      message: 'requested_to must not precede requested_from',
    });
  }
});
const createSchema = z.object({
  assignment_id: z.string().uuid(),
  expected_assignment_revision: z.number().int().min(1),
  schema_version_id: z.string().uuid().optional(),
  request_type: z.enum(['return', 'repair', 'incident', 'replacement']),
  field_values: fieldValues,
}).strict().superRefine(requireRenderedSchema);
const cancelSchema = z.object({
  expected_revision: z.number().int().min(1),
}).strict();
const decisionSchema = z.object({
  expected_revision: z.number().int().min(1),
  decision: z.enum(['approve', 'reject']),
  reason: z.string().trim().max(1000).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.decision === 'reject' && !value.reason) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['reason'], message: 'required on reject' });
  }
});
const fulfilSchema = z.object({
  expected_revision: z.number().int().min(1),
  note: z.string().trim().max(1000).optional(),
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

async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT asset_request_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT asset_request_notify');
  } catch (error) {
    await req.db.query('ROLLBACK TO SAVEPOINT asset_request_notify').catch(() => {});
    logger.warn({ err: error.message }, '[asset request notify] soft-failed');
  }
}

async function approverRecipients(db, tenantId, branchId) {
  const params = [tenantId];
  let manager = '';
  if (branchId) {
    params.push(branchId);
    manager = `OR (role='manager' AND branch_id=$${params.length})`;
  }
  const { rows } = await db.query(
    `SELECT id FROM anvatrix.users
      WHERE tenant_id=$1 AND is_active
        AND (role IN ('admin','super_admin') ${manager})`,
    params,
  );
  return rows.map((row) => row.id);
}

async function emit(req, eventType, entityId, payload) {
  const { revision, ...metadata } = payload;
  await eventBus.emit(req, {
    eventType,
    entityType: 'asset_request',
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
    return res.json(await assets.listRequests(req.db, req.auth, parsed.data));
  } catch (error) { return domainFailure(error, res, next); }
});

router.get('/filter-options', readLimiter, authRequired, tenantContext, READ,
  async (req, res, next) => {
    try {
      if (!(await ready(req, res))) return undefined;
      return res.json(await assets.assetFilterOptions(req.db, req.auth, 'requests'));
    } catch (error) { return domainFailure(error, res, next); }
  });

router.get('/:id', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await ready(req, res))) return undefined;
    const request = await assets.getRequestDetail(req.db, req.auth, req.params.id);
    return res.json({ request });
  } catch (error) { return domainFailure(error, res, next); }
});

router.post('/', writeLimiter, authRequired, tenantContext, SELF,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const result = await assets.createRequest(req.db, req.auth, parsed.data);
      const request = result.request;
      await emit(req, 'asset.request_created', request.id, {
        request_id: request.id,
        reason_category: request.request_type,
        status: request.status,
        revision: request.revision,
      });
      await notifySafe(req, async () => {
        const recipients = await approverRecipients(
          req.db, req.auth.tenantId, result.assignment.branch_id,
        );
        await dispatch(req, {
          recipients,
          eventType: 'asset.request_created',
          title: 'New asset request',
          body: 'An employee submitted an asset return, repair or replacement request.',
          deepLink: `anvatrix://asset-admin-request/${request.id}`,
          payload: {
            request_id: request.id,
            reason_category: request.request_type,
            status: request.status,
          },
        });
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.status(201).json({ request });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/cancel', writeLimiter, authRequired, tenantContext, SELF,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = cancelSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const request = await assets.cancelRequest(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.request_cancelled', request.id, {
        request_id: request.id, status: request.status, revision: request.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ request });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/decision', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = decisionSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const request = await assets.decideRequest(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.request_decided', request.id, {
        request_id: request.id, status: request.status, revision: request.revision,
      });
      if (request.employee_id) {
        await notifySafe(req, () => dispatch(req, {
          recipients: [request.employee_id],
          eventType: 'asset.request_decided',
          title: request.status === 'approved' ? 'Asset request approved' : 'Asset request rejected',
          body: request.status === 'approved'
            ? 'Your asset request was approved and is waiting for fulfilment.'
            : 'Your asset request was rejected. Open it to review the decision.',
          deepLink: `anvatrix://asset-request/${request.id}`,
          payload: { request_id: request.id, status: request.status },
        }));
      }
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ request });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/fulfil', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = fulfilSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const request = await assets.fulfilRequest(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.request_fulfilled', request.id, {
        request_id: request.id, status: request.status, revision: request.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ request });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.__assetTest = Object.freeze({
  listSchema,
  createSchema,
  decisionSchema,
  fulfilSchema,
  approverRecipients,
});

module.exports = router;
