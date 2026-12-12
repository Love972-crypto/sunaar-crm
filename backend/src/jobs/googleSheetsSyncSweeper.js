'use strict';
// ============================================================================
// Google Sheets lead sync — polling sweeper (Day 116, INBOUND create-only). Google Sheets has NO
// row-change webhook, so this POLLS active sheet_sync_bindings (mirrors slaSweeper's read-and-act loop,
// NOT leadgenSweeper's queue drainer — it reads bindings directly, never ai_inbound_jobs). For each due
// binding it refreshes the per-tenant Google token, reads the bound sheet OUTSIDE any txn (Google p99
// is multi-second), maps each row, and ingests NEW rows as leads via services/leadIngest. EVERY query
// carries an explicit WHERE tenant_id / binding scoping (adminPool, no SET LOCAL).
//
// CREATE-ONLY (D116): a row is captured at most once. The stable row_key (identity hash) gates
// re-ingest — once sheet_sync_rows has (binding_id, row_key), the row is skipped forever. This
// sidesteps both the upsertCustomerByPhone last_engaged_at clobber and the conflict-resolution
// problem; changed-row updates + outbound push-back are D117.
//
// Storm avoidance: a connected sheet may already hold hundreds of rows. We cap NEW ingests per tick
// (maxRowsPerTick) so a big sheet drains across ticks (the seen-key set IS the cursor — no unstable
// row-index cursor), and we do NOT fire a per-lead push (only a single realtime refresh) so a first
// sync can't blow up the agent's notifications.
// ============================================================================
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const realtime = require('../services/realtime');
const channelConnections = require('../services/channelConnections');
const { normalizePhone, normalizeEmail } = require('../services/normalize');
const { ingestLead } = require('../services/leadIngest');
const { parseDate, ENUM_FIELDS } = require('../services/importApply'); // reuse the CSV import's date/enum logic
const sheetSync = require('../services/sheetSync');
const { isTokenError, isPermissionError, isQuotaError } = require('../services/googleSheetsClient');
const googleAuth = require('../services/googleAuth');

let timer = null;
let running = false;
let active = null;

function cfg() {
  return config.googleSheets || {};
}

// Build an A1 cell range like 'Leads'!E2 (sheet title single-quote-escaped).
function a1Cell(sheetTitle, colIndex, rowNumber) {
  const safe = String(sheetTitle == null ? '' : sheetTitle).replace(/'/g, "''");
  return `'${safe}'!${sheetSync.columnLetter(colIndex)}${rowNumber}`;
}

// The D117 outbound columns ship as an OWNER-run additive migration (afterRls). Guard reads so a
// pre-migration deploy never 42703-crashes — outbound just stays dark until the migration runs.
let _outboundColsReadyMemo = false;
async function outboundColsReady() {
  if (_outboundColsReadyMemo) return true;
  const { rows } = await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'sheet_sync_bindings' AND column_name = 'outbound_enabled' LIMIT 1`,
  );
  if (rows.length) _outboundColsReadyMemo = true;
  return rows.length > 0;
}

// Claim ONE active binding that is due to poll, in a short txn. Bump next_poll_at immediately so a
// crash mid-read doesn't re-poll instantly and concurrent ticks skip it. `force` ignores the schedule
// (sync-now). `bindingId` pins the claim to one specific sheet (per-card "Sync now"). A paused binding
// is never claimed (status = 'active' filter). Returns { binding, firstSync } or null.
async function claimBinding(tenantId, force, bindingId = null) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const params = [];
    let tClause = '';
    if (tenantId) { params.push(tenantId); tClause = ` AND tenant_id = $${params.length}`; }
    let idClause = '';
    if (bindingId) { params.push(bindingId); idClause = ` AND id = $${params.length}`; }
    const dueClause = force ? '' : ' AND next_poll_at <= now()';
    const { rows } = await client.query(
      `SELECT id, tenant_id, spreadsheet_id, sheet_title, header_row, column_map, last_synced_at
         FROM anvatrix.sheet_sync_bindings
        WHERE status = 'active'${dueClause}${tClause}${idClause}
        ORDER BY next_poll_at ASC
        LIMIT 1
        FOR UPDATE SKIP LOCKED`,
      params,
    );
    if (rows.length === 0) { await client.query('ROLLBACK'); return null; }
    const binding = rows[0];
    await client.query(
      `UPDATE anvatrix.sheet_sync_bindings
          SET next_poll_at = now() + ($2::int * interval '1 millisecond'), updated_at = now()
        WHERE id = $1`,
      [binding.id, cfg().pollEveryMs || 5 * 60 * 1000],
    );
    await client.query('COMMIT');
    return { binding, firstSync: binding.last_synced_at == null };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[gsheets] claim failed');
    return null;
  } finally {
    client.release();
  }
}

// Persist the per-tick result on the binding (stats + status + last_error).
async function finishBinding(bindingId, { status = 'active', lastError = null, rowsRead = 0, leadsAdded = 0, rowsSkipped = 0 }) {
  await adminPool.query(
    `UPDATE anvatrix.sheet_sync_bindings
        SET status = $2, last_error = $3, last_synced_at = now(),
            last_rows_read = $4, last_leads_added = $5, last_rows_skipped = $6, updated_at = now()
      WHERE id = $1`,
    [bindingId, status, lastError, rowsRead, leadsAdded, rowsSkipped],
  );
}

// Token death (dead refresh token, or a 401 / 403-UNAUTHENTICATED on read) → flag the connection so
// the Connect-page banner shows it, and stop hammering Google for this binding.
async function handleTokenDeath(tenantId, bindingId) {
  await channelConnections.markGoogleStatus(tenantId, 'token_expired');
  await finishBinding(bindingId, { status: 'error', lastError: 'token_expired' });
  logger.warn({ tenantId, bindingId }, '[gsheets] google token expired/revoked');
}

// Process one due binding end-to-end. Returns 'handled' | 'empty' | 'error'. opts.sheetsClient injects
// a fake Google client in tests; opts.tenantId scopes to one tenant; opts.force ignores the schedule.
async function processOne(opts = {}) {
  const sheetsClient = opts.sheetsClient || googleAuth.client();
  const claimed = await claimBinding(opts.tenantId, opts.force, opts.bindingId);
  if (!claimed) return 'empty';
  const { binding } = claimed;
  const tenantId = binding.tenant_id;
  const headerRow = Math.max(1, Number(binding.header_row) || 1);

  try {
    // 1. Fresh access token (refresh-before-use; the shared googleAuth broker). conn carries the
    // granted OAuth scopes — used by the outbound pass to pre-flight the write scope.
    let accessToken;
    let conn;
    try {
      ({ accessToken, conn } = await googleAuth.freshAccessToken(tenantId, sheetsClient));
    } catch (e) {
      if (e.code === 'not_connected') {
        await finishBinding(binding.id, { status: 'error', lastError: 'not_connected' });
        return 'handled';
      }
      if (isTokenError(e)) { await handleTokenDeath(tenantId, binding.id); return 'handled'; }
      await finishBinding(binding.id, { status: 'active', lastError: `refresh_failed: ${e.message}` });
      return 'error';
    }

    // 2. Read the bound sheet — OUTSIDE any DB txn. Read headerRow + maxRows rows so that, after the
    // header rows are dropped, up to maxRows DATA rows remain (the cap is on data, not raw rows).
    const maxRows = cfg().maxRows || 5000;
    let rows;
    try {
      rows = await sheetsClient.getValues(accessToken, binding.spreadsheet_id, sheetSync.a1Range(binding.sheet_title, maxRows + headerRow));
    } catch (e) {
      if (isTokenError(e)) { await handleTokenDeath(tenantId, binding.id); return 'handled'; }
      if (isPermissionError(e)) {
        await finishBinding(binding.id, { status: 'error', lastError: 'sheet_not_accessible' });
        logger.warn({ tenantId, bindingId: binding.id }, '[gsheets] sheet not accessible');
        return 'handled';
      }
      await finishBinding(binding.id, { status: 'active', lastError: `read_failed: ${e.message}` });
      return 'error';
    }

    // 3. Header + data rows.
    const headers = Array.isArray(rows[headerRow - 1]) ? rows[headerRow - 1] : [];
    const dataRows = rows.slice(headerRow);
    const fieldIndex = sheetSync.buildFieldIndex(headers, binding.column_map);

    // 4. Map every row → identity; compute candidate keys; load the already-captured set in ONE query.
    const candidates = []; // { rowKey, contentHash, ingest }
    let noContact = 0;
    for (const row of dataRows) {
      const m = sheetSync.mapRow(row, fieldIndex);
      const phone = m.phoneRaw ? normalizePhone(m.phoneRaw) : null;
      const emailNormalized = m.emailRaw ? normalizeEmail(m.emailRaw) : null;
      const phoneE164 = phone ? phone.e164 : null;
      if (!phoneE164 && !emailNormalized) { noContact += 1; continue; } // unreachable row — skip, don't record
      const rowKey = sheetSync.computeRowKey(binding.spreadsheet_id, binding.sheet_title, phoneE164, emailNormalized);
      // Parse the richer mapped fields exactly like the CSV/Excel import: day-first (DD/MM) dates for
      // India, enum-guarded stage/temperature, tags split on , ; |. An unparseable date / unknown enum
      // value → null (never errors the row).
      const dob = m.dobRaw ? parseDate(m.dobRaw, 'DMY') : null;
      const doa = m.doaRaw ? parseDate(m.doaRaw, 'DMY') : null;
      const lifecycleStage = m.lifecycleStage && ENUM_FIELDS.lifecycle_stage.has(m.lifecycleStage.toLowerCase())
        ? m.lifecycleStage.toLowerCase() : null;
      const temperature = m.temperature && ENUM_FIELDS.temperature.has(m.temperature.toLowerCase())
        ? m.temperature.toLowerCase() : null;
      const tags = m.tagsRaw ? m.tagsRaw.split(/[,;|]/).map((t) => t.trim()).filter(Boolean) : null;
      const contentHash = sheetSync.computeContentHash({
        name: m.name, phoneE164, emailNormalized, city: m.city,
        state: m.state, pincode: m.pincode, country: m.country, notes: m.notes,
        dob, doa, gender: m.gender, lifecycleStage, temperature, tags, customFields: m.customFields,
      });
      candidates.push({
        rowKey,
        contentHash,
        ingest: {
          name: m.name || emailNormalized || phoneE164 || 'Sheet lead',
          phoneE164,
          phoneType: phone ? phone.type : null,
          email: m.emailRaw || null,
          emailNormalized,
          city: m.city || null,
          state: m.state || null,
          pincode: m.pincode || null,
          country: m.country || null,
          notes: m.notes || null,
          dob,
          doa,
          gender: m.gender || null,
          lifecycleStage,
          temperature,
          tags: tags && tags.length ? tags : null,
          customFields: m.customFields,
        },
      });
    }

    let leadsAdded = 0;
    let skipped = noContact;
    if (candidates.length) {
      const keys = candidates.map((c) => c.rowKey);
      const seen = await adminPool.query(
        `SELECT row_key FROM anvatrix.sheet_sync_rows WHERE binding_id = $1 AND row_key = ANY($2::text[])`,
        [binding.id, keys],
      );
      const seenSet = new Set(seen.rows.map((r) => r.row_key));
      const fresh = candidates.filter((c) => !seenSet.has(c.rowKey)).slice(0, cfg().maxRowsPerTick || 200);

      // 5. Ingest each NEW row in its own short txn. A row that produced a customer counts as added;
      // everything else (suppressed / errored / at-cap) counts as skipped for the per-sync stats.
      for (const cand of fresh) {
        // eslint-disable-next-line no-await-in-loop
        const outcome = await ingestRow(tenantId, binding, cand);
        if (outcome.customerId) leadsAdded += 1;
        else skipped += 1;
      }
    }

    await finishBinding(binding.id, {
      status: 'active', lastError: null, rowsRead: dataRows.length, leadsAdded, rowsSkipped: skipped,
    });

    // 6. Post-commit: ONE realtime refresh so the Lead inbox updates. NO per-lead push — a first sync
    // of a large sheet must not storm the agent's notifications (the leads are visible in the inbox
    // with a Sheets source chip).
    if (leadsAdded > 0) {
      try { realtime.emit(tenantId, 'customers'); } catch (_) { /* soft */ }
    }

    // 7. OUTBOUND pass (D117) — mirror CRM status into the sheet's reserved columns, reusing THIS
    // tick's binding claim + sheet read (no second read, no second claim, one token refresh). Soft:
    // a failure sets binding.last_push_error but never the inbound status/stats.
    if (cfg().outboundEnabled !== false) {
      await pushOutbound({ binding, tenantId, sheetsClient, accessToken, conn, rows, headers, headerRow })
        .catch((e) => logger.warn({ err: e.message, bindingId: binding.id }, '[gsheets] outbound pass failed (soft)'));
    }
    return 'handled';
  } catch (e) {
    await finishBinding(binding.id, { status: 'active', lastError: `sync_failed: ${e.message}` }).catch(() => {});
    logger.error({ err: e.message, bindingId: binding.id }, '[gsheets] processOne failed');
    return 'error';
  }
}

// Ingest ONE new row in its own txn, then record it in sheet_sync_rows. Returns { customerId,
// inserted, agentId } (customerId null when nothing was created). at_cap is NOT recorded (so it is
// retried once the plan frees up); a per-row ERROR is recorded as 'error' so a permanently-bad row is
// not re-attempted on every tick. A per-row failure never aborts the whole tick.
async function ingestRow(tenantId, binding, cand) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const res = await ingestLead(client, {
      tenantId,
      submissionId: cand.rowKey, // STABLE identity → the durable idempotency key probed by leadIngest
      source: 'google_sheets',
      consentSource: 'google_sheets',
      consentGranted: false, // bulk-import posture: a sheet carries no explicit consent signal
      formId: binding.id,
      formKey: binding.sheet_title,
      name: cand.ingest.name,
      phoneE164: cand.ingest.phoneE164,
      phoneType: cand.ingest.phoneType,
      email: cand.ingest.email,
      emailNormalized: cand.ingest.emailNormalized,
      city: cand.ingest.city,
      state: cand.ingest.state,
      pincode: cand.ingest.pincode,
      country: cand.ingest.country,
      notes: cand.ingest.notes,
      dob: cand.ingest.dob,
      doa: cand.ingest.doa,
      gender: cand.ingest.gender,
      lifecycleStage: cand.ingest.lifecycleStage,
      temperature: cand.ingest.temperature,
      tags: cand.ingest.tags,
      customFields: cand.ingest.customFields,
      metadata: { spreadsheet_id: binding.spreadsheet_id, sheet_title: binding.sheet_title, row_key: cand.rowKey },
    });

    // at_cap → do NOT record the row, so it is retried once the plan has capacity again.
    if (res.atCap) { await client.query('ROLLBACK'); return { customerId: null, inserted: false }; }

    const outcome = res.suppressed ? 'suppressed' : (res.inserted ? 'created' : 'merged');
    await client.query(
      `INSERT INTO anvatrix.sheet_sync_rows
         (tenant_id, binding_id, row_key, customer_id, last_inbound_hash, outcome)
       VALUES ($1, $2, $3, $4, $5, $6)
       ON CONFLICT (binding_id, row_key) DO NOTHING`,
      [tenantId, binding.id, cand.rowKey, res.customerId || null, cand.contentHash, outcome],
    );
    await client.query('COMMIT');
    return { customerId: res.customerId || null, inserted: !!res.inserted, agentId: res.agentId || null };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.warn({ err: e.message, code: e && e.code, bindingId: binding.id }, '[gsheets] row ingest failed');
    // TRANSIENT failures — a connection killed by Neon (idle-in-transaction 25P03, a cold-start blip),
    // a deadlock, or too-many-connections — must NOT tombstone the row: leave it UNRECORDED so the next
    // tick RETRIES it. Otherwise a one-off DB hiccup strands the lead as 'error' forever (the bug that
    // made a synced sheet show zero leads). Only PERMANENT failures (bad data, a real constraint
    // violation) get the 'error' marker that stops re-attempts.
    const TRANSIENT = new Set(['25P03', '57P01', '57P02', '57P03', '08000', '08001', '08003', '08006', '53300', '40001', '40P01']);
    const transient = (e && TRANSIENT.has(e.code))
      || /terminating connection|connection terminated|ECONNRESET|server closed|timeout/i.test((e && e.message) || '');
    if (!transient) {
      // Store the ACTUAL pg error code + message in `outcome` (not a bare 'error') so the failure is
      // self-diagnosing from sheet_sync_rows alone — no log-grep needed. e.g. 'error:23514 new row …'.
      const detail = `error:${(e && e.code) || '?'} ${((e && e.message) || '').slice(0, 180)}`.trim();
      await adminPool.query(
        `INSERT INTO anvatrix.sheet_sync_rows (tenant_id, binding_id, row_key, customer_id, last_inbound_hash, outcome)
         VALUES ($1, $2, $3, NULL, $4, $5) ON CONFLICT (binding_id, row_key) DO NOTHING`,
        [tenantId, binding.id, cand.rowKey, cand.contentHash, detail],
      ).catch(() => {});
    }
    return { customerId: null, inserted: false };
  } finally {
    client.release();
  }
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    const batch = cfg().batchLimit || 5;
    for (let i = 0; i < batch; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const outcome = await processOne(opts);
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
    }
  } finally {
    running = false;
  }
  return processed;
}

function start() {
  if (timer || cfg().sweeperEnabled === false) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[gsheets] tick crash'));
    active.finally(() => { active = null; });
  }, cfg().sweepIntervalMs || 60 * 1000);
  timer.unref();
  logger.info({ everyMs: cfg().sweepIntervalMs || 60 * 1000 }, '[gsheets] sweeper started');
}

// ── OUTBOUND pass (Day 117) — mirror CRM status into the sheet's reserved columns ──────────────────
// Runs in the SAME tick as inbound, reusing the SAME binding claim + the SAME `rows` read. One-way:
// CRM owns the reserved columns; a manual edit there is overwritten next push. Writes ONLY when the
// echo hash (stage + owner) differs from last_outbound_hash. Never touches binding.status (so a
// read-only tenant's inbound stays healthy) — surfaces problems via binding.last_push_error.
async function pushOutbound({ binding, tenantId, sheetsClient, accessToken, conn, rows, headers, headerRow }) {
  if (!(await outboundColsReady())) return; // migration not run → outbound dark

  const cfgRow = (await adminPool.query(
    `SELECT outbound_enabled, outbound_include_owner, outbound_headers_written FROM anvatrix.sheet_sync_bindings WHERE id = $1`,
    [binding.id],
  )).rows[0];
  if (!cfgRow || !cfgRow.outbound_enabled) return;
  const includeOwner = !!cfgRow.outbound_include_owner;

  // Write-scope PRE-FLIGHT (the load-bearing guard, NOT 403-body disambiguation). Empty-safe: an empty
  // scopes array does not force re-consent — let one attempt happen and classify reactively below.
  const writeScope = (config.google && config.google.oauthWriteScope) || 'https://www.googleapis.com/auth/spreadsheets';
  const scopes = Array.isArray(conn && conn.scopes) ? conn.scopes : [];
  if (scopes.length > 0 && !scopes.includes(writeScope)) {
    await adminPool.query(
      `UPDATE anvatrix.sheet_sync_bindings SET last_push_error = 'insufficient_scope', updated_at = now() WHERE id = $1`,
      [binding.id],
    );
    return; // do NOT touch binding.status — inbound stays healthy
  }

  const R = sheetSync.RESERVED_OUTBOUND_HEADERS;
  const headerLc = (headers || []).map((h) => String(h == null ? '' : h).trim().toLowerCase());
  // Next free column = the widest read row (so we append AFTER any data that extends past the header row).
  let nextCol = (rows || []).reduce((w, r) => Math.max(w, Array.isArray(r) ? r.length : 0), headers ? headers.length : 0);
  const colOf = {};
  const toAppend = [];
  // Stage + Updated are always managed; append any that are missing.
  for (const h of [R.stage, R.updated]) {
    const idx = headerLc.indexOf(h.toLowerCase());
    if (idx >= 0) { colOf[h] = idx; } else { colOf[h] = nextCol; toAppend.push({ col: nextCol, header: h }); nextCol += 1; }
  }
  // Owner: append it only when opted in; otherwise just LOCATE an existing one so we can CLEAR the
  // stale names left behind when the admin turns the owner option off.
  const ownerIdx = headerLc.indexOf(R.owner.toLowerCase());
  if (includeOwner) {
    if (ownerIdx >= 0) { colOf[R.owner] = ownerIdx; } else { colOf[R.owner] = nextCol; toAppend.push({ col: nextCol, header: R.owner }); nextCol += 1; }
  } else if (ownerIdx >= 0) {
    colOf[R.owner] = ownerIdx;
  }

  try {
    // First run: label the reserved columns (idempotent — only the absent ones).
    if (toAppend.length) {
      await sheetsClient.batchUpdateValues(accessToken, binding.spreadsheet_id,
        toAppend.map((a) => ({ range: a1Cell(binding.sheet_title, a.col, headerRow), values: [[a.header]] })));
    }
    // Record the resolved column map ONCE — on an append, or the first tick where the headers already
    // existed (so the stored outbound_column_map reflects reality instead of staying '{}').
    if (toAppend.length || !cfgRow.outbound_headers_written) {
      await adminPool.query(
        `UPDATE anvatrix.sheet_sync_bindings SET outbound_headers_written = TRUE, outbound_column_map = $2::jsonb, updated_at = now() WHERE id = $1`,
        [binding.id, JSON.stringify(colOf)],
      );
    }

    // row_key → 1-based sheet row, from the SHARED read (EXACT inbound identity path; first-occurrence-wins).
    const fieldIndex = sheetSync.buildFieldIndex(headers, binding.column_map);
    const dataRows = rows.slice(headerRow);
    const rowOf = new Map();
    for (let i = 0; i < dataRows.length; i += 1) {
      const m = sheetSync.mapRow(dataRows[i], fieldIndex);
      const phone = m.phoneRaw ? normalizePhone(m.phoneRaw) : null;
      const emailNormalized = m.emailRaw ? normalizeEmail(m.emailRaw) : null;
      const phoneE164 = phone ? phone.e164 : null;
      if (!phoneE164 && !emailNormalized) continue;
      const key = sheetSync.computeRowKey(binding.spreadsheet_id, binding.sheet_title, phoneE164, emailNormalized);
      if (!rowOf.has(key)) rowOf.set(key, headerRow + i + 1);
    }

    // Eligible = sheet-sourced leads (a created customer), not soft-deleted.
    const eligible = (await adminPool.query(
      `SELECT ssr.row_key, ssr.last_outbound_hash, c.lifecycle_stage, u.name AS owner_name
         FROM anvatrix.sheet_sync_rows ssr
         JOIN anvatrix.customers c ON c.id = ssr.customer_id AND c.tenant_id = ssr.tenant_id
         LEFT JOIN anvatrix.users u ON u.id = c.assigned_agent_id
        WHERE ssr.binding_id = $1 AND ssr.tenant_id = $2 AND ssr.customer_id IS NOT NULL AND c.deleted_at IS NULL`,
      [binding.id, tenantId],
    )).rows;

    const cap = cfg().maxPushRowsPerTick || 200;
    const nowStr = new Date().toISOString().slice(0, 10); // YYYY-MM-DD (we write only on a real change)
    const updates = [];
    const stamp = []; // [{ rowKey, hash }]
    let unmatched = 0;
    for (const row of eligible) {
      if (stamp.length >= cap) break;
      const rowNum = rowOf.get(row.row_key);
      if (!rowNum) { unmatched += 1; continue; } // row deleted / identity-edited in the sheet — skip, count it
      const ownerName = includeOwner ? (row.owner_name || '') : '';
      const hash = sheetSync.computeOutboundHash({ lifecycleStage: row.lifecycle_stage, ownerName });
      if (hash === row.last_outbound_hash) continue; // sheet already reflects current CRM state
      updates.push({ range: a1Cell(binding.sheet_title, colOf[R.stage], rowNum), values: [[sheetSync.stageLabel(row.lifecycle_stage)]] });
      updates.push({ range: a1Cell(binding.sheet_title, colOf[R.updated], rowNum), values: [[nowStr]] });
      if (includeOwner) {
        updates.push({ range: a1Cell(binding.sheet_title, colOf[R.owner], rowNum), values: [[ownerName]] });
      } else if (colOf[R.owner] !== undefined) {
        // Owner opt-out: clear the stale name we previously wrote (the column only exists if we made it).
        updates.push({ range: a1Cell(binding.sheet_title, colOf[R.owner], rowNum), values: [['']] });
      }
      stamp.push({ rowKey: row.row_key, hash });
    }

    if (updates.length) {
      await sheetsClient.batchUpdateValues(accessToken, binding.spreadsheet_id, updates);
      for (const s of stamp) {
        // eslint-disable-next-line no-await-in-loop
        await adminPool.query(
          `UPDATE anvatrix.sheet_sync_rows SET last_outbound_hash = $3, last_pushed_at = now(), updated_at = now()
            WHERE binding_id = $1 AND row_key = $2`,
          [binding.id, s.rowKey, s.hash],
        );
      }
    }
    await adminPool.query(
      `UPDATE anvatrix.sheet_sync_bindings
          SET last_pushed_at = now(), last_rows_pushed = $2, last_rows_unmatched = $3, last_push_error = NULL, updated_at = now()
        WHERE id = $1`,
      [binding.id, stamp.length, unmatched],
    );
  } catch (e) {
    // Token death here (token died between read and write) flips the CONNECTION, but NOT the inbound
    // binding status/stats (those were already committed this tick).
    if (isTokenError(e)) {
      await channelConnections.markGoogleStatus(tenantId, 'token_expired').catch(() => {});
      await adminPool.query(`UPDATE anvatrix.sheet_sync_bindings SET last_push_error = 'token_expired', updated_at = now() WHERE id = $1`, [binding.id]).catch(() => {});
      return;
    }
    const code = isQuotaError(e) ? 'quota_exceeded' : (isPermissionError(e) ? 'sheet_not_writable' : `push_failed: ${String(e.message).slice(0, 200)}`);
    await adminPool.query(`UPDATE anvatrix.sheet_sync_bindings SET last_push_error = $2, updated_at = now() WHERE id = $1`, [binding.id, code]).catch(() => {});
  }
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* logged in interval .catch */ } }
  running = false;
}

module.exports = { tick, processOne, claimBinding, ingestRow, pushOutbound, outboundColsReady, start, stop };
