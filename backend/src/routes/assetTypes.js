'use strict';

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const eventBus = require('../services/eventBus');
const realtime = require('../services/realtime');
const { safeAssetEventPayload } = require('../services/assetEventPayload');
const {
  AssetSchemaError,
  TRACKING_MODES,
  RETURN_POLICIES,
  ACKNOWLEDGEMENT_POLICIES,
  listStarterTemplates,
  schemaForRole,
  listAssetTypes,
  fetchAssetType,
  getSchema,
  createAssetType,
  saveDraft,
  publishSchema,
  duplicateAssetType,
  setAssetTypeStatus,
} = require('../services/assetSchemas');

const router = express.Router();
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');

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

const listSchema = z.object({
  search: z.string().trim().max(120).optional(),
  active: z.enum(['true', 'false']).optional(),
  tracking_mode: z.enum(TRACKING_MODES).optional(),
  return_policy: z.enum(RETURN_POLICIES).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict();

const createSchema = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  type_code: z.string().trim().max(40).optional(),
  tracking_mode: z.enum(TRACKING_MODES).optional(),
  return_policy: z.enum(RETURN_POLICIES).optional(),
  code_prefix: z.string().trim().max(16).optional(),
  acknowledgement_policy: z.enum(ACKNOWLEDGEMENT_POLICIES).optional(),
  starter_template: z.string().trim().min(1).max(60).optional(),
  fields: z.array(z.unknown()).max(250).optional(),
}).strict().superRefine((value, context) => {
  if (value.starter_template) return;
  for (const key of ['name', 'type_code', 'tracking_mode', 'return_policy', 'code_prefix']) {
    if (value[key] === undefined) {
      context.addIssue({ code: 'custom', path: [key], message: `${key} is required` });
    }
  }
});

const draftSchema = z.object({
  expected_revision: z.number().int().positive(),
  name: z.string().trim().min(1).max(120).optional(),
  tracking_mode: z.enum(TRACKING_MODES).optional(),
  return_policy: z.enum(RETURN_POLICIES).optional(),
  code_prefix: z.string().trim().max(16).optional(),
  acknowledgement_policy: z.enum(ACKNOWLEDGEMENT_POLICIES).optional(),
  change_note: z.string().trim().max(1000).nullable().optional(),
  fields: z.array(z.unknown()).max(250),
}).strict();

const publishSchemaInput = z.object({
  expected_revision: z.number().int().positive(),
  preview_only: z.boolean().optional(),
  change_note: z.string().trim().max(1000).nullable().optional(),
}).strict();

const duplicateSchema = z.object({
  name: z.string().trim().min(1).max(120),
  type_code: z.string().trim().max(40),
  code_prefix: z.string().trim().max(16),
  tracking_mode: z.enum(TRACKING_MODES).optional(),
  return_policy: z.enum(RETURN_POLICIES).optional(),
  acknowledgement_policy: z.enum(ACKNOWLEDGEMENT_POLICIES).optional(),
}).strict();

const statusSchema = z.object({
  is_active: z.boolean(),
  expected_revision: z.number().int().positive(),
}).strict();

function invalidId(req, res) {
  if (UUID_RE.test(req.params.id)) return false;
  res.status(400).json({ error: 'invalid_id' });
  return true;
}

function sendServiceError(error, res, next) {
  if (error instanceof AssetSchemaError || (error?.status && error?.code)) {
    return res.status(error.status).json({
      error: error.code,
      ...(error.details === undefined ? {} : { details: error.details }),
    });
  }
  if (error?.code === '23505') {
    return res.status(409).json({ error: 'asset_type_exists' });
  }
  return next(error);
}

function refreshAssets(req) {
  realtime.emitAfterCommit(req, 'assets');
}

// Explicit catalog only; selecting one in POST copies it into a tenant draft.
router.get('/templates', readLimiter, authRequired, tenantContext, ADMIN, (req, res) => {
  return res.json({ data: listStarterTemplates() });
});

router.get('/', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  }
  try {
    const result = await listAssetTypes(req.db, req.auth.tenantId, {
      page: parsed.data.page,
      limit: parsed.data.limit,
      search: parsed.data.search || '',
      active: parsed.data.active === undefined ? undefined : parsed.data.active === 'true',
      trackingMode: parsed.data.tracking_mode,
      returnPolicy: parsed.data.return_policy,
    });
    return res.json(result);
  } catch (error) {
    return sendServiceError(error, res, next);
  }
});

router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  try {
    const result = await createAssetType(req.db, {
      tenantId: req.auth.tenantId,
      userId: req.auth.userId,
      input: parsed.data,
    });
    refreshAssets(req);
    return res.status(201).json(result);
  } catch (error) {
    return sendServiceError(error, res, next);
  }
});

router.get('/:id/schema', readLimiter, authRequired, tenantContext, MANAGER,
  async (req, res, next) => {
    if (invalidId(req, res)) return undefined;
    const mode = req.query.mode || 'published';
    if (!['draft', 'published'].includes(mode)) {
      return res.status(400).json({ error: 'invalid_query' });
    }
    if (mode === 'draft' && !['super_admin', 'admin'].includes(req.auth.role)) {
      return res.status(403).json({ error: 'forbidden' });
    }
    try {
      const result = await getSchema(req.db, req.auth.tenantId, req.params.id, mode);
      if (!result) return res.status(404).json({ error: 'not_found' });
      if (result.schema) result.schema = schemaForRole(result.schema, req.auth.role);
      return res.json(result);
    } catch (error) {
      return sendServiceError(error, res, next);
    }
  });

router.put('/:id/draft', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    if (invalidId(req, res)) return undefined;
    const parsed = draftSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    try {
      const result = await saveDraft(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        assetTypeId: req.params.id,
        expectedRevision: parsed.data.expected_revision,
        input: parsed.data,
      });
      refreshAssets(req);
      return res.json(result);
    } catch (error) {
      return sendServiceError(error, res, next);
    }
  });

router.post('/:id/publish', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    if (invalidId(req, res)) return undefined;
    const parsed = publishSchemaInput.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    try {
      const result = await publishSchema(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        assetTypeId: req.params.id,
        expectedRevision: parsed.data.expected_revision,
        previewOnly: parsed.data.preview_only === true,
        changeNote: parsed.data.change_note,
      });
      if (result.published) {
        await eventBus.emit(req, {
          eventType: 'asset.schema_published',
          entityType: 'asset_type',
          entityId: req.params.id,
          payload: safeAssetEventPayload({
            asset_type_id: req.params.id,
            schema_version_id: result.schema.id,
            status: 'published',
          }),
          dedupeKey: `asset.schema_published:${result.schema.id}`,
        });
        refreshAssets(req);
      }
      return res.json(result);
    } catch (error) {
      return sendServiceError(error, res, next);
    }
  });

router.post('/:id/duplicate', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    if (invalidId(req, res)) return undefined;
    const parsed = duplicateSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    try {
      const result = await duplicateAssetType(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        assetTypeId: req.params.id,
        input: parsed.data,
      });
      refreshAssets(req);
      return res.status(201).json(result);
    } catch (error) {
      return sendServiceError(error, res, next);
    }
  });

router.patch('/:id/status', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    if (invalidId(req, res)) return undefined;
    const parsed = statusSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    try {
      const type = await setAssetTypeStatus(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        assetTypeId: req.params.id,
        isActive: parsed.data.is_active,
        expectedRevision: parsed.data.expected_revision,
      });
      refreshAssets(req);
      return res.json({ type });
    } catch (error) {
      return sendServiceError(error, res, next);
    }
  });

router.get('/:id', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  if (invalidId(req, res)) return undefined;
  try {
    const type = await fetchAssetType(req.db, req.auth.tenantId, req.params.id);
    if (!type) return res.status(404).json({ error: 'not_found' });
    return res.json({ type });
  } catch (error) {
    return sendServiceError(error, res, next);
  }
});

router._test = {
  listSchema,
  createSchema,
  draftSchema,
  publishSchemaInput,
  duplicateSchema,
  statusSchema,
};

module.exports = router;
