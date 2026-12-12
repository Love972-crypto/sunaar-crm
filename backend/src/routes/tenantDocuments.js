'use strict';
// ============================================================================
// Anvatrix AI CRM — Per-tenant custom legal documents (DPA / contract addenda)
//                                                          (Day 189 · §10.x)
// ============================================================================
// Mounted at `/v1/tenant-documents` (admin-only):
//   GET    /v1/tenant-documents               list THIS tenant's docs + short-lived download urls
//   POST   /v1/tenant-documents/presign       mint a PRIVATE PUT url (bytes never touch our server)
//   POST   /v1/tenant-documents               confirm an uploaded object → persist the row
//   GET    /v1/tenant-documents/:id/download-url  one short-lived attachment download url
//   DELETE /v1/tenant-documents/:id           delete the row (best-effort R2 object delete)
//
// These are signed legal CONTRACTS (a tenant's custom DPA, a contract addendum), so they live in
// the PRIVATE R2 bucket — we only ever use the private primitives (presignPut / presignGet /
// deleteObject / isConfigured). We NEVER touch the public-bucket helpers: a public URL for a signed
// contract would be a data leak. This is the TENANT-level analogue of userDocuments.js (per-employee
// KYC). The r2_key binds the tenant — `tenant/<tenantId>/tenant_document/<uuid>.<ext>` — and the
// confirm step re-checks that prefix so a caller can't attach an object under another tenant.
//
// HARD DEP — the tenant_documents table is applied BY HAND by the owner
// (migrate-tenant-documents.sql, then migrate:rls). Until then every handler 503s `not_migrated`
// (to_regclass gate) and the integration suite self-skips.

const express = require('express');
const crypto = require('crypto');
const { z } = require('zod');

const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const r2 = require('../services/r2');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Allowed upload content-types → file extension. Legal docs are PDFs / office documents / scans
// ONLY: no SVG (can carry script), no executables. Mirrors userDocuments.js EXT, extended to the
// office document formats a DPA / addendum might arrive as.
const EXT = {
  'application/pdf': 'pdf',
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'application/msword': 'doc',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
};
const ALLOWED_DOC_TYPES = new Set(Object.keys(EXT));

const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

const DOC_TYPES = ['dpa_custom', 'contract_addendum', 'other'];

// True once migrate-tenant-documents.sql has been applied by hand. A TABLE-existence check,
// nothing more — mirrors userDocuments.js tablesReady.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.tenant_documents') AS t");
  return rows[0] && rows[0].t != null;
}

// The PRIVATE-bucket key prefix that binds an object to THIS tenant. A confirm/download whose
// r2_key does not sit under this prefix is rejected, so a caller can't claim another tenant's
// object. Extracted so the DB-free unit test can assert the prefix rule directly.
function tenantDocumentPrefix(tenantId) {
  return `tenant/${tenantId}/tenant_document/`;
}
function isOwnTenantDocumentKey(r2Key, tenantId) {
  return typeof r2Key === 'string' && r2Key.startsWith(tenantDocumentPrefix(tenantId));
}

// Attachment Content-Disposition for a download URL. The file_name is operator-supplied, so strip
// everything but [A-Za-z0-9._-] (no CRLF / header break / quote escape) and fall back to a
// deterministic name when nothing usable remains. Mirrors userDocuments.js sanitizeDownloadName.
function sanitizeDownloadName(fileName, docId) {
  const cleaned = String(fileName || '')
    .replace(/[^A-Za-z0-9._-]/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 100);
  if (cleaned && /\.[a-z0-9]{2,5}$/i.test(cleaned)) return cleaned;
  return `document-${docId}`;
}

const presignSchema = z
  .object({
    doc_type: z.enum(DOC_TYPES),
    title: z.string().trim().min(1).max(200),
    file_name: z.string().trim().min(1).max(255),
    content_type: z.string(), // validated against ALLOWED_DOC_TYPES below
  })
  .strict();

// ── POST /v1/tenant-documents/presign ───────────────────────────────────────────────
// Mint a PRIVATE presigned PUT so the client uploads the file straight to R2 (bytes never touch our
// server). Admin-tier. The returned key binds tenant + an unguessable UUID; the client must PUT with
// the SAME Content-Type. The confirm step (below) re-binds the key.
router.post('/presign', ...adminOnly, async (req, res, next) => {
  const parsed = presignSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { content_type: contentType } = parsed.data;
  if (!ALLOWED_DOC_TYPES.has(contentType)) {
    return res.status(400).json({ error: 'unsupported_media_type' });
  }
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    // PRIVATE bucket only — never also require publicConfigured(). A signed contract must NOT be public.
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });

    const key = `${tenantDocumentPrefix(req.auth.tenantId)}${crypto.randomUUID()}.${EXT[contentType]}`;
    const uploadUrl = await r2.presignPut({ key, contentType, expiresIn: 600 });
    return res.json({ upload_url: uploadUrl, key, content_type: contentType });
  } catch (e) {
    return next(e);
  }
});

const confirmSchema = z
  .object({
    doc_type: z.enum(DOC_TYPES),
    title: z.string().trim().min(1).max(200),
    r2_key: z.string().trim().min(1).max(512),
    file_name: z.string().trim().min(1).max(255).nullish(),
    mime_type: z.string().trim().min(1).max(200).nullish(),
    size_bytes: z.number().int().nonnegative().nullish(),
    notes: z.string().trim().max(2000).nullish(),
  })
  .strict();

// ── POST /v1/tenant-documents ─────────────────────────────────────────────────────────
// Confirm an object the client just uploaded → persist the row. Admin-tier. The r2_key MUST sit under
// THIS caller's tenant prefix: a key under another tenant is rejected 400 invalid_key, so the confirm
// can't claim someone else's object.
router.post('/', ...adminOnly, async (req, res, next) => {
  const parsed = confirmSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const {
    doc_type: docType,
    title,
    r2_key: r2Key,
    file_name: fileName,
    mime_type: mimeType,
    size_bytes: sizeBytes,
    notes,
  } = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!isOwnTenantDocumentKey(r2Key, req.auth.tenantId)) {
      return res.status(400).json({ error: 'invalid_key' });
    }

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.tenant_documents
         (tenant_id, doc_type, title, r2_key, file_name, mime_type, size_bytes, uploaded_by, notes)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
       RETURNING id, tenant_id, doc_type, title, r2_key, file_name, mime_type, size_bytes,
                 uploaded_by, notes, created_at`,
      [
        req.auth.tenantId,
        docType,
        title,
        r2Key,
        fileName ?? null,
        mimeType ?? null,
        sizeBytes ?? null,
        req.auth.userId,
        notes ?? null,
      ]
    );
    return res.status(201).json({ document: rows[0] });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/tenant-documents ──────────────────────────────────────────────────────────
// List this tenant's documents (admin-tier), each with a SHORT-LIVED (≤300s) attachment download
// URL. If storage is unconfigured we still return the rows with download_url:null (don't 503 the
// whole list) — mirrors userDocuments.js's list behaviour.
router.get('/', ...adminOnly, async (req, res, next) => {
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await req.db.query(
      `SELECT id, tenant_id, doc_type, title, r2_key, file_name, mime_type, size_bytes,
              uploaded_by, notes, created_at
         FROM anvatrix.tenant_documents
        WHERE tenant_id = $1
        ORDER BY created_at DESC`,
      [req.auth.tenantId]
    );

    const storageOn = r2.isConfigured();
    const documents = [];
    for (const row of rows) {
      let downloadUrl = null;
      if (storageOn) {
        // eslint-disable-next-line no-await-in-loop
        downloadUrl = await r2.presignGet({
          key: row.r2_key,
          expiresIn: 300,
          responseContentDisposition: `attachment; filename="${sanitizeDownloadName(row.file_name || row.title, row.id)}"`,
        });
      }
      documents.push({ ...row, download_url: downloadUrl });
    }
    return res.json({ documents });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/tenant-documents/:id/download-url ─────────────────────────────────────────
// One short-lived attachment download URL for a single document (admin-tier). The row is scoped to
// this tenant by RLS, so a foreign id is a clean 404.
router.get('/:id/download-url', ...adminOnly, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await req.db.query(
      'SELECT id, r2_key, file_name, title FROM anvatrix.tenant_documents WHERE id = $1',
      [id]
    );
    const doc = rows[0];
    if (!doc) return res.status(404).json({ error: 'not_found' });
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });

    const downloadUrl = await r2.presignGet({
      key: doc.r2_key,
      expiresIn: 300,
      responseContentDisposition: `attachment; filename="${sanitizeDownloadName(doc.file_name || doc.title, doc.id)}"`,
    });
    return res.json({ download_url: downloadUrl });
  } catch (e) {
    return next(e);
  }
});

// ── DELETE /v1/tenant-documents/:id ───────────────────────────────────────────────────
// Remove a document (admin-tier). Deletes the R2 object best-effort (a missing object still
// succeeds — R2 DELETE is idempotent; a storage error is logged, not fatal) then the row. The row is
// tenant-scoped by RLS, so a foreign id is a clean 404.
router.delete('/:id', ...adminOnly, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const { rows } = await req.db.query(
      'SELECT id, r2_key FROM anvatrix.tenant_documents WHERE id = $1',
      [id]
    );
    const doc = rows[0];
    if (!doc) return res.status(404).json({ error: 'not_found' });

    if (r2.isConfigured()) {
      try {
        await r2.deleteObject(doc.r2_key);
      } catch (e) {
        logger.warn({ err: e.message, docId: id }, '[tenantDocuments] R2 delete failed — removing row anyway');
      }
    }
    await req.db.query('DELETE FROM anvatrix.tenant_documents WHERE id = $1', [id]);
    return res.json({ ok: true });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
// Test seam — the DB-free key-prefix validator (asserted without a live DB).
module.exports.__test = { tenantDocumentPrefix, isOwnTenantDocumentKey, sanitizeDownloadName };
