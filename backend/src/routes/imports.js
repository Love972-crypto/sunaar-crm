// ============================================================================
// CSV/Excel import wizard — backend (§7.10 · Sprint 5, Day 21)
// ============================================================================
//   POST  /v1/imports             create a run + presigned R2 PUT (client uploads)
//   POST  /v1/imports/:id/uploaded client finished the PUT → detect encoding
//   PATCH /v1/imports/:id          override the detected encoding
//   GET   /v1/imports/:id          run status (drives the wizard + progress bar)
//
// The client uploads the file DIRECTLY to R2 via the presigned URL — bytes never
// flow through this server. We then read the object to detect its encoding (chardet)
// and (later, Day 22-23) parse/import it. Every handler is tenant-scoped (req.db RLS
// + an explicit tenant_id filter). Column mapping, parsing + bulk insert land in the
// next days; this is upload + encoding (Day 21 EOD).

const express = require('express');
const { z } = require('zod');
const chardet = require('chardet');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const r2 = require('../services/r2');
const parse = require('../services/importParse');
const apply = require('../services/importApply');
const consentApply = require('../services/importConsentApply');
const { normalizePhone, normalizeEmail } = require('../services/normalize');
const { defaultOwnership } = require('../middleware/scope');
const { planFor } = require('../services/planLimits');

const router = express.Router();
const ID_RE = /^[0-9a-f-]{36}$/i;
const MAX_BYTES = 25 * 1024 * 1024; // 25 MB upload cap (Day 21)

const createSchema = z.object({
  file_name: z.string().trim().min(1).max(255),
  content_type: z.string().max(120).optional(),
  file_size: z.coerce.number().int().min(1).max(MAX_BYTES).optional(),
});

// Keep only safe filename chars for the R2 key (the original name is also stored).
function safeName(name) {
  const base = name.replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 120);
  return base.length ? base : 'upload';
}

// ── POST /v1/imports ──────────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, async (req, res, next) => {
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { file_name, content_type, file_size } = parsed.data;
  try {
    const ins = await req.db.query(
      `INSERT INTO anvatrix.import_runs
         (tenant_id, created_by, status, file_key, file_name, file_size, content_type)
       VALUES ($1, $2, 'uploading', '', $3, $4, $5)
       RETURNING id`,
      [req.auth.tenantId, req.auth.userId, file_name, file_size ?? null, content_type ?? null]
    );
    const id = ins.rows[0].id;
    const key = `imports/${req.auth.tenantId}/${id}/${safeName(file_name)}`;
    await req.db.query(
      `UPDATE anvatrix.import_runs SET file_key = $1 WHERE id = $2 AND tenant_id = $3`,
      [key, id, req.auth.tenantId]
    );
    const uploadUrl = await r2.presignPut({ key, contentType: content_type });
    return res.status(201).json({
      id,
      upload_url: uploadUrl,
      key,
      content_type: content_type ?? 'application/octet-stream',
      max_bytes: MAX_BYTES,
    });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/imports — recent import runs (history) ────────────────────────────
// Newest first. `undoable` = a done import (with rows added) still inside its 24h
// window — drives the Undo button on the history page.
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT id, file_name, status, rows_total, rows_imported, rows_updated, rows_errored,
              created_at,
              (undo_token IS NOT NULL AND status = 'done'
               AND created_at > now() - interval '24 hours') AS undoable
         FROM anvatrix.import_runs
        WHERE tenant_id = $1
          AND status IN ('done', 'undone', 'failed')  -- hide abandoned/in-progress runs
        ORDER BY created_at DESC
        LIMIT 30`,
      [req.auth.tenantId]
    );
    return res.json({ items: rows });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/imports/:id/uploaded ─────────────────────────────────────────────
// Client finished the presigned PUT. Confirm the object landed, detect encoding,
// flip status uploading → queued. (Row count / parsing happen on Day 22-23.)
router.post('/:id/uploaded', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const { rows } = await req.db.query(
      `SELECT file_key, status FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    const key = rows[0].file_key;

    let head;
    try {
      head = await r2.headObject(key); // confirms the upload actually landed in R2
    } catch {
      return res.status(409).json({ error: 'upload_not_complete' });
    }

    const bytes = await r2.getObjectBytes(key);
    // chardet returns a name like 'UTF-8' / 'windows-1252' / 'ISO-8859-1'.
    const encoding = chardet.detect(bytes) || 'UTF-8';

    const upd = await req.db.query(
      `UPDATE anvatrix.import_runs
          SET status = 'queued', encoding = $1,
              file_size = COALESCE($2, file_size), updated_at = now()
        WHERE id = $3 AND tenant_id = $4
        RETURNING id, status, encoding, file_size`,
      [encoding, head.size, id, req.auth.tenantId]
    );
    return res.json(upd.rows[0]);
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/imports/:id ─────────────────────────────────────────────────────
// Override the detected encoding (e.g. user picks windows-1252 for an old Excel).
const patchSchema = z.object({ encoding: z.string().trim().min(1).max(40) }).strict();
router.patch('/:id', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.import_runs SET encoding = $1, updated_at = now()
        WHERE id = $2 AND tenant_id = $3 RETURNING id, encoding`,
      [parsed.data.encoding, id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    return res.json(rows[0]);
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/imports/:id ───────────────────────────────────────────────────────
router.get('/:id', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `SELECT id, status, file_name, file_size, content_type, encoding, rows_total,
              rows_processed, rows_imported, rows_updated, rows_skipped, rows_flagged,
              rows_errored, error, created_at
         FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    return res.json(rows[0]);
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/imports/:id/preview ───────────────────────────────────────────────
// Parse the uploaded file → headers + sample rows + an auto-suggested column map
// + per-column date-format detection. Drives wizard step 3 (mapping) + 4 (dates).
router.get('/:id/preview', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const { rows } = await req.db.query(
      `SELECT file_key, file_name, content_type, encoding
         FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    const run = rows[0];

    const buffer = await r2.getObjectBytes(run.file_key);
    // Diagnostic: the BYTE COUNT instantly separates "empty upload" (web 0-byte
    // bug) from a real parse failure. No row content is logged (PII-safe).
    const diag = { id, bytes: buffer.length, fileName: run.file_name, contentType: run.content_type, encoding: run.encoding };
    let parsed;
    try {
      parsed = await parse.parseFile({
        buffer,
        encoding: run.encoding,
        fileName: run.file_name || '',
        contentType: run.content_type || '',
      });
    } catch (e) {
      if (req.log) req.log.warn({ ...diag, err: e.message }, '[import] preview parse_failed');
      return res.status(422).json({ error: 'parse_failed', message: e.message, bytes: buffer.length });
    }
    if (!parsed.headers.length) {
      if (req.log) req.log.warn({ ...diag, rows: parsed.rows.length }, '[import] preview no_headers');
      return res.status(422).json({ error: 'no_headers', bytes: buffer.length });
    }
    if (req.log) req.log.info({ ...diag, headers: parsed.headers.length, rows: parsed.rows.length }, '[import] preview ok');

    // Day-78 T2: ?mode=consent swaps the mapping targets + auto-suggest to the consent set
    // (phone/consented_at/proof_url + the 4 marketing channels) so the SAME wizard drives a
    // consent import without offering customer-create fields.
    const consentMode = req.query.mode === 'consent';
    const SAMPLE = 15;
    return res.json({
      headers: parsed.headers,
      sample_rows: parsed.rows.slice(0, SAMPLE),
      total_sample: parsed.rows.length,
      suggested_mapping: consentMode
        ? consentApply.suggestConsentMapping(parsed.headers)
        : parse.suggestMapping(parsed.headers),
      date_columns: parse.analyzeDateColumns(parsed.headers, parsed.rows),
      field_targets: consentMode ? consentApply.CONSENT_FIELD_TARGETS : parse.FIELD_TARGETS,
    });
  } catch (e) {
    return next(e);
  }
});

// ── PUT /v1/imports/:id/mapping ───────────────────────────────────────────────
// Persist the confirmed column→field map + per-column date formats to
// mapping_config (JSONB). Step 5 (Day 23) reads this to validate + insert.
const mappingSchema = z
  .object({
    // { "<header>": "<customer field>" } — only headers the user chose to import.
    mapping: z.record(z.string(), z.string()),
    // { "<header>": "ISO" | "DMY" | "MDY" } for date columns the user confirmed.
    date_formats: z.record(z.string(), z.enum(['ISO', 'DMY', 'MDY'])).optional(),
  })
  .strict();
router.put('/:id/mapping', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = mappingSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.import_runs
          SET mapping_config = $1, updated_at = now()
        WHERE id = $2 AND tenant_id = $3
        RETURNING id, status`,
      [JSON.stringify(parsed.data), id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    return res.json(rows[0]);
  } catch (e) {
    return next(e);
  }
});

// Load a run + its parsed rows + confirmed mapping (shared by /validate and /run).
async function loadRunForApply(req) {
  const { id } = req.params;
  const { rows } = await req.db.query(
    `SELECT file_key, file_name, content_type, encoding, mapping_config
       FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
    [id, req.auth.tenantId]
  );
  if (!rows[0]) return { error: 'not_found' };
  const run = rows[0];
  const mapping = run.mapping_config && run.mapping_config.mapping;
  const dateFormats = (run.mapping_config && run.mapping_config.date_formats) || {};
  if (!mapping || !Object.keys(mapping).length) return { error: 'no_mapping' };
  const buffer = await r2.getObjectBytes(run.file_key);
  let parsed;
  try {
    parsed = await parse.parseFile({
      buffer,
      encoding: run.encoding,
      fileName: run.file_name || '',
      contentType: run.content_type || '',
    });
  } catch (e) {
    return { error: 'parse_failed', message: e.message };
  }
  if (!parsed.headers.length) return { error: 'no_headers' };
  return { id, parsed, mapping, dateFormats };
}

// ── POST /v1/imports/:id/validate ─────────────────────────────────────────────
// Dry run: build + validate every row against the saved mapping → error count +
// a preview of the first valid rows. Writes NOTHING (drives wizard step 5).
router.post('/:id/validate', authRequired, tenantContext, async (req, res, next) => {
  if (!ID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const loaded = await loadRunForApply(req);
    if (loaded.error) {
      const code = loaded.error === 'not_found' ? 404 : loaded.error === 'no_mapping' ? 400 : 422;
      return res.status(code).json({ error: loaded.error, message: loaded.message });
    }
    const { parsed, mapping, dateFormats } = loaded;
    let valid = 0;
    let errored = 0;
    const errors = [];
    const preview = [];
    parsed.rows.forEach((row, i) => {
      const fields = apply.buildRow(parsed.headers, row, mapping, dateFormats);
      const v = apply.validateRow(fields);
      if (v.ok) {
        valid += 1;
        if (preview.length < 10) preview.push(fields);
      } else {
        errored += 1;
        if (errors.length < 20) errors.push({ row: i + 2, message: v.error }); // +2: 1-based + header row
      }
    });
    return res.json({ total: parsed.rows.length, valid, errored, errors, preview });
  } catch (e) {
    return next(e);
  }
});

// Insert (phone-less) or upsert-by-phone (Tier-1 dedup, §7.3) ONE built+normalized
// row. Returns { inserted } — false means an existing lead with the same phone was
// merged/touched (DO UPDATE never clobbers an existing non-null with a null).
async function applyImportRow(db, tenantId, createdBy, importRunId, f, owner) {
  const phone = normalizePhone(f.phone);
  const emailNorm = normalizeEmail(f.email);
  const p = [
    tenantId, createdBy, f.name,
    f.email || null, emailNorm,
    f.dob || null, f.doa || null, f.gender || null,
    f.city || null, f.state || null, f.pincode || null, f.country || null,
    f.lifecycle_stage || 'lead', f.temperature || null, f.tags || null, f.notes || null,
  ];

  if (phone && phone.e164) {
    const { rows } = await db.query(
      `INSERT INTO anvatrix.customers AS c
         (tenant_id, created_by, name, email, email_normalized,
          dob, doa, gender, city, state, pincode, country,
          lifecycle_stage, temperature, tags, notes,
          phone_e164, phone_type, import_run_id, assigned_agent_id, branch_id,
          first_contacted_at, last_contacted_at, last_engaged_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21, now(), now(), now())
       ON CONFLICT (tenant_id, phone_e164) WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL
       DO UPDATE SET
         email            = COALESCE(c.email, EXCLUDED.email),
         email_normalized = COALESCE(c.email_normalized, EXCLUDED.email_normalized),
         phone_type       = COALESCE(c.phone_type, EXCLUDED.phone_type),
         dob              = COALESCE(c.dob, EXCLUDED.dob),
         doa              = COALESCE(c.doa, EXCLUDED.doa),
         gender           = COALESCE(c.gender, EXCLUDED.gender),
         city             = COALESCE(c.city, EXCLUDED.city),
         state            = COALESCE(c.state, EXCLUDED.state),
         pincode          = COALESCE(c.pincode, EXCLUDED.pincode),
         country          = COALESCE(c.country, EXCLUDED.country),
         temperature      = COALESCE(c.temperature, EXCLUDED.temperature),
         notes            = COALESCE(c.notes, EXCLUDED.notes),
         tags             = CASE WHEN c.tags IS NULL OR c.tags = '{}' THEN EXCLUDED.tags ELSE c.tags END,
         assigned_agent_id = COALESCE(c.assigned_agent_id, EXCLUDED.assigned_agent_id),
         branch_id        = COALESCE(c.branch_id, EXCLUDED.branch_id),
         last_contacted_at = now(), last_engaged_at = now(), updated_at = now()
       RETURNING c.id, (xmax = 0) AS inserted`,
      [...p, phone.e164, phone.type || null, importRunId, owner.assignedAgentId, owner.branchId]
    );
    const inserted = rows[0].inserted === true;
    // Only a NEW lead gets the file's source; a lead that already existed keeps its own history.
    if (inserted) await recordImportSource(db, tenantId, rows[0].id, importRunId, f.source);
    return { inserted };
  }

  const { rows: made } = await db.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, created_by, name, email, email_normalized,
        dob, doa, gender, city, state, pincode, country,
        lifecycle_stage, temperature, tags, notes, import_run_id, assigned_agent_id, branch_id,
        first_contacted_at, last_contacted_at, last_engaged_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19, now(), now(), now())
     RETURNING id`,
    [...p, importRunId, owner.assignedAgentId, owner.branchId]
  );
  await recordImportSource(db, tenantId, made[0].id, importRunId, f.source);
  return { inserted: true };
}

// The lead's source row (the "Source" cell of the Lead Inbox and the source reports read
// customer_sources). 21-Dec-2026: the file's Source column used to be mapped and then dropped.
async function recordImportSource(db, tenantId, customerId, importRunId, sourceText) {
  const src = apply.importSourceFor(sourceText);
  await db.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, source_subtype, is_first_touch, is_last_touch, captured_at, metadata)
     VALUES ($1, $2, $3, $4, TRUE, TRUE, now(), $5::jsonb)`,
    [tenantId, customerId, src.source, src.source_subtype, JSON.stringify({ import_run_id: importRunId })]
  );
}

// ── POST /v1/imports/:id/run ──────────────────────────────────────────────────
// Commit the import: insert/upsert every valid row (Tier-1 phone dedup → merge),
// tally counters, set status='done'. SYNCHRONOUS (blueprint §7.10: ≤5k rows run
// inline; a background worker for huge files is a later optimization — no Redis).
router.post('/:id/run', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const loaded = await loadRunForApply(req);
    if (loaded.error) {
      const code = loaded.error === 'not_found' ? 404 : loaded.error === 'no_mapping' ? 400 : 422;
      return res.status(code).json({ error: loaded.error, message: loaded.message });
    }
    const { parsed, mapping, dateFormats } = loaded;

    // C1: stamp ownership so the importer can SEE their own imported leads (own-scope → self,
    // manager → their branch); admins read all so nothing is forced.
    const owner = defaultOwnership(req.auth);
    // B1: enforce the plan's max_leads cap — the import path must not bypass the 402 gate that
    // every other create path uses. Compute remaining capacity once up front.
    const { limits } = await planFor(req.db, req.auth.tenantId);
    const maxLeads = limits && limits.max_leads != null ? Number(limits.max_leads) : null;
    let remainingLeads = Infinity;
    if (maxLeads != null) {
      const { rows: lc } = await req.db.query(
        `SELECT count(*)::int AS n FROM anvatrix.customers WHERE tenant_id = $1 AND deleted_at IS NULL`,
        [req.auth.tenantId]
      );
      remainingLeads = Math.max(0, maxLeads - lc[0].n);
    }

    let imported = 0;
    let updated = 0;
    let errored = 0;
    const errors = [];
    for (let i = 0; i < parsed.rows.length; i++) {
      const fields = apply.buildRow(parsed.headers, parsed.rows[i], mapping, dateFormats);
      const v = apply.validateRow(fields);
      if (!v.ok) {
        errored += 1;
        if (errors.length < 20) errors.push({ row: i + 2, message: v.error });
        continue;
      }
      // B1: stop inserting once the plan's lead capacity is exhausted (NEW inserts only count;
      // merges of existing leads before the cap is hit still went through). The remaining rows are
      // reported as errored — never silently inserted past the cap.
      if (imported >= remainingLeads) {
        errored += 1;
        if (errors.length < 20) {
          errors.push({ row: i + 2, message: 'Plan lead limit reached — upgrade to import more leads' });
        }
        continue;
      }
      try {
        // Per-row SAVEPOINT: a single row's DB error (a bad value, a constraint
        // hit) must roll back ONLY that row — without it, one error aborts the
        // whole request transaction (25P02) and tenantContext ROLLBACKs every
        // already-inserted good row (500, zero persisted).
        await req.db.query('SAVEPOINT import_row');
        const r = await applyImportRow(req.db, req.auth.tenantId, req.auth.userId, id, fields, owner);
        await req.db.query('RELEASE SAVEPOINT import_row');
        if (r.inserted) imported += 1;
        else updated += 1;
      } catch (e) {
        await req.db.query('ROLLBACK TO SAVEPOINT import_row').catch(() => {});
        errored += 1;
        if (errors.length < 20) errors.push({ row: i + 2, message: 'Could not save this row' });
        if (req.log) req.log.warn({ id, row: i + 2, err: e.message }, '[import] row failed');
      }
    }
    const processed = imported + updated + errored;
    // Stamp a fresh undo_token only if this run actually INSERTED rows (only
    // inserts are undoable; a 0-insert run has nothing to roll back).
    await req.db.query(
      `UPDATE anvatrix.import_runs
          SET status = 'done', rows_total = $1, rows_processed = $2, rows_imported = $3,
              rows_updated = $4, rows_skipped = 0, rows_errored = $5,
              undo_token = CASE WHEN $3 > 0 THEN gen_random_uuid() ELSE NULL END,
              updated_at = now()
        WHERE id = $6 AND tenant_id = $7`,
      [parsed.rows.length, processed, imported, updated, errored, id, req.auth.tenantId]
    );
    return res.json({
      id,
      status: 'done',
      total: parsed.rows.length,
      imported,
      updated,
      errored,
      errors,
    });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/imports/:id/run-consent (Day 78 T2) ──────────────────────────────
// Bulk CONSENT update for migrated customers. ADMIN-ONLY (consent is compliance-sensitive).
// MATCH-only: every row updates an EXISTING customer's consent (never creates a lead). An
// unmatched / DPDP-invalid row is counted as an error (download errors.csv to fix + re-run).
// run_type='consent_import' + imported=0 + undo_token=NULL → the run is never "undoable", so
// the customer-delete undo can never touch the merely-updated customers (no import_run_id either).
const CONSENT_IMPORT_MAX_ROWS = 5000; // mirror the §7.10 synchronous-import cap (no queue infra yet)
// import_runs.run_type ships in the Day-78 migration. Until it exists, the run-consent finalize must
// NOT reference it (else a 42703 500s the run). Latch like consentManager.reminderColumnReady —
// cache only a confirmed true. The column DEFAULTs to 'customer_data', so omitting it pre-migration
// is safe (a consent run pre-migration is an edge case anyway — the consent_audit_log won't exist).
let _runTypeColReady = false;
async function runTypeColumnReady(db) {
  if (_runTypeColReady) return true;
  try {
    const r = await db.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'import_runs'
          AND column_name = 'run_type' LIMIT 1`,
    );
    if (r.rowCount > 0) _runTypeColReady = true;
  } catch (_) { /* never cache a miss */ }
  return _runTypeColReady;
}
router.post('/:id/run-consent', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
    try {
      const loaded = await loadRunForApply(req);
      if (loaded.error) {
        const code = loaded.error === 'not_found' ? 404 : loaded.error === 'no_mapping' ? 400 : 422;
        return res.status(code).json({ error: loaded.error, message: loaded.message });
      }
      const { parsed, mapping, dateFormats } = loaded;
      if (parsed.rows.length > CONSENT_IMPORT_MAX_ROWS) {
        return res.status(413).json({ error: 'too_many_rows', max: CONSENT_IMPORT_MAX_ROWS });
      }
      const ctx = { tenantId: req.auth.tenantId, changedBy: req.auth.userId,
        ip: req.ip || null, userAgent: req.get('user-agent') || null };

      let matched = 0;
      let errored = 0;
      const errors = [];
      const seen = new Set(); // in-file dedup by normalized phone (last-write-wins otherwise)
      for (let i = 0; i < parsed.rows.length; i++) {
        const fields = consentApply.buildConsentRow(parsed.headers, parsed.rows[i], mapping, dateFormats);
        const p = normalizePhone(fields.phone || '');
        const key = p && p.e164;
        if (key && seen.has(key)) {
          errored += 1;
          if (errors.length < 50) errors.push({ row: i + 2, error: 'duplicate_in_file' });
          continue;
        }
        if (key) seen.add(key);
        try {
          // eslint-disable-next-line no-await-in-loop
          const r = await consentApply.applyConsentRow(req.db, ctx, fields);
          if (r.matched && !r.error) matched += 1;
          else {
            errored += 1;
            if (errors.length < 50) errors.push({ row: i + 2, error: r.error });
          }
        } catch (e) {
          errored += 1;
          if (errors.length < 50) errors.push({ row: i + 2, error: 'apply_failed' });
          if (req.log) req.log.warn({ id, row: i + 2, err: e.message }, '[consent-import] row failed');
        }
      }
      const processed = matched + errored;
      const rtClause = (await runTypeColumnReady(req.db)) ? ", run_type = 'consent_import'" : '';
      await req.db.query(
        `UPDATE anvatrix.import_runs
            SET status = 'done'${rtClause}, rows_total = $1, rows_processed = $2,
                rows_imported = 0, rows_updated = $3, rows_skipped = 0, rows_errored = $4,
                undo_token = NULL, updated_at = now()
          WHERE id = $5 AND tenant_id = $6`,
        [parsed.rows.length, processed, matched, errored, id, req.auth.tenantId],
      );
      return res.json({ id, status: 'done', total: parsed.rows.length, matched, errored, errors });
    } catch (e) {
      return next(e);
    }
  });

// ── CSV cell escaping + §7.10 formula-injection guard ─────────────────────────
function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`; // neutralise spreadsheet formula triggers
  if (/[",\r\n]/.test(s)) s = `"${s.replace(/"/g, '""')}"`;
  return s;
}
const csvLine = (arr) => arr.map(csvCell).join(',');

// ── GET /v1/imports/:id/errors.csv ────────────────────────────────────────────
// Re-validate the file + stream back ONLY the failing rows, with an extra
// "Import error" column, so the user can fix them and re-upload.
router.get('/:id/errors.csv', authRequired, tenantContext, async (req, res, next) => {
  if (!ID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
  if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unavailable' });
  try {
    const loaded = await loadRunForApply(req);
    if (loaded.error) {
      const code = loaded.error === 'not_found' ? 404 : loaded.error === 'no_mapping' ? 400 : 422;
      return res.status(code).json({ error: loaded.error });
    }
    const { parsed, mapping, dateFormats } = loaded;
    const lines = [csvLine([...parsed.headers, 'Import error'])];
    parsed.rows.forEach((row) => {
      const v = apply.validateRow(apply.buildRow(parsed.headers, row, mapping, dateFormats));
      if (!v.ok) lines.push(csvLine([...row, v.error]));
    });
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', `attachment; filename="import-${req.params.id}-errors.csv"`);
    return res.send(`﻿${lines.join('\r\n')}`); // BOM → Excel reads it as UTF-8
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/imports/:id/undo ─────────────────────────────────────────────────
// Within 24h of a done import, soft-delete ONLY the rows it INSERTED (merged /
// pre-existing rows are left untouched). A 2nd undo → 409 already_undone.
router.post('/:id/undo', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rows } = await req.db.query(
      `SELECT status, undo_token, created_at FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });
    const run = rows[0];
    if (run.status === 'undone') return res.status(409).json({ error: 'already_undone' });
    if (run.status !== 'done' || !run.undo_token) return res.status(409).json({ error: 'not_undoable' });
    if (Date.now() - new Date(run.created_at).getTime() > 24 * 60 * 60 * 1000) {
      return res.status(409).json({ error: 'undo_expired' });
    }
    const del = await req.db.query(
      `UPDATE anvatrix.customers SET deleted_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND import_run_id = $2 AND deleted_at IS NULL`,
      [req.auth.tenantId, id]
    );
    await req.db.query(
      `UPDATE anvatrix.import_runs SET status = 'undone', undo_token = NULL, updated_at = now()
        WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    return res.json({ id, status: 'undone', removed: del.rowCount });
  } catch (e) {
    return next(e);
  }
});

// ── DELETE /v1/imports/:id?with_leads=true|false ──────────────────────────────
// Remove an import from history. `with_leads=true` also soft-deletes the leads it
// added (anytime — not the 24h undo window); otherwise the leads stay (they're real
// leads now). Always purges the raw R2 file (data-minimisation) + deletes the record.
router.delete('/:id', authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!ID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const withLeads = req.query.with_leads === 'true';
  try {
    const { rows } = await req.db.query(
      `SELECT file_key FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not_found' });

    let removedLeads = 0;
    if (withLeads) {
      const del = await req.db.query(
        `UPDATE anvatrix.customers SET deleted_at = now(), updated_at = now()
          WHERE tenant_id = $1 AND import_run_id = $2 AND deleted_at IS NULL`,
        [req.auth.tenantId, id]
      );
      removedLeads = del.rowCount;
    }

    const fileKey = rows[0].file_key;
    if (fileKey && r2.isConfigured()) {
      try {
        await r2.deleteObject(fileKey);
      } catch (e) {
        if (req.log) req.log.warn({ err: e.message, id }, '[import] file purge on delete failed (soft)');
      }
    }
    await req.db.query(`DELETE FROM anvatrix.import_runs WHERE id = $1 AND tenant_id = $2`,
      [id, req.auth.tenantId]);

    return res.json({ id, deleted: true, removed_leads: removedLeads });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
