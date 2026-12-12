'use strict';

// Private R2 attachments for tenant-defined asset fields. Uploads are confirmed
// into an unclaimed row; the asset lifecycle mutation that consumes a file owns
// the final claim in the same transaction as its field value/event.

const crypto = require('node:crypto');
const express = require('express');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const r2 = require('../services/r2');
const logger = require('../logger');

const router = express.Router();
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_DEFAULT_BYTES = 10 * 1024 * 1024;
const MAX_HARD_BYTES = 25 * 1024 * 1024;
const IMAGE_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);
const DOCUMENT_TYPES = new Set([...IMAGE_TYPES, 'application/pdf']);
const EXTENSION = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'application/pdf': 'pdf',
};

const presignSchema = z.object({
  asset_type_id: z.string().uuid(),
  field_id: z.string().uuid(),
  file_name: z.string().trim().min(1).max(255),
  content_type: z.string().trim().min(1).max(120),
  size_bytes: z.coerce.number().int().min(1).max(MAX_HARD_BYTES),
}).strict();

const confirmSchema = z.object({
  r2_key: z.string().trim().min(1).max(700),
  field_id: z.string().uuid(),
  file_name: z.string().trim().min(1).max(255),
  content_type: z.string().trim().min(1).max(120),
  size_bytes: z.coerce.number().int().min(1).max(MAX_HARD_BYTES),
}).strict();

async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.asset_attachments') AS t");
  return rows[0] && rows[0].t != null;
}

async function loadField(db, tenantId, fieldId, assetTypeId = null) {
  const params = [tenantId, fieldId];
  let typeClause = '';
  if (assetTypeId) {
    params.push(assetTypeId);
    typeClause = `AND sv.asset_type_id = $${params.length}`;
  }
  const { rows } = await db.query(
    `SELECT fd.id, fd.field_type, fd.validation, fd.visibility,
            fd.employee_input, fd.is_active, sv.asset_type_id
      FROM anvatrix.asset_field_definitions fd
      JOIN anvatrix.asset_schema_versions sv
        ON sv.id = fd.schema_version_id AND sv.tenant_id = fd.tenant_id
      WHERE fd.tenant_id = $1 AND fd.id = $2
        AND sv.status = 'published' ${typeClause}`,
    params
  );
  return rows[0] || null;
}

function listSetting(validation, ...keys) {
  for (const key of keys) {
    if (Array.isArray(validation && validation[key])) {
      return validation[key].map((v) => String(v).toLowerCase());
    }
  }
  return null;
}

function numberSetting(validation, fallback, ...keys) {
  for (const key of keys) {
    const value = Number(validation && validation[key]);
    if (Number.isFinite(value) && value > 0) return value;
  }
  return fallback;
}

function validateFile(field, contentType, sizeBytes) {
  if (!field || !field.is_active || !['image', 'private_document'].includes(field.field_type)) {
    return 'invalid_file_field';
  }
  const defaults = field.field_type === 'image' ? IMAGE_TYPES : DOCUMENT_TYPES;
  const configured = listSetting(field.validation, 'file_types', 'allowed_file_types', 'mime_types');
  const allowed = configured && configured.length ? new Set(configured) : defaults;
  if (!allowed.has(contentType.toLowerCase())) return 'unsupported_media_type';
  const maxBytes = Math.min(
    MAX_HARD_BYTES,
    numberSetting(field.validation, MAX_DEFAULT_BYTES, 'max_file_size_bytes', 'max_bytes')
  );
  const maxMb = numberSetting(field.validation, 0, 'max_file_size_mb', 'max_size_mb');
  const effectiveMax = maxMb > 0 ? Math.min(maxBytes, Math.round(maxMb * 1024 * 1024)) : maxBytes;
  if (sizeBytes > effectiveMax) return 'file_too_large';
  return null;
}

function mayUpload(auth, field) {
  if (auth.role === 'super_admin' || auth.role === 'admin') return true;
  return ['manager', 'user'].includes(auth.role)
    && field.employee_input === true
    && field.visibility === 'assigned_employee_manager_admin';
}

router.post('/presign', authRequired, tenantContext, async (req, res, next) => {
  const parsed = presignSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
  const d = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const field = await loadField(req.db, req.auth.tenantId, d.field_id, d.asset_type_id);
    if (!field) return res.status(404).json({ error: 'field_not_found' });
    if (!mayUpload(req.auth, field)) return res.status(404).json({ error: 'field_not_found' });
    const fileError = validateFile(field, d.content_type, d.size_bytes);
    if (fileError) return res.status(400).json({ error: fileError, field_id: d.field_id });

    const ext = EXTENSION[d.content_type.toLowerCase()] || 'bin';
    const key = `tenant/${req.auth.tenantId}/asset_attachment/unclaimed/${req.auth.userId}/${crypto.randomUUID()}.${ext}`;
    const uploadUrl = await r2.presignPut({ key, contentType: d.content_type, expiresIn: 600 });
    return res.json({
      upload_url: uploadUrl,
      r2_key: key,
      file_name: d.file_name,
      content_type: d.content_type,
      size_bytes: d.size_bytes,
      expires_in: 600,
    });
  } catch (error) {
    return next(error);
  }
});

router.post('/confirm', authRequired, tenantContext, async (req, res, next) => {
  const parsed = confirmSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
  const d = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const field = await loadField(req.db, req.auth.tenantId, d.field_id);
    if (!field || !mayUpload(req.auth, field)) {
      return res.status(404).json({ error: 'field_not_found' });
    }
    const prefix = `tenant/${req.auth.tenantId}/asset_attachment/unclaimed/${req.auth.userId}/`;
    if (!d.r2_key.startsWith(prefix)) return res.status(400).json({ error: 'invalid_key' });
    const fileError = validateFile(field, d.content_type, d.size_bytes);
    if (fileError) return res.status(400).json({ error: fileError, field_id: d.field_id });

    let head;
    try {
      head = await r2.headObject(d.r2_key);
    } catch (_) {
      return res.status(409).json({ error: 'upload_not_complete' });
    }
    const actualType = String(head.contentType || '').toLowerCase();
    if (head.size == null || Number(head.size) !== d.size_bytes) {
      return res.status(409).json({ error: 'file_size_mismatch' });
    }
    if (actualType && actualType !== d.content_type.toLowerCase()) {
      return res.status(409).json({ error: 'content_type_mismatch' });
    }

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.asset_attachments
         (tenant_id, field_definition_id, r2_key, file_name, content_type,
          byte_size, uploaded_by, status)
       VALUES ($1,$2,$3,$4,$5,$6,$7,'confirmed')
       ON CONFLICT (tenant_id, r2_key) DO NOTHING
       RETURNING id, file_name, content_type, byte_size AS size_bytes, created_at`,
      [req.auth.tenantId, d.field_id, d.r2_key, d.file_name, d.content_type,
       d.size_bytes, req.auth.userId]
    );
    if (!rows[0]) return res.status(409).json({ error: 'attachment_already_confirmed' });
    return res.status(201).json({ attachment: rows[0] });
  } catch (error) {
    return next(error);
  }
});

async function loadAttachment(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT a.*, fd.visibility
       FROM anvatrix.asset_attachments a
       LEFT JOIN anvatrix.asset_field_definitions fd
         ON fd.id = a.field_definition_id AND fd.tenant_id = a.tenant_id
      WHERE a.tenant_id = $1 AND a.id = $2 AND a.status = 'confirmed'`,
    [tenantId, id]
  );
  return rows[0] || null;
}

async function ownerInScope(req, attachment) {
  const role = req.auth.role;
  if (role === 'super_admin' || role === 'admin') return true;
  if (!attachment.owner_type || !attachment.owner_id) {
    return attachment.uploaded_by === req.auth.userId;
  }
  if (!['manager_admin', 'assigned_employee_manager_admin'].includes(attachment.visibility)) {
    return false;
  }

  let row = null;
  if (attachment.owner_type === 'assignment') {
    const result = await req.db.query(
      `SELECT aa.employee_id, aa.branch_id
         FROM anvatrix.asset_assignments aa
        WHERE aa.tenant_id = $1 AND aa.id = $2`,
      [req.auth.tenantId, attachment.owner_id]
    );
    row = result.rows[0] || null;
  } else if (attachment.owner_type === 'request') {
    const result = await req.db.query(
      `SELECT aq.employee_id, aq.branch_id
         FROM anvatrix.asset_requests aq
        WHERE aq.tenant_id = $1 AND aq.id = $2`,
      [req.auth.tenantId, attachment.owner_id]
    );
    row = result.rows[0] || null;
  } else if (attachment.owner_type === 'asset') {
    const result = await req.db.query(
      `SELECT ar.branch_id,
              EXISTS (
                SELECT 1
                  FROM anvatrix.asset_assignments own_aa
                 WHERE own_aa.tenant_id = ar.tenant_id
                   AND own_aa.asset_record_id = ar.id
                   AND own_aa.employee_id = $3
                   AND own_aa.status IN (
                     'pending_acknowledgement','active','return_pending','replacement_pending'
                   )
              ) AS asset_assigned_to_caller
         FROM anvatrix.asset_records ar
        WHERE ar.tenant_id = $1 AND ar.id = $2
        LIMIT 1`,
      [req.auth.tenantId, attachment.owner_id, req.auth.userId]
    );
    row = result.rows[0] || null;
  } else if (attachment.owner_type === 'event') {
    const result = await req.db.query(
      `SELECT COALESCE(aa.employee_id, aq.employee_id) AS employee_id,
              COALESCE(aa.branch_id, aq.branch_id, ar.branch_id) AS branch_id,
              EXISTS (
                SELECT 1
                  FROM anvatrix.asset_assignments own_aa
                 WHERE own_aa.tenant_id = ae.tenant_id
                   AND own_aa.asset_record_id = ar.id
                   AND own_aa.employee_id = $3
                   AND own_aa.status IN (
                     'pending_acknowledgement','active','return_pending','replacement_pending'
                   )
              ) AS asset_assigned_to_caller
         FROM anvatrix.asset_events ae
         LEFT JOIN anvatrix.asset_assignments aa
           ON aa.id = ae.assignment_id AND aa.tenant_id = ae.tenant_id
         LEFT JOIN anvatrix.asset_requests aq
           ON aq.id = ae.request_id AND aq.tenant_id = ae.tenant_id
         LEFT JOIN anvatrix.asset_records ar
           ON ar.tenant_id = ae.tenant_id
          AND ar.id = COALESCE(ae.asset_record_id, aa.asset_record_id, aq.asset_record_id)
        WHERE ae.tenant_id = $1 AND ae.id = $2`,
      [req.auth.tenantId, attachment.owner_id, req.auth.userId]
    );
    row = result.rows[0] || null;
  }
  if (!row) return false;
  if (role === 'manager') {
    return req.auth.branchId != null && row.branch_id === req.auth.branchId;
  }
  return attachment.visibility === 'assigned_employee_manager_admin'
    && (row.employee_id === req.auth.userId || row.asset_assigned_to_caller === true);
}

router.get('/:id/download', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const attachment = await loadAttachment(req.db, req.auth.tenantId, id);
    if (!attachment || !(await ownerInScope(req, attachment))) {
      return res.status(404).json({ error: 'not_found' });
    }
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
    const downloadUrl = await r2.presignGet({
      key: attachment.r2_key,
      expiresIn: 300,
      responseContentDisposition: `attachment; filename="asset-${attachment.id}"`,
      responseContentType: attachment.content_type,
    });
    return res.json({ download_url: downloadUrl, expires_in: 300 });
  } catch (error) {
    return next(error);
  }
});

router.delete('/:id', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const attachment = await loadAttachment(req.db, req.auth.tenantId, id);
    if (!attachment) return res.status(404).json({ error: 'not_found' });
    const admin = req.auth.role === 'super_admin' || req.auth.role === 'admin';
    const ownUnclaimed = !attachment.owner_id && attachment.uploaded_by === req.auth.userId;
    if (!admin && !ownUnclaimed) return res.status(404).json({ error: 'not_found' });
    if (attachment.owner_id && !admin) return res.status(409).json({ error: 'attachment_in_use' });

    await req.db.query(
      `UPDATE anvatrix.asset_attachments
          SET status = 'deleted', updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND status = 'confirmed'`,
      [req.auth.tenantId, id]
    );
    req.afterCommit.push(async () => {
      if (!r2.isConfigured()) return;
      try {
        await r2.deleteObject(attachment.r2_key);
      } catch (error) {
        logger.warn({ err: error.message, attachmentId: id }, '[asset-attachments] R2 delete failed');
      }
    });
    return res.json({ ok: true });
  } catch (error) {
    return next(error);
  }
});

router.__assetAttachmentTest = Object.freeze({ loadField, mayUpload, ownerInScope });

module.exports = router;
