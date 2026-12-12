// ============================================================================
// Anvatrix AI CRM — Employee documents (KYC) — private presign / list / delete
//                                            (HRMS Phase 1 · Day 3 · §5.6, §6)
// ============================================================================
// Mounted at `/v1/users`, so every path is `/v1/users/:id/...` where `:id` is the
// EMPLOYEE the document belongs to:
//   GET    /v1/users/:id/document-types        catalog (manager-tier, lazy-seeded)
//   POST   /v1/users/:id/documents/presign     mint a PRIVATE PUT url (admin-tier)
//   POST   /v1/users/:id/documents             confirm an uploaded object (admin-tier)
//   GET    /v1/users/:id/documents             list + short-lived download urls (manager-tier)
//   DELETE /v1/users/:id/documents/:docId      remove a document (admin-tier)
//
// These are KYC / statutory PII, so they live in the PRIVATE R2 bucket — we only ever use
// the private primitives (presignPut / presignGet / deleteObject / isConfigured). We NEVER
// touch the public-bucket helpers (presignPublicPut / publicUrl / publicConfigured): a public
// URL for an Aadhaar/PAN scan would be a data leak. The R2 key binds BOTH the tenant and the
// employee — `tenant/<tenantId>/employee_document/<userId>/<uuid>.<ext>` — and the confirm step
// re-checks that prefix so a caller can't attach an object that lives under another tenant OR
// another employee.
//
// HARD DEP — Day 1's tables (document_types / employee_documents) + the users HR columns are
// applied BY HAND by the owner. Until then every handler 503s `not_migrated` (to_regclass gate)
// and the integration suite self-skips. Wiring into server.js is done by another agent (Day-3
// step 9): `app.use('/v1/users', userDocumentRoutes)` AFTER userRoutes (users.js matches only
// `/:id` exactly, never `/:id/documents`, so there is no collision).

const express = require('express');
const crypto = require('crypto');
const { z } = require('zod');

const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { seedDocumentTypes } = require('../services/documentTypeDefaults');
const r2 = require('../services/r2');

// `mergeParams` so `:id` (the employee) from the `/v1/users` mount is visible here.
const router = express.Router({ mergeParams: true });

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Allowed upload content-types → file extension. KYC docs are scans/photos/PDFs ONLY:
// no SVG (can carry script), no MP4 (not a document). Mirrors uploads.js EXT but trimmed.
const EXT = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/webp': 'webp',
  'application/pdf': 'pdf',
};
const ALLOWED_DOC_TYPES = new Set(Object.keys(EXT));

const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');

// Only `pf_applicable` is evaluable in Phase 1 (it is a real users column). The
// `experienced` / `mid_year_joiner` conditionals ship in the catalog's CHECK but
// there is no employee fact to evaluate them against yet, so completeness ignores
// them (see Risk #4 — Phase 2 adds those facts).
const EVALUABLE_CONDITIONS = new Set(['pf_applicable']);

// True once Day-1's migration has been applied by hand. Probing employee_documents is
// enough (document_types is created in the same migration). Mirrors calls.js
// callRecordingsTableReady — a TABLE-existence check, nothing more.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.employee_documents') AS t");
  return rows[0] && rows[0].t != null;
}

// Resolve the target employee under the caller's scope. Admin/super_admin act tenant-wide
// (RLS already pins to the tenant); a manager may only touch a user in their OWN
// branch. We 404 (not 403) on an out-of-branch user so it doesn't leak that the user exists.
// The null/null guard is REQUIRED: JS `null !== null` is false, so without it a branchless
// manager could read a branchless (unassigned) user — mirrors users.js GET /:id (L165-170).
async function loadEmployeeForCaller(db, auth, userId) {
  const { rows } = await db.query(
    'SELECT id, branch_id FROM anvatrix.users WHERE id = $1',
    [userId]
  );
  const row = rows[0];
  if (!row) return null;
  if (
    auth.role === 'manager' &&
    (auth.branchId == null || row.branch_id !== auth.branchId)
  ) {
    return null;
  }
  return row;
}

// Confirm a doc_type_id belongs to this tenant (RLS already scopes the read; this turns a
// bad/foreign id into a clean 400 instead of an FK-violation 500 on INSERT).
async function docTypeExists(db, tenantId, docTypeId) {
  const { rows } = await db.query(
    'SELECT id FROM anvatrix.document_types WHERE id = $1 AND tenant_id = $2',
    [docTypeId, tenantId]
  );
  return rows.length > 0;
}

// Attachment Content-Disposition for a download URL. The file_name is operator-supplied, so
// strip everything but [A-Za-z0-9._-] (no CRLF / header break / quote escape) and fall back to
// a deterministic name when nothing usable remains. Mirrors calls.js sanitizeDownloadName.
function sanitizeDownloadName(fileName, docId) {
  const cleaned = String(fileName || '')
    .replace(/[^A-Za-z0-9._-]/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 100);
  if (cleaned && /\.[a-z0-9]{2,5}$/i.test(cleaned)) return cleaned;
  return `document-${docId}`;
}

// ── GET /v1/users/:id/document-types ───────────────────────────────────────────────
// The per-tenant KYC catalog (manager-tier read). Lazy-seeds the §5.6 defaults for any tenant
// provisioned before this module existed (count==0 → seedDocumentTypes), mirroring the
// wage-components "first open" backfill. Returns the fields the Documents UI needs, grouped.
router.get('/:id/document-types', authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const employee = await loadEmployeeForCaller(req.db, req.auth, id);
    if (!employee) return res.status(404).json({ error: 'not_found' });

    const seeded = await req.db.query(
      'SELECT count(*)::int AS n FROM anvatrix.document_types WHERE tenant_id = $1',
      [req.auth.tenantId]
    );
    if (seeded.rows[0].n === 0) await seedDocumentTypes(req.db, req.auth.tenantId);

    const { rows } = await req.db.query(
      `SELECT id, category, name, is_mandatory, conditional_rule, sort_order
         FROM anvatrix.document_types
        WHERE tenant_id = $1
        ORDER BY sort_order ASC, category ASC`,
      [req.auth.tenantId]
    );
    return res.json({ document_types: rows });
  } catch (e) {
    return next(e);
  }
});

const presignSchema = z
  .object({
    doc_type_id: z.string().uuid(),
    file_name: z.string().trim().min(1).max(255),
    content_type: z.string(), // validated against ALLOWED_DOC_TYPES below
  })
  .strict();

// ── POST /v1/users/:id/documents/presign ───────────────────────────────────────────
// Mint a PRIVATE presigned PUT so the client uploads the file straight to R2 (bytes never touch
// our server). Admin-tier. The returned key binds tenant + employee + an unguessable UUID; the
// client must PUT with the SAME Content-Type. The confirm step (below) re-binds the key.
router.post('/:id/documents/presign', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = presignSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { doc_type_id: docTypeId, content_type: contentType } = parsed.data;
  if (!ALLOWED_DOC_TYPES.has(contentType)) {
    return res.status(400).json({ error: 'unsupported_media_type' });
  }
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const employee = await loadEmployeeForCaller(req.db, req.auth, id);
    if (!employee) return res.status(404).json({ error: 'not_found' });
    // PRIVATE bucket only — never also require publicConfigured(). A KYC scan must NOT be public.
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
    if (!(await docTypeExists(req.db, req.auth.tenantId, docTypeId))) {
      return res.status(400).json({ error: 'invalid_doc_type' });
    }

    const key = `tenant/${req.auth.tenantId}/employee_document/${id}/${crypto.randomUUID()}.${EXT[contentType]}`;
    const uploadUrl = await r2.presignPut({ key, contentType, expiresIn: 600 });
    return res.json({ upload_url: uploadUrl, key, content_type: contentType });
  } catch (e) {
    return next(e);
  }
});

const confirmSchema = z
  .object({
    doc_type_id: z.string().uuid(),
    file_name: z.string().trim().min(1).max(255),
    r2_key: z.string().trim().min(1).max(512),
  })
  .strict();

// ── POST /v1/users/:id/documents ────────────────────────────────────────────────────
// Confirm an object the client just uploaded → persist the row. Admin-tier. The r2_key MUST sit
// under THIS caller's tenant + THIS employee's prefix (binds both): a key under another tenant or
// another user is rejected 400 invalid_key, so the confirm can't claim someone else's object.
router.post('/:id/documents', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = confirmSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { doc_type_id: docTypeId, file_name: fileName, r2_key: r2Key } = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const employee = await loadEmployeeForCaller(req.db, req.auth, id);
    if (!employee) return res.status(404).json({ error: 'not_found' });

    const prefix = `tenant/${req.auth.tenantId}/employee_document/${id}/`;
    if (!r2Key.startsWith(prefix)) return res.status(400).json({ error: 'invalid_key' });
    if (!(await docTypeExists(req.db, req.auth.tenantId, docTypeId))) {
      return res.status(400).json({ error: 'invalid_doc_type' });
    }

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.employee_documents
         (tenant_id, user_id, doc_type_id, file_name, r2_key, uploaded_by)
       VALUES ($1, $2, $3, $4, $5, $6)
       RETURNING id, tenant_id, user_id, doc_type_id, file_name, r2_key, uploaded_by, expires_at, created_at`,
      [req.auth.tenantId, id, docTypeId, fileName, r2Key, req.auth.userId]
    );
    return res.status(201).json({ document: rows[0] });
  } catch (e) {
    return next(e);
  }
});

// Build the completeness summary: which MANDATORY (and applicable-conditional) catalog entries
// the employee has NOT uploaded yet. Phase 1 only evaluates `pf_applicable` (a real column); the
// other conditionals are excluded (see Risk #4). `uploadedTypeIds` is a Set of doc_type_id the
// employee already has a row for.
function buildCompleteness(catalog, uploadedTypeIds, pfApplicable) {
  const missingMandatory = [];
  const missingConditional = [];
  for (const dt of catalog) {
    if (uploadedTypeIds.has(dt.id)) continue;
    if (dt.is_mandatory) {
      missingMandatory.push({ id: dt.id, category: dt.category, name: dt.name });
      continue;
    }
    // Only evaluable conditionals count; `pf_applicable` applies when the employee is PF-enrolled.
    if (
      dt.conditional_rule &&
      EVALUABLE_CONDITIONS.has(dt.conditional_rule) &&
      dt.conditional_rule === 'pf_applicable' &&
      pfApplicable
    ) {
      missingConditional.push({ id: dt.id, category: dt.category, name: dt.name });
    }
  }
  return { missing_mandatory: missingMandatory, missing_conditional: missingConditional };
}

// ── GET /v1/users/:id/documents ─────────────────────────────────────────────────────
// List the employee's uploaded documents (manager-tier, branch-scoped) joined to the catalog,
// each with a SHORT-LIVED (≤300s) attachment download URL. If storage is unconfigured we still
// return the rows with download_url:null (don't 503 the whole list). Also returns a completeness
// summary computed from the catalog + the employee's pf_applicable flag.
router.get('/:id/documents', authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    // Need pf_applicable for the completeness summary; loadEmployeeForCaller also enforces the
    // manager own-branch 404 guard, so fetch the flag in the same scoped read.
    const { rows: empRows } = await req.db.query(
      'SELECT id, branch_id, pf_applicable FROM anvatrix.users WHERE id = $1',
      [id]
    );
    const employee = empRows[0];
    if (
      !employee ||
      (req.auth.role === 'manager' &&
        (req.auth.branchId == null || employee.branch_id !== req.auth.branchId))
    ) {
      return res.status(404).json({ error: 'not_found' });
    }

    const { rows } = await req.db.query(
      `SELECT d.id, d.tenant_id, d.user_id, d.doc_type_id, d.file_name, d.r2_key,
              d.uploaded_by, d.expires_at, d.created_at,
              dt.category, dt.name, dt.is_mandatory
         FROM anvatrix.employee_documents d
         JOIN anvatrix.document_types dt ON dt.id = d.doc_type_id
        WHERE d.tenant_id = $1 AND d.user_id = $2
        ORDER BY d.created_at DESC`,
      [req.auth.tenantId, id]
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
          responseContentDisposition: `attachment; filename="${sanitizeDownloadName(row.file_name, row.id)}"`,
        });
      }
      documents.push({ ...row, download_url: downloadUrl });
    }

    // Completeness needs the FULL catalog (not only typed-uploaded rows). Lazy-seed if empty so
    // the summary is meaningful for a never-touched tenant (mirrors the document-types endpoint).
    const seeded = await req.db.query(
      'SELECT count(*)::int AS n FROM anvatrix.document_types WHERE tenant_id = $1',
      [req.auth.tenantId]
    );
    if (seeded.rows[0].n === 0) await seedDocumentTypes(req.db, req.auth.tenantId);
    const { rows: catalog } = await req.db.query(
      `SELECT id, category, name, is_mandatory, conditional_rule
         FROM anvatrix.document_types
        WHERE tenant_id = $1`,
      [req.auth.tenantId]
    );
    const uploadedTypeIds = new Set(rows.map((r) => r.doc_type_id).filter(Boolean));
    const completeness = buildCompleteness(catalog, uploadedTypeIds, employee.pf_applicable === true);

    return res.json({ documents, completeness });
  } catch (e) {
    return next(e);
  }
});

// ── DELETE /v1/users/:id/documents/:docId ───────────────────────────────────────────
// Remove a document (admin-tier). Deletes the R2 object best-effort (a missing object still
// succeeds — R2 DELETE is idempotent; a storage error is logged, not fatal) then the row.
router.delete('/:id/documents/:docId', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id, docId } = req.params;
  if (!UUID_RE.test(id) || !UUID_RE.test(docId)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    // Scope the lookup to this employee so an admin can't delete another user's doc via this path.
    const { rows } = await req.db.query(
      'SELECT id, r2_key FROM anvatrix.employee_documents WHERE id = $1 AND user_id = $2',
      [docId, id]
    );
    const doc = rows[0];
    if (!doc) return res.status(404).json({ error: 'not_found' });

    if (r2.isConfigured()) {
      try {
        await r2.deleteObject(doc.r2_key);
      } catch (e) {
        logger.warn({ err: e.message, docId, userId: id }, '[userDocuments] R2 delete failed — removing row anyway');
      }
    }
    await req.db.query('DELETE FROM anvatrix.employee_documents WHERE id = $1 AND user_id = $2', [docId, id]);
    return res.json({ ok: true });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
