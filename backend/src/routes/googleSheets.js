'use strict';
// ============================================================================
// Google Sheets lead sync — tenant-facing Connect/bind/sync routes (Day 116). Admin-tier. Mounted at
// /v1/social/google. Two-stage flow (a DIFFERENT shape than Facebook's single Page-picker):
//   Stage A  authorize  → /oauth/start → Google → PUBLIC /oauth/callback → /oauth/complete
//   Stage B  bind+map    → /spreadsheet (tabs) + /headers (columns) → /binding (mapping + lawful-basis ack)
// Tokens are AES-256-GCM at rest on channel_connections; the GET never returns them. The PUBLIC
// callback is rate-limited + state-validated because it mints a long-lived refresh token. Reads use
// adminPool with an explicit tenant filter (channel_connections is also touched pre-auth by the sweeper).
// ============================================================================
const express = require('express');
const crypto = require('node:crypto');
const { z } = require('zod');
const rateLimit = require('express-rate-limit');
const { authRequired, requireRole } = require('../middleware/auth');
const { ipGate } = require('../middleware/ipGate');
const { isConfigured } = require('../services/encrypt');
const { config } = require('../config');
const logger = require('../logger');
const { adminPool } = require('../db');
const channelConnections = require('../services/channelConnections');
const oauthStore = require('../services/googleOAuthStore');
const googleAuth = require('../services/googleAuth');
const { isTokenError, isPermissionError } = require('../services/googleSheetsClient');
const sheetSync = require('../services/sheetSync');
// sync-now triggers the sweeper directly — it is the sole owner of the sheet-sync algorithm and there
// is no service layer to wrap it (no circular dependency: the sweeper requires services, not routes).
const sheetsSweeper = require('../jobs/googleSheetsSyncSweeper');

const router = express.Router();

const OAUTH_TTL_MS = 10 * 60 * 1000;
const OAUTH_RESULT_TTL_MS = 30 * 60 * 1000;
const APP_RETURN_PATH = '/app/social/google-sheets-connect';
const ADMIN = [authRequired, ipGate, requireRole('super_admin', 'admin')];

// Stable at runtime (config loads once). A DEDICATED env wins; otherwise derive from apiBaseUrl.
const REDIRECT_URI = (config.google && config.google.oauthRedirectUri)
  || `${config.apiBaseUrl}/v1/social/google/oauth/callback`;
// One shared Sheets client (native fetch under the hood; tests inject via createSheetsClient).
const sheetsClient = googleAuth.client();

let _bindingsReadyMemo = false;
async function bindingsReady() {
  if (_bindingsReadyMemo) return true;
  const { rows } = await adminPool.query("SELECT to_regclass('anvatrix.sheet_sync_bindings') AS t");
  if (rows[0].t) _bindingsReadyMemo = true;
  return !!rows[0].t;
}

// The D117 outbound column-exists guard is shared from the sweeper (single memo) so a pre-migration
// deploy never 42703-crashes the GET. Aliased for readability.
const outboundColsReady = () => sheetsSweeper.outboundColsReady();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// The multi-sheet card label "<File> — <Tab>" needs the spreadsheet's file title, stored by an
// ADDITIVE owner migration (migrate-google-sheets-multisheet.sql). Guard reads so a pre-migration
// deploy never 42703-crashes — until it runs, cards just show the tab title (graceful).
let _titleColReadyMemo = false;
async function titleColReady() {
  if (_titleColReadyMemo) return true;
  const { rows } = await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'sheet_sync_bindings' AND column_name = 'spreadsheet_title' LIMIT 1`,
  );
  if (rows.length) _titleColReadyMemo = true;
  return rows.length > 0;
}

// Map a Google failure to a clean HTTP response (token death flips the connection so the banner shows).
async function googleErr(req, res, next, e) {
  if (e && e.code === 'not_connected') return res.status(409).json({ error: 'not_connected' });
  if (isTokenError(e)) {
    await channelConnections.markGoogleStatus(req.auth.tenantId, 'token_expired').catch(() => {});
    return res.status(401).json({ error: 'token_expired' });
  }
  if (isPermissionError(e)) return res.status(403).json({ error: 'sheet_not_accessible' });
  if (e && /invalid_spreadsheet|tab_not_found/.test(e.message || '')) return res.status(400).json({ error: e.message });
  return next(e);
}

// Masked connection + binding state. Never returns tokens. Resilient before the migration runs.
async function shapeState(tenantId) {
  const migrated = await bindingsReady().catch(() => false);
  let conn = null;
  try { conn = await channelConnections.getGoogleConnection(tenantId); } catch (_) { /* pre-migration */ }
  // Multi-sheet (Day 116 v2): ALL of the tenant's bindings, oldest first. The oldest is the "default"
  // (cosmetic). `binding` (singular) is kept as a back-compat alias = bindings[0] so an older Flutter
  // build hitting this backend during a deploy gap still renders.
  let bindings = [];
  if (migrated) {
    const { rows } = await adminPool.query(
      `SELECT id, spreadsheet_id, spreadsheet_url, sheet_title, header_row, column_map, status,
              last_synced_at, last_error, last_rows_read, last_leads_added, last_rows_skipped, lawful_basis_ack_at
         FROM anvatrix.sheet_sync_bindings
        WHERE tenant_id = $1 ORDER BY created_at ASC`,
      [tenantId],
    );
    bindings = rows.map((b, i) => ({
      id: b.id,
      spreadsheet_id: b.spreadsheet_id,
      spreadsheet_url: b.spreadsheet_url,
      sheet_title: b.sheet_title,
      header_row: b.header_row,
      column_map: b.column_map,
      column_count: b.column_map && typeof b.column_map === 'object' ? Object.keys(b.column_map).length : 0,
      status: b.status,
      last_synced_at: b.last_synced_at,
      last_error: b.last_error,
      last_rows_read: b.last_rows_read,
      last_leads_added: b.last_leads_added,
      last_rows_skipped: b.last_rows_skipped,
      lawful_basis_ack_at: b.lawful_basis_ack_at,
      is_default: i === 0,
    }));
    if (bindings.length) {
      const ids = bindings.map((b) => b.id);
      // Spreadsheet file title — additive owner migration → one guarded batch select.
      if (await titleColReady()) {
        const tr = await adminPool.query(
          `SELECT id, spreadsheet_title FROM anvatrix.sheet_sync_bindings WHERE id = ANY($1::uuid[])`, [ids]);
        const tmap = new Map(tr.rows.map((r) => [r.id, r.spreadsheet_title]));
        for (const b of bindings) b.spreadsheet_title = tmap.get(b.id) || null;
      }
      // Outbound fields ship in a later additive migration → ONE guarded batch select (no N+1).
      if (await outboundColsReady()) {
        const ob = await adminPool.query(
          `SELECT id, outbound_enabled, outbound_include_owner, last_pushed_at, last_rows_pushed, last_rows_unmatched, last_push_error
             FROM anvatrix.sheet_sync_bindings WHERE id = ANY($1::uuid[])`, [ids]);
        const omap = new Map(ob.rows.map((r) => [r.id, r]));
        for (const b of bindings) {
          const o = omap.get(b.id);
          if (!o) continue;
          b.outbound_enabled = o.outbound_enabled === true;
          b.outbound_include_owner = o.outbound_include_owner === true;
          b.last_pushed_at = o.last_pushed_at;
          b.last_rows_pushed = o.last_rows_pushed;
          b.last_rows_unmatched = o.last_rows_unmatched;
          b.last_push_error = o.last_push_error;
        }
      }
    }
  }
  const g = config.google || {};
  const writeScope = g.oauthWriteScope || 'https://www.googleapis.com/auth/spreadsheets';
  const browseScope = g.oauthBrowseScope || 'https://www.googleapis.com/auth/drive.metadata.readonly';
  const scopes = Array.isArray(conn && conn.scopes) ? conn.scopes : [];
  const connected = !!(conn && conn.status === 'active' && conn.refreshToken);
  return {
    connected,
    status: conn ? conn.status : null,
    account_email: conn ? conn.accountEmail : null,
    google_configured: !!(g.oauthClientId && g.oauthClientSecret && REDIRECT_URI),
    not_migrated: !migrated,
    poll_interval_seconds: Math.floor(((config.googleSheets && config.googleSheets.pollEveryMs) || 5 * 60 * 1000) / 1000),
    // D117 outbound: has_write_scope = push-back can run; needs_write_scope = "connected but read-only"
    // (empty-safe — an empty scopes array does NOT nag for re-consent).
    has_write_scope: scopes.includes(writeScope),
    needs_write_scope: connected && scopes.length > 0 && !scopes.includes(writeScope),
    // Hybrid sheet-picker: has_browse_scope ⇒ "Browse my sheets" can list directly; otherwise the page
    // prompts a browse re-consent first.
    has_browse_scope: scopes.includes(browseScope),
    outbound_available: !!(config.googleSheets && config.googleSheets.outboundEnabled !== false),
    // Google Picker (the no-CASA "choose a sheet" UI): the web client opens it with the OAuth client id
    // (non-secret) + the Picker browser key. picker_available ⇒ both are configured server-side.
    google_client_id: g.oauthClientId || null,
    picker_api_key: g.pickerApiKey || null,
    picker_available: !!(g.oauthClientId && g.pickerApiKey),
    bindings,
    binding: bindings[0] || null, // back-compat alias (older Flutter build reads `binding`)
  };
}

// GET /v1/social/google — masked state.
router.get('/', ...ADMIN, async (req, res, next) => {
  try {
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

// POST /v1/social/google/oauth/start — build the Google auth URL (offline + forced consent).
router.post('/oauth/start', ...ADMIN, async (req, res, next) => {
  const g = config.google || {};
  if (!g.oauthClientId || !g.oauthClientSecret) return res.status(503).json({ error: 'google_not_configured' });
  if (!REDIRECT_URI) return res.status(503).json({ error: 'redirect_uri_not_configured' });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    if (!(await oauthStore.tableReady())) return res.status(503).json({ error: 'oauth_store_not_migrated' });
    await oauthStore.pruneExpired();
    const state = crypto.randomBytes(32).toString('base64url');
    await oauthStore.createStarted({
      id: state, tenantId: req.auth.tenantId, userId: req.auth.userId, expiresAt: new Date(Date.now() + OAUTH_TTL_MS),
    });
    const url = new URL('https://accounts.google.com/o/oauth2/v2/auth');
    url.searchParams.set('client_id', g.oauthClientId);
    url.searchParams.set('redirect_uri', REDIRECT_URI);
    url.searchParams.set('response_type', 'code');
    // Push-back re-consent (?write=1 / {write:true}) requests the WRITABLE spreadsheets scope; the
    // default connect stays read-only so inbound-only tenants never see the scary edit-consent screen.
    const wantWrite = req.body && (req.body.write === true || req.body.write === 'true' || req.body.write === 1);
    let scopeList = g.oauthScopes || [];
    if (wantWrite) {
      const writeScope = g.oauthWriteScope || 'https://www.googleapis.com/auth/spreadsheets';
      scopeList = [writeScope, ...scopeList.filter((s) => s !== 'https://www.googleapis.com/auth/spreadsheets.readonly' && s !== writeScope)];
    }
    // Optional "Browse my sheets" re-consent (?browse=1 / {browse:true}) adds the Drive metadata scope
    // so the account's spreadsheets can be listed; the default connect stays Drive-free.
    const wantBrowse = req.body && (req.body.browse === true || req.body.browse === 'true' || req.body.browse === 1);
    if (wantBrowse) {
      const browseScope = g.oauthBrowseScope || 'https://www.googleapis.com/auth/drive.metadata.readonly';
      if (!scopeList.includes(browseScope)) scopeList = [browseScope, ...scopeList];
    }
    url.searchParams.set('scope', scopeList.join(' '));
    url.searchParams.set('access_type', 'offline'); // ↓ both REQUIRED so a refresh_token is always returned,
    url.searchParams.set('prompt', 'consent');      //   even on reconnect (Google omits it otherwise).
    url.searchParams.set('include_granted_scopes', 'true');
    url.searchParams.set('state', state);
    return res.json({ auth_url: url.toString(), redirect_uri: REDIRECT_URI, expires_in: Math.floor(OAUTH_TTL_MS / 1000) });
  } catch (e) { return next(e); }
});

// GET /v1/social/google/oauth/callback — PUBLIC + rate-limited. Exchanges the code, REQUIRES a refresh
// token, stores it encrypted, then redirects the browser back to the CRM with ?gs_oauth=<state>.
const callbackLimiter = rateLimit({ windowMs: 60 * 1000, max: 30, standardHeaders: true, legacyHeaders: false });
router.get('/oauth/callback', callbackLimiter, async (req, res) => {
  const fail = (code, message) => {
    // The Flutter web app uses HASH routing (no usePathUrlStrategy), so the ROUTE + its query must live
    // in the URL fragment for GoRouter to land on the connect page (a path-style URL lands on '/'). The
    // page reads gs_oauth_* from the fragment. Main query stays empty → nothing lingers to replay on reload.
    const params = new URLSearchParams({ gs_oauth_error: code });
    if (message) params.set('gs_oauth_message', String(message).slice(0, 180));
    const base = String(config.appBaseUrl || '').replace(/\/+$/, '');
    res.redirect(302, `${base}/#${APP_RETURN_PATH}?${params.toString()}`);
  };
  let stateKey = '';
  try {
    await oauthStore.pruneExpired();
    if (req.query.error) return fail(String(req.query.error), req.query.error_description || 'Google did not authorize the connection.');
    stateKey = req.query.state ? String(req.query.state) : '';
    const code = req.query.code ? String(req.query.code) : '';
    const state = await oauthStore.getStarted(stateKey);
    if (!state) return fail('oauth_state_expired', 'The Google sign-in window expired. Start again from the CRM.');
    if (!code) return fail('missing_code', 'Google did not return an authorization code.');

    const client = googleAuth.client();
    const tok = await client.exchangeCode({ code, redirectUri: REDIRECT_URI });
    // HARD FAIL on a missing refresh token — never persist a refresh-less connection (it would die in 1h
    // with no way to recover). access_type=offline + prompt=consent should always return one.
    if (!tok.refreshToken) {
      await oauthStore.markError({ id: stateKey, error: 'no_refresh_token', expiresAt: new Date(Date.now() + OAUTH_RESULT_TTL_MS) }).catch(() => {});
      return fail('no_refresh_token', 'Google did not grant offline access. Remove Anvatrix under your Google Account → Security → Third-party access, then try again.');
    }
    let accountEmail = null;
    try { accountEmail = (await client.getUserInfo(tok.accessToken)).email; } catch (_) { /* label only */ }
    const tokenExpiresAt = tok.expiresIn ? new Date(Date.now() + tok.expiresIn * 1000) : null;
    await channelConnections.upsertGoogle(state.tenantId, {
      accessToken: tok.accessToken,
      refreshToken: tok.refreshToken,
      tokenExpiresAt,
      accountEmail,
      connectedBy: state.userId,
      scopes: (tok.scope || '').split(' ').filter(Boolean),
    });
    const ready = await oauthStore.markReady({ id: stateKey, accountEmail, expiresAt: new Date(Date.now() + OAUTH_RESULT_TTL_MS) });
    if (!ready) return fail('oauth_state_expired', 'The Google sign-in window expired. Start again from the CRM.');
    // Hash-routing return (see the fail() helper above): route + gs_oauth go in the URL fragment so
    // GoRouter lands back on the connect page in the SAME tab.
    const base = String(config.appBaseUrl || '').replace(/\/+$/, '');
    return res.redirect(302, `${base}/#${APP_RETURN_PATH}?gs_oauth=${encodeURIComponent(stateKey)}`);
  } catch (e) {
    logger.warn({ err: e.message }, '[gsheets] oauth callback failed');
    if (stateKey) {
      await oauthStore.markError({ id: stateKey, error: e.message, expiresAt: new Date(Date.now() + OAUTH_RESULT_TTL_MS) }).catch(() => {});
    }
    return fail('oauth_callback_failed', e.message || 'Could not finish Google sign-in.');
  }
});

const completeSchema = z.object({ result_id: z.string().trim().min(16).max(128) }).strict();
// POST /v1/social/google/oauth/complete — authenticated finalize; validates the result id belongs to
// this admin and surfaces a callback error if one was recorded.
router.post('/oauth/complete', ...ADMIN, async (req, res, next) => {
  const parsed = completeSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    await oauthStore.pruneExpired();
    const result = await oauthStore.getResult(parsed.data.result_id);
    if (!result) return res.status(410).json({ error: 'oauth_result_expired' });
    if (result.tenantId !== req.auth.tenantId || result.userId !== req.auth.userId) {
      return res.status(403).json({ error: 'oauth_result_forbidden' });
    }
    await oauthStore.deleteSession(parsed.data.result_id);
    if (result.status === 'error') return res.status(400).json({ error: result.lastError || 'oauth_failed' });
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

const urlQuerySchema = z.object({ url: z.string().trim().min(1).max(2000) }).strict();
// GET /v1/social/google/spreadsheet?url= — probe read: prove access + list the tabs for the picker.
router.get('/spreadsheet', ...ADMIN, async (req, res, next) => {
  const parsed = urlQuerySchema.safeParse(req.query || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const spreadsheetId = sheetSync.parseSpreadsheetId(parsed.data.url);
  if (!spreadsheetId) return res.status(400).json({ error: 'invalid_spreadsheet' });
  try {
    const { accessToken } = await googleAuth.freshAccessToken(req.auth.tenantId);
    const meta = await sheetsClient.getSpreadsheet(accessToken, spreadsheetId);
    const tabs = (meta.sheets || []).map((s) => {
      const p = s.properties || {};
      const grid = p.gridProperties || {};
      return { title: p.title, gid: p.sheetId, rows: grid.rowCount, cols: grid.columnCount };
    });
    return res.json({ spreadsheet_id: spreadsheetId, title: (meta.properties || {}).title || null, tabs });
  } catch (e) { return googleErr(req, res, next, e); }
});

const headersQuerySchema = z.object({
  url: z.string().trim().min(1).max(2000),
  tab: z.string().trim().min(1).max(200),
  header_row: z.coerce.number().int().min(1).max(50).optional(),
}).strict();
// GET /v1/social/google/headers?url=&tab=&header_row= — the header cells of the chosen tab, so the
// Flutter mapping UI (reused from the import wizard) can offer header→field dropdowns.
router.get('/headers', ...ADMIN, async (req, res, next) => {
  const parsed = headersQuerySchema.safeParse(req.query || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const spreadsheetId = sheetSync.parseSpreadsheetId(parsed.data.url);
  if (!spreadsheetId) return res.status(400).json({ error: 'invalid_spreadsheet' });
  const hr = parsed.data.header_row || 1;
  const range = `${sheetSync.a1Range(parsed.data.tab, hr).split('!')[0]}!A${hr}:ZZ${hr}`;
  try {
    const { accessToken } = await googleAuth.freshAccessToken(req.auth.tenantId);
    const vals = await sheetsClient.getValues(accessToken, spreadsheetId, range);
    const headers = (vals[0] || []).map((h) => String(h == null ? '' : h).trim()).filter(Boolean);
    return res.json({ headers });
  } catch (e) { return googleErr(req, res, next, e); }
});

const sheetsListQuerySchema = z.object({ q: z.string().trim().max(200).optional() }).strict();
// GET /v1/social/google/sheets?q= — the optional "Browse my sheets" picker. Lists the connected
// account's spreadsheets via Drive (needs the drive.metadata.readonly scope). A connection without that
// scope (pre-flight) or a runtime 403 returns 409 needs_browse_scope so the page prompts a browse reconnect.
router.get('/sheets', ...ADMIN, async (req, res, next) => {
  const parsed = sheetsListQuerySchema.safeParse(req.query || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  const browseScope = (config.google && config.google.oauthBrowseScope) || 'https://www.googleapis.com/auth/drive.metadata.readonly';
  try {
    const conn = await channelConnections.getGoogleConnection(req.auth.tenantId).catch(() => null);
    if (!conn || conn.status !== 'active' || !conn.refreshToken) return res.status(409).json({ error: 'not_connected' });
    // Pre-flight (empty-safe, mirrors the outbound write-scope gate): known scopes lacking Drive → ask
    // for a browse re-consent without burning a Drive call.
    const scopes = Array.isArray(conn.scopes) ? conn.scopes : [];
    if (scopes.length > 0 && !scopes.includes(browseScope)) return res.status(409).json({ error: 'needs_browse_scope' });
    const { accessToken } = await googleAuth.freshAccessToken(req.auth.tenantId);
    const files = await sheetsClient.listSpreadsheets(accessToken, { query: parsed.data.q || undefined, pageSize: 200 });
    const sheets = files
      .filter((f) => f && f.id)
      .map((f) => ({ id: f.id, name: f.name || 'Untitled sheet', url: `https://docs.google.com/spreadsheets/d/${f.id}/edit` }));
    return res.json({ sheets });
  } catch (e) {
    // On /sheets a 403 means the Drive scope wasn't granted (a file LIST has no per-sheet share check) →
    // prompt a browse reconnect rather than the generic sheet_not_accessible.
    if (isPermissionError(e)) return res.status(409).json({ error: 'needs_browse_scope' });
    return googleErr(req, res, next, e);
  }
});

const bindingSchema = z.object({
  spreadsheet_url: z.string().trim().min(1).max(2000),
  sheet_title: z.string().trim().min(1).max(200),
  header_row: z.coerce.number().int().min(1).max(50).optional(),
  column_map: z.record(z.string()).refine(
    // non-empty, bounded, AND no mapped header may collide with a CRM-managed reserved outbound column
    // (else inbound would read a column outbound writes → an echo loop).
    (m) => {
      const keys = Object.keys(m);
      return keys.length > 0 && keys.length <= 100 && keys.every((k) => !sheetSync.isReservedOutboundHeader(k));
    },
    'invalid_column_map',
  ),
  lawful_basis_ack: z.literal(true), // bulk-import posture: explicit lawful-basis acknowledgment
}).strict();
// POST /v1/social/google/binding — create/replace the tenant's sheet binding (probe-read validates
// access + the tab exists; requires a phone OR email mapping; records the lawful-basis ack).
router.post('/binding', ...ADMIN, async (req, res, next) => {
  const parsed = bindingSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const spreadsheetId = sheetSync.parseSpreadsheetId(d.spreadsheet_url);
  if (!spreadsheetId) return res.status(400).json({ error: 'invalid_spreadsheet' });
  const mappedFields = new Set(Object.values(d.column_map));
  if (!mappedFields.has('phone') && !mappedFields.has('email')) return res.status(400).json({ error: 'need_phone_or_email' });
  try {
    if (!(await bindingsReady())) return res.status(503).json({ error: 'not_migrated' });
    // Probe read — prove the connected account can open this sheet AND the tab exists.
    const { accessToken } = await googleAuth.freshAccessToken(req.auth.tenantId);
    const meta = await sheetsClient.getSpreadsheet(accessToken, spreadsheetId);
    const tab = (meta.sheets || []).find((s) => (s.properties || {}).title === d.sheet_title);
    if (!tab) return res.status(400).json({ error: 'tab_not_found' });
    const gid = (tab.properties || {}).sheetId != null ? (tab.properties || {}).sheetId : null;
    const headerRow = d.header_row || 1;
    const spreadsheetTitle = (meta.properties || {}).title || null; // the file name → card label
    const { rows } = await adminPool.query(
      `INSERT INTO anvatrix.sheet_sync_bindings
         (tenant_id, spreadsheet_id, spreadsheet_url, sheet_title, sheet_gid, header_row, column_map,
          lawful_basis_ack_by, lawful_basis_ack_at, status, next_poll_at, created_by, updated_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb, $8, now(), 'active', now(), $8, now())
       ON CONFLICT (tenant_id, spreadsheet_id, sheet_title) DO UPDATE SET
         spreadsheet_url     = EXCLUDED.spreadsheet_url,
         sheet_gid           = EXCLUDED.sheet_gid,
         header_row          = EXCLUDED.header_row,
         column_map          = EXCLUDED.column_map,
         lawful_basis_ack_by = EXCLUDED.lawful_basis_ack_by,
         lawful_basis_ack_at = now(),
         status              = 'active',
         last_error          = NULL,
         next_poll_at        = now(),
         updated_at          = now()
       RETURNING id`,
      [req.auth.tenantId, spreadsheetId, d.spreadsheet_url, d.sheet_title, gid, headerRow, JSON.stringify(d.column_map), req.auth.userId],
    );
    // Store the file title separately (additive column — guarded so a pre-migration deploy is fine).
    // Tenant-scoped (adminPool bypasses RLS) for defense-in-depth, like every other write here.
    if (spreadsheetTitle && (await titleColReady())) {
      await adminPool.query('UPDATE anvatrix.sheet_sync_bindings SET spreadsheet_title = $2 WHERE id = $1 AND tenant_id = $3',
        [rows[0].id, spreadsheetTitle, req.auth.tenantId]);
    }
    return res.json({ google: await shapeState(req.auth.tenantId), binding_id: rows[0].id });
  } catch (e) { return googleErr(req, res, next, e); }
});

const syncNowSchema = z.object({ binding_id: z.string().uuid().optional() }).strict();
// POST /v1/social/google/sync-now — force-process immediately. With { binding_id } syncs THAT one
// sheet (per-card "Sync now"); without it syncs ALL of the tenant's active sheets once each (the
// header "Sync now"). Paused sheets are skipped (claim filters status='active').
router.post('/sync-now', ...ADMIN, async (req, res, next) => {
  const parsed = syncNowSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await bindingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const bindingId = parsed.data.binding_id || null;
    if (bindingId) {
      const own = await adminPool.query('SELECT id FROM anvatrix.sheet_sync_bindings WHERE id = $1 AND tenant_id = $2', [bindingId, req.auth.tenantId]);
      if (!own.rows.length) return res.status(404).json({ error: 'binding_not_found' });
      await sheetsSweeper.processOne({ tenantId: req.auth.tenantId, force: true, bindingId });
    } else {
      // Sync each active binding exactly once (force-claim by id → no re-claim loop on a bumped next_poll_at).
      const active = await adminPool.query(
        "SELECT id FROM anvatrix.sheet_sync_bindings WHERE tenant_id = $1 AND status = 'active' ORDER BY created_at ASC LIMIT 50",
        [req.auth.tenantId],
      );
      for (const r of active.rows) {
        // eslint-disable-next-line no-await-in-loop
        await sheetsSweeper.processOne({ tenantId: req.auth.tenantId, force: true, bindingId: r.id });
      }
    }
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

// PATCH /v1/social/google/binding/:id/pause — pause/resume ONE sheet. Pausing hides it from the
// sweeper (claim filters status='active'); resuming clears the error + makes it due immediately.
const pauseSchema = z.object({ paused: z.boolean() }).strict();
router.patch('/binding/:id/pause', ...ADMIN, async (req, res, next) => {
  const parsed = pauseSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await bindingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const r = await adminPool.query(
      `UPDATE anvatrix.sheet_sync_bindings
          SET status       = CASE WHEN $3 THEN 'paused' ELSE 'active' END,
              next_poll_at = CASE WHEN NOT $3 THEN now() ELSE next_poll_at END,
              last_error   = CASE WHEN NOT $3 THEN NULL ELSE last_error END,
              updated_at   = now()
        WHERE id = $1 AND tenant_id = $2
        RETURNING id`,
      [req.params.id, req.auth.tenantId, parsed.data.paused],
    );
    if (!r.rows.length) return res.status(404).json({ error: 'binding_not_found' });
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

// DELETE /v1/social/google/binding/:id — remove ONE sheet (its sheet_sync_rows cascade). Leaves the
// Google account connected and any other sheets syncing. (DELETE / disconnects the whole account.)
router.delete('/binding/:id', ...ADMIN, async (req, res, next) => {
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await bindingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const r = await adminPool.query('DELETE FROM anvatrix.sheet_sync_bindings WHERE id = $1 AND tenant_id = $2 RETURNING id', [req.params.id, req.auth.tenantId]);
    if (!r.rows.length) return res.status(404).json({ error: 'binding_not_found' });
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

const outboundSchema = z.object({ enabled: z.boolean(), include_owner: z.boolean().optional() }).strict();
// Shared outbound toggle for ONE sheet. `bindingId` null = the tenant's oldest sheet (legacy no-id
// shim). Per-binding (Day 116 v2): the old tenant-wide UPDATE flipped EVERY sheet at once — a bug once
// a tenant has more than one. Returns { code, body } for the route to send.
async function applyOutbound({ tenantId, userId, bindingId, enabled, includeOwner }) {
  if (!(await bindingsReady()) || !(await outboundColsReady())) return { code: 503, body: { error: 'not_migrated' } };
  if (!(config.googleSheets && config.googleSheets.outboundEnabled !== false)) return { code: 503, body: { error: 'outbound_not_enabled' } };
  let targetId = bindingId;
  if (!targetId) {
    const oldest = await adminPool.query('SELECT id FROM anvatrix.sheet_sync_bindings WHERE tenant_id = $1 ORDER BY created_at ASC LIMIT 1', [tenantId]);
    if (!oldest.rows.length) return { code: 404, body: { error: 'no_binding' } };
    targetId = oldest.rows[0].id;
  }
  if (enabled) {
    // Never flip ON a connection that cannot write — pre-flight the write scope (empty-safe).
    const conn = await channelConnections.getGoogleConnection(tenantId).catch(() => null);
    const writeScope = (config.google && config.google.oauthWriteScope) || 'https://www.googleapis.com/auth/spreadsheets';
    const scopes = Array.isArray(conn && conn.scopes) ? conn.scopes : [];
    if (scopes.length > 0 && !scopes.includes(writeScope)) return { code: 409, body: { error: 'insufficient_scope' } };
  }
  const r = await adminPool.query(
    `UPDATE anvatrix.sheet_sync_bindings
        SET outbound_enabled       = $3,
            outbound_include_owner  = $4,
            outbound_enabled_at     = CASE WHEN $3 AND NOT outbound_enabled THEN now() ELSE outbound_enabled_at END,
            outbound_enabled_by     = CASE WHEN $3 AND NOT outbound_enabled THEN $5 ELSE outbound_enabled_by END,
            last_push_error         = NULL,
            updated_at              = now()
      WHERE id = $1 AND tenant_id = $2
      RETURNING id`,
    [targetId, tenantId, enabled, includeOwner === true, userId],
  );
  if (!r.rows.length) return { code: 404, body: { error: 'binding_not_found' } };
  return { code: 200, body: { google: await shapeState(tenantId) } };
}

// PATCH /v1/social/google/binding/:id/outbound — toggle the CRM→sheet status mirror (Day 117) for ONE
// sheet. Enabling requires the writable OAuth scope → 409 insufficient_scope (the page then prompts a
// write-scope reconnect). Stamps the enable audit; never flips ON a read-only connection.
router.patch('/binding/:id/outbound', ...ADMIN, async (req, res, next) => {
  const parsed = outboundSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!UUID_RE.test(req.params.id || '')) return res.status(400).json({ error: 'invalid_id' });
  try {
    const out = await applyOutbound({
      tenantId: req.auth.tenantId, userId: req.auth.userId, bindingId: req.params.id,
      enabled: parsed.data.enabled === true, includeOwner: parsed.data.include_owner === true,
    });
    return res.status(out.code).json(out.body);
  } catch (e) { return next(e); }
});

// PATCH /v1/social/google/binding/outbound — DEPRECATED no-id shim (older Flutter build). Targets the
// tenant's oldest sheet so a deploy gap never 404s.
router.patch('/binding/outbound', ...ADMIN, async (req, res, next) => {
  const parsed = outboundSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    const out = await applyOutbound({
      tenantId: req.auth.tenantId, userId: req.auth.userId, bindingId: null,
      enabled: parsed.data.enabled === true, includeOwner: parsed.data.include_owner === true,
    });
    return res.status(out.code).json(out.body);
  } catch (e) { return next(e); }
});

// DELETE /v1/social/google — disconnect: revoke the refresh token, drop the binding(s) + row map
// (sheet_sync_rows cascades), and remove the connection.
router.delete('/', ...ADMIN, async (req, res, next) => {
  try {
    const conn = await channelConnections.getGoogleConnection(req.auth.tenantId).catch(() => null);
    if (conn && conn.refreshToken) {
      try { await sheetsClient.revokeToken(conn.refreshToken); } catch (_) { /* best-effort */ }
    }
    if (await bindingsReady()) {
      await adminPool.query('DELETE FROM anvatrix.sheet_sync_bindings WHERE tenant_id = $1', [req.auth.tenantId]);
    }
    await channelConnections.disconnect(req.auth.tenantId, 'google');
    return res.json({ google: await shapeState(req.auth.tenantId) });
  } catch (e) { return next(e); }
});

module.exports = router;
module.exports.shapeState = shapeState; // exported for tests
