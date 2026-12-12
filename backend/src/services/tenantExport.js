'use strict';
// ============================================================================
// Day 146 — Tenant data export builder (DPDP §11 right to access/portability).
// Produces an ENCRYPTED ZIP of all of a tenant's business data: one <table>.json per
// tenant-scoped table plus a manifest.json. The tenant table list is discovered
// DYNAMICALLY (every anvatrix table with a tenant_id column) so a future table is
// included automatically — minus an explicit DENYLIST of secret/ephemeral tables that
// hold credentials or auth tokens (never part of a data-subject export).
//
// The ZIP bytes are AES-256-GCM-encrypted at rest via services/encrypt.js before they
// ever touch R2, so a leaked presigned URL (or R2 itself) never exposes raw PII. The
// caller (jobs/tenantExportSweeper.js) uploads the returned buffer and presigns a link.
// ============================================================================
const JSZip = require('jszip');
const { encrypt, isConfigured: encryptConfigured } = require('./encrypt');

// Tables to EXCLUDE from a data-subject export: encrypted credentials/tokens and ephemeral
// auth/idempotency rows. They are not personal data the principal cares about, and several hold
// secrets that must never leave the system even inside an (also-encrypted) archive.
const EXPORT_DENYLIST = new Set([
  'tenant_comms_config', // encrypted WhatsApp BSP / Cloud API tokens
  'tenant_webhooks', // encrypted outbound signing secret
  'lead_webhooks', // encrypted inbound signing secret
  'channel_connections', // encrypted page / refresh tokens
  'facebook_oauth_sessions', // short-lived encrypted OAuth handoff
  'google_oauth_sessions', // short-lived encrypted OAuth handoff
  'idempotency_keys', // request-dedup bookkeeping
  'refresh_tokens', // auth session tokens
  'password_reset_tokens', // auth tokens
  'email_verification_tokens', // auth tokens
  'device_tokens', // live FCM push credentials (sendable) — never part of a data-subject export
  // Compliance meta-data, not the principal business data this export is for — and each can over-share:
  'dpdp_requests', // the DSR register carries OTHER principals' name/email/phone (cross-subject PII)
  'tenant_data_exports', // export job rows hold presigned download URLs to prior exports
  // The work queue behind the audit trail. Since D-344 its durable projection
  // (tenant_audit_log) is exported instead, so shipping both put the SAME events in the archive
  // twice under two filenames. The queue is the wrong one to keep: the schema designates it
  // drained/PURGED (migrate-automation-runs.sql:21), so once that purge exists an export built
  // on it would quietly lose history. Owner decision, 7-Sep-2026 (D-352).
  'domain_events',
]);

// Postgres identifier safety: information_schema only ever returns real anvatrix table names
// (all lowercase snake_case), but validate before interpolating — defense-in-depth, never trust.
const IDENT_RE = /^[a-z_][a-z0-9_]*$/;

// Column-level secrets that must NEVER appear in an export, even on an otherwise-exportable table
// (e.g. anvatrix.users carries useful employee profile data AND password_hash). This is
// defense-in-depth OVER the table denylist: a future credential column on an allowed table is
// dropped here instead of silently leaking. A table dumps with `SELECT *`, so we scrub per-row.
const SENSITIVE_COLUMNS = new Set(['password_hash', 'totp_secret', 'two_factor_secret', 'fcm_token']);
function isSensitiveColumn(name) {
  return (
    SENSITIVE_COLUMNS.has(name) ||
    /(^|_)(secret|password)(_|$)/.test(name) || // secret_*, *_secret, password_*, *_password
    /_enc$|_encrypted$/.test(name) // encrypted credential blobs (e.g. *_enc)
  );
}
/** Drop any credential/secret column from each row before it is written to the archive. */
function scrubSecrets(rows) {
  return rows.map((row) => {
    const clean = {};
    for (const k of Object.keys(row)) {
      if (isSensitiveColumn(k)) continue;
      clean[k] = row[k];
    }
    return clean;
  });
}

/**
 * Every anvatrix table carrying a tenant_id column, minus the denylist. Sorted, deduped.
 *
 * PARTITIONS ARE EXCLUDED (`c.relispartition = false`). information_schema.columns reports a
 * partitioned parent AND each of its partitions as separate table_names, and SELECTing from the
 * parent already returns every partition row - so without this filter a partitioned table is
 * written to the archive TWICE, once as `<table>.json` and again as `<table>_default.json` with
 * the identical rows. That was already happening to customer_communications (partitioned since
 * Day 71); tenant_audit_log (D-344) would have been the second. Verified against the live
 * catalogue: both parents report relkind 'p' with relispartition false, both _default children
 * report relkind 'r' with relispartition TRUE.
 *
 * The dynamic discovery this file is built on is preserved exactly: a genuinely new tenant-scoped
 * table is still picked up with no code change. A partition is not a new table - it is the same
 * table again.
 */
async function exportableTables(db) {
  const { rows } = await db.query(
    `SELECT co.table_name
       FROM information_schema.columns co
       JOIN pg_class c ON c.relname = co.table_name
       JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = co.table_schema
      WHERE co.table_schema = 'anvatrix'
        AND co.column_name = 'tenant_id'
        AND c.relispartition = false
      GROUP BY co.table_name ORDER BY co.table_name`
  );
  return rows
    .map((r) => r.table_name)
    .filter((t) => IDENT_RE.test(t) && !EXPORT_DENYLIST.has(t));
}

/**
 * Build the encrypted ZIP for one tenant. Returns:
 *   { buffer, tableCount, rowCount, anyCapped }
 * where `buffer` is the AES-GCM-encrypted archive (ASCII "iv:tag:ct" bytes) ready to PUT to R2.
 * Throws if DB_ENCRYPTION_KEY is not configured (the caller fails the job cleanly).
 * Runs on adminPool (cross-tenant job) — every query carries an explicit tenant_id.
 */
async function buildTenantExport(db, tenantId, { maxRows = 100000, maxBytes = Infinity } = {}) {
  if (!encryptConfigured()) throw new Error('encryption_not_configured');

  const tables = await exportableTables(db);
  const zip = new JSZip();
  const manifest = {
    tenant_id: tenantId,
    generated_at: new Date().toISOString(),
    note: 'Anvatrix data export (DPDP §11). One JSON file per table. Encrypted at rest.',
    tables: {},
  };
  let totalRows = 0;
  let anyCapped = false;

  // The tenant's own profile row (anvatrix.tenants is keyed by id, has no tenant_id column).
  const tenantRow = await db.query(`SELECT * FROM anvatrix.tenants WHERE id = $1`, [tenantId]);
  zip.file('tenant.json', JSON.stringify(scrubSecrets(tenantRow.rows), null, 2));
  manifest.tables.tenant = { rows: tenantRow.rows.length, capped: false };

  for (const table of tables) {
    // table is regex-validated above; tenant_id is parameterized. Fetch maxRows+1 to detect a cap.
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await db.query(
      `SELECT * FROM anvatrix.${table} WHERE tenant_id = $1 LIMIT ${maxRows + 1}`,
      [tenantId]
    );
    const capped = rows.length > maxRows;
    if (capped) anyCapped = true;
    const data = capped ? rows.slice(0, maxRows) : rows;
    zip.file(`${table}.json`, JSON.stringify(scrubSecrets(data), null, 2));
    manifest.tables[table] = { rows: data.length, capped };
    totalRows += data.length;
  }

  zip.file('manifest.json', JSON.stringify(manifest, null, 2));
  const zipBuffer = await zip.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' });

  // Guard against OOM: the base64 + encrypt step transiently allocates several multiples of the zip
  // size. Refuse an oversized archive cleanly (the sweeper fails the job with this reason) rather than
  // crashing the whole process and taking every other tenant's in-flight request down with it.
  if (zipBuffer.length > maxBytes) {
    const err = new Error('export_too_large');
    err.sizeBytes = zipBuffer.length;
    throw err;
  }

  // Encrypt the whole archive: base64 the bytes → AES-256-GCM packed "iv:tag:ct" (pure ASCII) →
  // store those ASCII bytes. Reverse: Buffer.from(decrypt(stored), 'base64').
  const encrypted = encrypt(zipBuffer.toString('base64'));
  return {
    buffer: Buffer.from(encrypted, 'utf8'),
    tableCount: tables.length + 1, // + the tenant profile
    rowCount: totalRows,
    anyCapped,
  };
}

module.exports = { buildTenantExport, exportableTables, EXPORT_DENYLIST, scrubSecrets, isSensitiveColumn };
