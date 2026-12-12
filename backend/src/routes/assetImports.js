'use strict';

const crypto = require('node:crypto');
const { Writable } = require('node:stream');
const { pipeline } = require('node:stream/promises');
const express = require('express');
const rateLimit = require('express-rate-limit');
const chardet = require('chardet');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const r2 = require('../services/r2');
const parse = require('../services/importParse');
const rowsService = require('../services/assetImportRows');
const { safeAssetEventPayload } = require('../services/assetEventPayload');
const { withSavepoint } = require('../services/assets');
const realtime = require('../services/realtime');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const MAX_BYTES = 25 * 1024 * 1024;
const MAX_ROWS = 20_000;

const limiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 30,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const createSchema = z.object({
  asset_type_id: z.string().uuid(),
  file_name: z.string().trim().min(1).max(255),
  content_type: z.string().trim().max(120).optional(),
  size_bytes: z.coerce.number().int().min(1).max(MAX_BYTES),
}).strict();
const previewSchema = z.object({
  mapping: z.record(z.string().min(1), z.string().min(1)),
}).strict();
const pageSchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
}).strict();

function requireIdempotencyKey(req, res, next) {
  if (!req.get('Idempotency-Key')) return res.status(400).json({ error: 'idempotency_key_required' });
  return next();
}

function safeName(name) {
  return String(name).replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 120) || 'assets.csv';
}

function fileTooLargeError() {
  const error = new Error('file_too_large');
  error.status = 413;
  error.code = 'file_too_large';
  return error;
}

/**
 * Consume an R2 body through pipeline so transport failures and backpressure
 * propagate deterministically. The import still needs one bounded Buffer for
 * encoding detection / CSV or XLSX parsing, but it can never exceed maxBytes.
 */
async function bufferImportStream(source, maxBytes = MAX_BYTES) {
  const chunks = [];
  const state = {
    bytes: 0,
    hash: crypto.createHash('sha256'),
  };
  async function* inspectChunks(input) {
    for await (const chunk of input) {
      const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      state.bytes += bytes.length;
      if (state.bytes > maxBytes) throw fileTooLargeError();
      state.hash.update(bytes);
      yield bytes;
    }
  }
  const sink = new Writable({
    write(chunk, _encoding, callback) {
      chunks.push(Buffer.from(chunk));
      callback();
    },
  });
  await pipeline(source, inspectChunks, sink);
  return {
    buffer: Buffer.concat(chunks, state.bytes),
    fileSha256: state.hash.digest('hex'),
  };
}

async function tablesReady(db) {
  const { rows } = await db.query(
    "SELECT to_regclass('anvatrix.asset_types') AS types, "
      + "to_regclass('anvatrix.asset_records') AS records",
  );
  return !!(rows[0] && rows[0].types && rows[0].records);
}

async function loadPublishedType(db, tenantId, assetTypeId) {
  const { rows } = await db.query(
    `SELECT t.id, t.name, t.tracking_mode, t.return_policy, t.code_prefix,
            t.current_published_version_id AS schema_version_id,
            sv.version_number, sv.revision AS schema_revision
       FROM anvatrix.asset_types t
       JOIN anvatrix.asset_schema_versions sv
         ON sv.tenant_id=t.tenant_id AND sv.id=t.current_published_version_id
        AND sv.status='published'
      WHERE t.tenant_id=$1 AND t.id=$2 AND t.is_active=TRUE`,
    [tenantId, assetTypeId],
  );
  return rows[0] || null;
}

async function loadFields(db, tenantId, schemaVersionId) {
  const { rows } = await db.query(
    `SELECT f.*,
            COALESCE(jsonb_agg(jsonb_build_object(
              'id',o.id,'stable_option_id',o.stable_option_id,'option_key',o.option_key,
              'label',o.label,'sort_order',o.sort_order,'is_active',o.is_active,
              'retired_at',o.retired_at
            ) ORDER BY o.sort_order,o.id) FILTER (WHERE o.id IS NOT NULL), '[]'::jsonb) AS options
       FROM anvatrix.asset_field_definitions f
       LEFT JOIN anvatrix.asset_field_options o
         ON o.tenant_id=f.tenant_id AND o.field_definition_id=f.id
      WHERE f.tenant_id=$1 AND f.schema_version_id=$2
      GROUP BY f.id
      ORDER BY f.scope,f.sort_order,f.id`,
    [tenantId, schemaVersionId],
  );
  return rows;
}

async function loadRun(db, tenantId, id, lock = false) {
  const { rows } = await db.query(
    `SELECT * FROM anvatrix.import_runs
      WHERE tenant_id=$1 AND id=$2 AND run_type='asset_import'
      ${lock ? 'FOR UPDATE' : ''}`,
    [tenantId, id],
  );
  return rows[0] || null;
}

async function parseRunFile(run) {
  let head;
  try {
    head = await r2.headObject(run.file_key);
  } catch (_) {
    const error = new Error('upload_not_complete');
    error.status = 409;
    error.code = 'upload_not_complete';
    throw error;
  }
  if (Number(head.size) > MAX_BYTES) {
    throw fileTooLargeError();
  }
  const streamed = await bufferImportStream(await r2.getObjectStream(run.file_key));
  const bytes = streamed.buffer;
  const encoding = run.encoding || chardet.detect(bytes) || 'UTF-8';
  const parsed = await parse.parseFile({
    buffer: bytes,
    encoding,
    fileName: run.file_name || '',
    contentType: run.content_type || '',
  });
  if (!parsed.headers.length) {
    const error = new Error('empty_file');
    error.status = 422;
    error.code = 'empty_file';
    throw error;
  }
  if (parsed.rows.length > MAX_ROWS) {
    const error = new Error('too_many_rows');
    error.status = 422;
    error.code = 'too_many_rows';
    error.details = { max_rows: MAX_ROWS };
    throw error;
  }
  return {
    ...parsed,
    encoding,
    actualSize: head.size,
    fileSha256: streamed.fileSha256,
  };
}

function rowError(row, field, code, message) {
  return { row, field, field_id: field, code, message };
}

function numericQuantity(value) {
  if (value === '') return 0;
  const number = Number(String(value).replace(/,/g, ''));
  if (!Number.isFinite(number) || number < 0 || number > 999999999) return null;
  const rounded = Math.round(number * 1000) / 1000;
  return Math.abs(number - rounded) < 1e-9 ? rounded : null;
}

async function analyzeRows(db, auth, type, fields, parsed, mapping) {
  const mappingErrors = rowsService.validateMapping(parsed.headers, mapping, fields);
  if (mappingErrors.length) {
    return { rows: [], errors: mappingErrors.map((error) => ({ row: 1, ...error })), valid: 0 };
  }

  const branchResult = await db.query(
    'SELECT id, code, name FROM anvatrix.branches WHERE tenant_id=$1 AND is_active=TRUE',
    [auth.tenantId],
  );
  const branches = new Map();
  for (const branch of branchResult.rows) {
    for (const key of [branch.id, branch.code, branch.name]) {
      if (key) branches.set(rowsService.normalizedKey(key), branch.id);
    }
  }

  const builtRows = parsed.rows.map((cells, index) => ({
    rowNumber: index + 2,
    ...rowsService.buildRow(parsed.headers, cells, mapping, fields),
  }));
  const codes = builtRows.map((row) => String(row.asset_code || '').trim().toUpperCase()).filter(Boolean);
  const existing = codes.length
    ? await db.query(
      'SELECT asset_code FROM anvatrix.asset_records WHERE tenant_id=$1 AND asset_code=ANY($2::text[])',
      [auth.tenantId, codes],
    )
    : { rows: [] };
  const existingCodes = new Set(existing.rows.map((row) => String(row.asset_code).toUpperCase()));
  const seenCodes = new Set();
  const seenUnique = new Map();
  const uniqueFields = new Map(fields
    .filter((field) => field.scope === 'asset_details' && field.validation?.unique_scope)
    .map((field) => [field.stable_field_id, field]));
  const errors = [];
  const validRows = [];
  // Lazy require avoids a circular startup dependency while the schema service is
  // also consumed by the core asset domain service.
  // eslint-disable-next-line global-require
  const schemas = require('../services/assetSchemas');

  for (const row of builtRows) {
    const rowErrors = [];
    const code = String(row.asset_code || '').trim().toUpperCase();
    if (!code) rowErrors.push(rowError(row.rowNumber, 'asset_code', 'required', 'Asset code is required.'));
    else if (code.length > 80) rowErrors.push(rowError(row.rowNumber, 'asset_code', 'too_long', 'Asset code is too long.'));
    else if (seenCodes.has(code)) rowErrors.push(rowError(row.rowNumber, 'asset_code', 'duplicate_in_file', 'Asset code is repeated in this file.'));
    else if (existingCodes.has(code)) rowErrors.push(rowError(row.rowNumber, 'asset_code', 'already_exists', 'Asset code already exists.'));
    seenCodes.add(code);

    let branchId = null;
    if (row.branch) {
      branchId = branches.get(rowsService.normalizedKey(row.branch)) || null;
      if (!branchId) rowErrors.push(rowError(row.rowNumber, 'branch', 'not_found', 'Branch code or name was not found.'));
    }
    if (String(row.location || '').length > 200) {
      rowErrors.push(rowError(row.rowNumber, 'location', 'too_long', 'Location is too long.'));
    }
    let openingQuantity = numericQuantity(row.opening_quantity);
    if (openingQuantity == null) {
      rowErrors.push(rowError(row.rowNumber, 'opening_quantity', 'invalid_quantity', 'Use a non-negative quantity with up to three decimals.'));
      openingQuantity = 0;
    }
    if (type.tracking_mode === 'serialized') {
      if (row.opening_quantity && openingQuantity !== 1) {
        rowErrors.push(rowError(row.rowNumber, 'opening_quantity', 'serialized_quantity_fixed', 'Serialized assets always use quantity 1.'));
      }
      openingQuantity = 1;
    }

    let normalized = [];
    try {
      normalized = await schemas.validateRuntimeValues(db, {
        tenantId: auth.tenantId,
        assetTypeId: type.id,
        schemaVersionId: type.schema_version_id,
        scope: 'asset_details',
        values: row.field_values,
        actorRole: auth.role,
        employeeInput: false,
        mode: 'import',
        actorUserId: auth.userId,
      });
    } catch (error) {
      if (error instanceof schemas.AssetSchemaError) {
        const fieldErrors = error.details?.fields
          || error.details?.field_errors
          || error.details
          || {};
        for (const [fieldId, problems] of Object.entries(fieldErrors)) {
          for (const problem of Array.isArray(problems) ? problems : [problems]) {
            rowErrors.push(rowError(
              row.rowNumber, fieldId, problem.code || error.code,
              problem.message || 'Custom field value is invalid.',
            ));
          }
        }
        if (Object.keys(fieldErrors).length === 0) {
          rowErrors.push(rowError(row.rowNumber, '_schema', error.code, 'Custom field values are invalid.'));
        }
      } else throw error;
    }

    for (const item of normalized) {
      const field = uniqueFields.get(item.stableFieldId);
      if (!field) continue;
      const canonical = `${item.stableFieldId}:${JSON.stringify(item.value).toLocaleLowerCase('en-IN')}`;
      if (!seenUnique.has(canonical)) seenUnique.set(canonical, row.rowNumber);
      else rowErrors.push(rowError(
        row.rowNumber, item.stableFieldId, 'duplicate_in_file',
        `Value must be unique; it is already used on row ${seenUnique.get(canonical)}.`,
      ));
    }

    errors.push(...rowErrors);
    if (rowErrors.length === 0) {
      validRows.push({
        row_number: row.rowNumber,
        asset_code: code,
        branch_id: branchId,
        location: row.location || null,
        opening_quantity: openingQuantity,
        normalized_values: normalized,
      });
    }
  }
  return { rows: validRows, errors, valid: validRows.length };
}

async function prepare(req, run, mapping) {
  const type = await loadPublishedType(req.db, req.auth.tenantId, run.metadata.asset_type_id);
  if (!type) {
    const error = new Error('asset_type_not_found');
    error.status = 404;
    error.code = 'asset_type_not_found';
    throw error;
  }
  if (type.schema_version_id !== run.metadata.schema_version_id) {
    const error = new Error('schema_version_conflict');
    error.status = 409;
    error.code = 'schema_version_conflict';
    error.details = { current_schema_version_id: type.schema_version_id };
    throw error;
  }
  const fields = await loadFields(req.db, req.auth.tenantId, type.schema_version_id);
  const parsed = await parseRunFile(run);
  const analysis = await analyzeRows(req.db, req.auth, type, fields, parsed, mapping);
  return { type, fields, parsed, analysis };
}

function routeFailure(error, res, next) {
  if (!error.status || !error.code) return next(error);
  const body = { error: error.code };
  if (error.details) body.details = error.details;
  return res.status(error.status).json(body);
}

router.use(limiter, authRequired, tenantContext, ADMIN);

router.post('/', async (req, res, next) => {
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const type = await loadPublishedType(req.db, req.auth.tenantId, parsed.data.asset_type_id);
    if (!type) return res.status(404).json({ error: 'asset_type_not_found' });
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.import_runs
         (tenant_id,created_by,status,file_key,file_name,file_size,content_type,
          run_type,metadata)
       VALUES ($1,$2,'uploading','',$3,$4,$5,'asset_import',$6::jsonb)
       RETURNING id`,
      [req.auth.tenantId, req.auth.userId, parsed.data.file_name, parsed.data.size_bytes,
        parsed.data.content_type || null, JSON.stringify({
          asset_type_id: type.id,
          asset_type_name: type.name,
          schema_version_id: type.schema_version_id,
          schema_version_number: type.version_number,
        })],
    );
    const id = rows[0].id;
    const key = `tenant/${req.auth.tenantId}/assets/imports/${id}/${safeName(parsed.data.file_name)}`;
    await req.db.query(
      'UPDATE anvatrix.import_runs SET file_key=$3 WHERE tenant_id=$1 AND id=$2',
      [req.auth.tenantId, id, key],
    );
    const uploadUrl = await r2.presignPut({ key, contentType: parsed.data.content_type });
    return res.status(201).json({
      id, upload_url: uploadUrl, r2_key: key,
      content_type: parsed.data.content_type || 'application/octet-stream',
      max_bytes: MAX_BYTES,
      schema_version_id: type.schema_version_id,
    });
  } catch (error) { return routeFailure(error, res, next); }
});

router.post('/:id/preview', async (req, res, next) => {
  const parsedBody = previewSchema.safeParse(req.body);
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  if (!parsedBody.success) return res.status(400).json({ error: 'invalid_body', details: parsedBody.error.flatten() });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const run = await loadRun(req.db, req.auth.tenantId, req.params.id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (['done', 'undone'].includes(run.status)) return res.status(409).json({ error: 'import_locked' });
    const prepared = await prepare(req, run, parsedBody.data.mapping);
    const errorKey = prepared.analysis.errors.length
      ? `tenant/${req.auth.tenantId}/assets/imports/${run.id}/errors.csv`
      : null;
    if (errorKey) {
      await r2.putObjectBytes(errorKey, rowsService.errorCsv(prepared.analysis.errors), 'text/csv; charset=utf-8');
    }
    const metadata = {
      mapping: parsedBody.data.mapping,
      previewed_at: new Date().toISOString(),
      error_key: errorKey,
      blocking_errors: prepared.analysis.errors.length,
      valid_rows: prepared.analysis.valid,
      file_sha256: prepared.parsed.fileSha256,
    };
    await req.db.query(
      `UPDATE anvatrix.import_runs
          SET status='previewed', encoding=$3, file_size=$4, rows_total=$5,
              rows_processed=$5, rows_errored=$6, mapping_config=$7::jsonb,
              metadata=COALESCE(metadata,'{}'::jsonb) || $8::jsonb, updated_at=now()
        WHERE tenant_id=$1 AND id=$2`,
      [req.auth.tenantId, run.id, prepared.parsed.encoding, prepared.parsed.actualSize,
        prepared.parsed.rows.length, prepared.analysis.errors.length,
        JSON.stringify({ mapping: parsedBody.data.mapping }), JSON.stringify(metadata)],
    );
    return res.json({
      id: run.id,
      headers: prepared.parsed.headers,
      targets: rowsService.mappingTargets(prepared.fields),
      suggested_mapping: rowsService.suggestMapping(prepared.parsed.headers, prepared.fields),
      preview: prepared.analysis.rows.slice(0, 20).map((row) => ({
        row: row.row_number,
        asset_code: row.asset_code,
        branch_id: row.branch_id,
        location: row.location,
        opening_quantity: row.opening_quantity,
      })),
      total: prepared.parsed.rows.length,
      valid: prepared.analysis.valid,
      blocking_errors: prepared.analysis.errors.length,
      errors: prepared.analysis.errors.slice(0, 100),
      can_finalize: prepared.analysis.errors.length === 0,
    });
  } catch (error) { return routeFailure(error, res, next); }
});

router.post('/:id/finalize', requireIdempotencyKey, idempotency, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const run = await loadRun(req.db, req.auth.tenantId, req.params.id, true);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status === 'done') return res.json({ id: run.id, status: 'done', imported: run.rows_imported });
    if (run.status !== 'previewed') return res.status(409).json({ error: 'preview_required' });
    const mapping = run.mapping_config && run.mapping_config.mapping;
    if (!mapping) return res.status(409).json({ error: 'preview_required' });
    const prepared = await prepare(req, run, mapping);
    if (!run.metadata?.file_sha256
        || run.metadata.file_sha256 !== prepared.parsed.fileSha256) {
      return res.status(409).json({ error: 'import_file_changed_repreview_required' });
    }
    if (prepared.analysis.errors.length) {
      return res.status(422).json({
        error: 'import_has_blocking_errors',
        blocking_errors: prepared.analysis.errors.length,
        errors: prepared.analysis.errors.slice(0, 100),
      });
    }
    // eslint-disable-next-line global-require
    const schemas = require('../services/assetSchemas');
    const imported = await withSavepoint(req.db, 'asset_import_finalize', async () => {
      for (const row of prepared.analysis.rows) {
        const status = prepared.type.tracking_mode === 'serialized'
          ? 'available'
          : (row.opening_quantity > 0 ? 'available' : 'fully_assigned');
        // eslint-disable-next-line no-await-in-loop
        const inserted = await req.db.query(
          `INSERT INTO anvatrix.asset_records
             (tenant_id,asset_type_id,schema_version_id,asset_code,branch_id,location,
              operational_status,revision,on_hand_quantity,import_run_id,created_by,updated_by)
           VALUES ($1,$2,$3,$4,$5,$6,$7,1,$8,$9,$10,$10)
           RETURNING id`,
          [req.auth.tenantId, prepared.type.id, prepared.type.schema_version_id,
            row.asset_code, row.branch_id, row.location, status, row.opening_quantity,
            run.id, req.auth.userId],
        );
        const assetId = inserted.rows[0].id;
        // eslint-disable-next-line no-await-in-loop
        await schemas.persistRuntimeValues(req.db, {
          tenantId: req.auth.tenantId,
          ownerType: 'asset',
          ownerId: assetId,
          values: row.normalized_values,
          actorUserId: req.auth.userId,
        });
        if (row.opening_quantity > 0) {
          // eslint-disable-next-line no-await-in-loop
          await req.db.query(
            `INSERT INTO anvatrix.asset_stock_movements
               (tenant_id,asset_record_id,movement_type,quantity_delta,balance_after,reason,actor_user_id)
             VALUES ($1,$2,'opening_balance',$3,$3,'CSV import opening balance',$4)`,
            [req.auth.tenantId, assetId, row.opening_quantity, req.auth.userId],
          );
        }
        // eslint-disable-next-line no-await-in-loop
        await req.db.query(
          `INSERT INTO anvatrix.asset_events
             (tenant_id,asset_type_id,schema_version_id,asset_record_id,event_type,actor_user_id,payload)
           VALUES ($1,$2,$3,$4,'asset.created',$5,$6::jsonb)`,
          [req.auth.tenantId, prepared.type.id, prepared.type.schema_version_id,
            assetId, req.auth.userId, JSON.stringify(safeAssetEventPayload({
              status,
              reason_category: 'csv_import',
            }))],
        );
      }
      const undoToken = crypto.randomUUID();
      await req.db.query(
        `UPDATE anvatrix.import_runs
            SET status='done',rows_total=$3,rows_processed=$3,rows_imported=$3,
                rows_errored=0,undo_token=$4,updated_at=now()
          WHERE tenant_id=$1 AND id=$2`,
        [req.auth.tenantId, run.id, prepared.analysis.rows.length, undoToken],
      );
      return prepared.analysis.rows.length;
    });
    realtime.emitAfterCommit(req, 'assets');
    return res.json({ id: run.id, status: 'done', imported });
  } catch (error) {
    if (error && error.code === '23505') return res.status(409).json({ error: 'import_conflict_repreview_required' });
    return routeFailure(error, res, next);
  }
});

router.get('/', async (req, res, next) => {
  const parsed = pageSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const { page, limit } = parsed.data;
  try {
    const params = [req.auth.tenantId, limit, (page - 1) * limit];
    const [list, count] = await Promise.all([
      req.db.query(
        `SELECT id,status,file_name,file_size,rows_total,rows_imported,rows_errored,
                metadata,created_at,updated_at,
                (undo_token IS NOT NULL AND status='done'
                 AND created_at > now()-interval '24 hours') AS undoable
           FROM anvatrix.import_runs
          WHERE tenant_id=$1 AND run_type='asset_import'
          ORDER BY created_at DESC,id DESC LIMIT $2 OFFSET $3`,
        params,
      ),
      req.db.query(
        `SELECT count(*)::int AS total FROM anvatrix.import_runs
          WHERE tenant_id=$1 AND run_type='asset_import'`,
        [req.auth.tenantId],
      ),
    ]);
    return res.json({ data: list.rows, page, limit, total: count.rows[0].total });
  } catch (error) { return next(error); }
});

router.get('/:id/errors.csv', async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const run = await loadRun(req.db, req.auth.tenantId, req.params.id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (!run.metadata?.error_key) return res.status(404).json({ error: 'error_file_not_found' });
    const downloadUrl = await r2.presignGet({
      key: run.metadata.error_key,
      expiresIn: 300,
      responseContentType: 'text/csv; charset=utf-8',
      responseContentDisposition: `attachment; filename="${safeName(run.file_name || 'asset-import')}-errors.csv"`,
    });
    return res.json({ download_url: downloadUrl, expires_in: 300 });
  } catch (error) { return next(error); }
});

router.get('/:id', async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const run = await loadRun(req.db, req.auth.tenantId, req.params.id);
    if (!run) return res.status(404).json({ error: 'not_found' });
    delete run.file_key;
    delete run.undo_token;
    return res.json({ import: run });
  } catch (error) { return next(error); }
});

router.post('/:id/undo', requireIdempotencyKey, idempotency, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const run = await loadRun(req.db, req.auth.tenantId, req.params.id, true);
    if (!run) return res.status(404).json({ error: 'not_found' });
    if (run.status === 'undone') return res.json({ id: run.id, status: 'undone' });
    if (run.status !== 'done' || !run.undo_token) return res.status(409).json({ error: 'undo_not_available' });
    const age = await req.db.query(
      `SELECT created_at > now()-interval '24 hours' AS valid
         FROM anvatrix.import_runs WHERE tenant_id=$1 AND id=$2`,
      [req.auth.tenantId, run.id],
    );
    if (!age.rows[0]?.valid) return res.status(409).json({ error: 'undo_window_expired' });
    const changed = await req.db.query(
      `SELECT 1
         FROM anvatrix.asset_records ar
        WHERE ar.tenant_id=$1 AND ar.import_run_id=$2
          AND (
            EXISTS (SELECT 1 FROM anvatrix.asset_assignments aa
                     WHERE aa.tenant_id=ar.tenant_id AND aa.asset_record_id=ar.id)
            OR EXISTS (SELECT 1 FROM anvatrix.asset_stock_movements sm
                       WHERE sm.tenant_id=ar.tenant_id AND sm.asset_record_id=ar.id
                         AND sm.movement_type <> 'opening_balance')
          ) LIMIT 1`,
      [req.auth.tenantId, run.id],
    );
    if (changed.rowCount) return res.status(409).json({ error: 'import_records_changed' });
    // Append-only ledgers may be removed only for the guarded 24-hour import
    // rollback. The migration trigger accepts this transaction-local flag and
    // rejects every ordinary UPDATE/DELETE path.
    await req.db.query("SELECT set_config('app.asset_import_undo','true',true)");
    await req.db.query(
      `DELETE FROM anvatrix.asset_events e USING anvatrix.asset_records ar
        WHERE e.tenant_id=$1 AND ar.tenant_id=$1 AND ar.import_run_id=$2
          AND e.asset_record_id=ar.id`,
      [req.auth.tenantId, run.id],
    );
    await req.db.query(
      `DELETE FROM anvatrix.asset_stock_movements sm USING anvatrix.asset_records ar
        WHERE sm.tenant_id=$1 AND ar.tenant_id=$1 AND ar.import_run_id=$2
          AND sm.asset_record_id=ar.id`,
      [req.auth.tenantId, run.id],
    );
    await req.db.query(
      'DELETE FROM anvatrix.asset_records WHERE tenant_id=$1 AND import_run_id=$2',
      [req.auth.tenantId, run.id],
    );
    await req.db.query(
      `UPDATE anvatrix.import_runs SET status='undone',undo_token=NULL,updated_at=now()
        WHERE tenant_id=$1 AND id=$2`,
      [req.auth.tenantId, run.id],
    );
    realtime.emitAfterCommit(req, 'assets');
    return res.json({ id: run.id, status: 'undone' });
  } catch (error) { return next(error); }
});

router.__assetImportTest = Object.freeze({
  safeName, numericQuantity, bufferImportStream, createSchema, previewSchema,
});

module.exports = router;
