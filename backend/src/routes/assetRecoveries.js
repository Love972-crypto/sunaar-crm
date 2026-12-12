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
const listSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
  own_only: boolQuery.optional(),
  employee_id: z.string().uuid().optional(),
  status: z.enum([
    'proposed', 'acknowledged', 'disputed', 'approved', 'waived',
    'partially_applied', 'settled', 'cancelled',
  ]).optional(),
}).strict();
const createSchema = z.object({
  assignment_id: z.string().uuid(),
  expected_assignment_revision: z.number().int().min(1),
  amount: z.union([z.string(), z.number()]),
  reason: z.string().trim().min(2).max(1000),
}).strict();
const respondSchema = z.object({
  expected_revision: z.number().int().min(1),
  response: z.enum(['acknowledge', 'dispute']),
  note: z.string().trim().max(1000).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.response === 'dispute' && !value.note) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['note'], message: 'required on dispute' });
  }
});
const decisionSchema = z.object({
  expected_revision: z.number().int().min(1),
  decision: z.enum(['approve', 'waive']),
  reason: z.string().trim().max(1000).optional(),
  override_reason: z.string().trim().max(1000).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.decision === 'waive' && !value.reason) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['reason'], message: 'required on waive' });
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
    await req.db.query('SAVEPOINT asset_recovery_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT asset_recovery_notify');
  } catch (error) {
    await req.db.query('ROLLBACK TO SAVEPOINT asset_recovery_notify').catch(() => {});
    logger.warn({ err: error.message }, '[asset recovery notify] soft-failed');
  }
}

async function emit(req, eventType, entityId, payload) {
  const { revision, ...metadata } = payload;
  await eventBus.emit(req, {
    eventType,
    entityType: 'asset_recovery',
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
    return res.json(await assets.listRecoveries(req.db, req.auth, parsed.data));
  } catch (error) { return domainFailure(error, res, next); }
});

router.get('/:id', readLimiter, authRequired, tenantContext, READ, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await ready(req, res))) return undefined;
    const recovery = await assets.getRecoveryDetail(req.db, req.auth, req.params.id);
    return res.json({ recovery });
  } catch (error) { return domainFailure(error, res, next); }
});

router.post('/', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    const parsed = createSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const recovery = await assets.createRecovery(req.db, req.auth, parsed.data);
      await emit(req, 'asset.recovery_proposed', recovery.id, {
        recovery_id: recovery.id, status: recovery.status, revision: recovery.revision,
      });
      if (recovery.employee_id) {
        await notifySafe(req, () => dispatch(req, {
          recipients: [recovery.employee_id],
          eventType: 'asset.recovery_proposed',
          title: 'Asset recovery proposed',
          body: 'A recovery was proposed for an asset incident. Please review and respond.',
          deepLink: `anvatrix://asset-recovery/${recovery.id}`,
          payload: { recovery_id: recovery.id, status: recovery.status },
        }));
      }
      realtime.emitAfterCommit(req, 'assets');
      return res.status(201).json({ recovery });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/respond', writeLimiter, authRequired, tenantContext, SELF,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = respondSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const recovery = await assets.respondRecovery(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.recovery_employee_responded', recovery.id, {
        recovery_id: recovery.id, status: recovery.status, revision: recovery.revision,
      });
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ recovery });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.post('/:id/decision', writeLimiter, authRequired, tenantContext, ADMIN,
  requireIdempotencyKey, idempotency, async (req, res, next) => {
    if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = decisionSchema.safeParse(req.body);
    if (!parsed.success) return invalid(res, 'body', parsed);
    try {
      if (!(await ready(req, res))) return undefined;
      const recovery = await assets.decideRecovery(req.db, req.auth, req.params.id, parsed.data);
      await emit(req, 'asset.recovery_decided', recovery.id, {
        recovery_id: recovery.id,
        status: recovery.status,
        reason_category: parsed.data.override_reason ? 'super_admin_override' : parsed.data.decision,
        revision: recovery.revision,
      });
      if (recovery.employee_id) {
        await notifySafe(req, () => dispatch(req, {
          recipients: [recovery.employee_id],
          eventType: 'asset.recovery_decided',
          title: recovery.status === 'approved' ? 'Asset recovery approved' : 'Asset recovery waived',
          body: recovery.status === 'approved'
            ? 'The asset recovery was approved. Open it to review the status.'
            : 'The asset recovery was waived.',
          deepLink: `anvatrix://asset-recovery/${recovery.id}`,
          payload: { recovery_id: recovery.id, status: recovery.status },
        }));
      }
      realtime.emitAfterCommit(req, 'assets');
      return res.json({ recovery });
    } catch (error) { return domainFailure(error, res, next); }
  });

router.__assetTest = Object.freeze({ listSchema, createSchema, respondSchema, decisionSchema });

module.exports = router;
