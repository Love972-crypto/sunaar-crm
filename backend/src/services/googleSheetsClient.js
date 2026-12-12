'use strict';
// ============================================================================
// Minimal Google OAuth2 + Sheets v4 REST client (Day 116 · Google Sheets lead sync).
//
// Mirrors services/metaGraph.js (native fetch + AbortController timeout + a typed error class +
// a token-death classifier) — NO SDK. We deliberately do NOT add `googleapis` (70MB+) or rely on
// `google-auth-library` (transitive-only via firebase-admin, fragile to require directly). OAuth =
// one POST to oauth2.googleapis.com/token; reads = GET sheets.googleapis.com/v4/.../values. Tokens
// are sent as a Bearer header, NEVER a URL query param (so they can't leak into logs).
//
// FACTORY (createSheetsClient): the transport (`fetchImpl`) and the OAuth creds are injectable so the
// sweeper/route tests run with a fake fetch and NO live Google — the seam metaGraph never had.
//
// 401-vs-403 classification (load-bearing): Google returns 403 for BOTH a dead token AND a sheet the
// account can't read. Token death = 401, OR 403 with error.status === 'UNAUTHENTICATED', OR an OAuth
// `invalid_grant` (dead refresh token). A 403 PERMISSION_DENIED is NOT token death — it's
// "sheet_not_accessible" and must NOT flip the connection to token_expired.
// ============================================================================
const { config } = require('../config');

const OAUTH_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const OAUTH_REVOKE_URL = 'https://oauth2.googleapis.com/revoke';
const USERINFO_URL = 'https://www.googleapis.com/oauth2/v3/userinfo';
const SHEETS_BASE = 'https://sheets.googleapis.com/v4/spreadsheets';
const DRIVE_FILES_URL = 'https://www.googleapis.com/drive/v3/files';

class SheetsError extends Error {
  constructor(message, { status = null, googleStatus = null, reason = null } = {}) {
    super(message);
    this.name = 'SheetsError';
    this.status = status; // HTTP status
    this.googleStatus = googleStatus; // body.error.status: 'UNAUTHENTICATED' | 'PERMISSION_DENIED' | ...
    this.reason = reason; // body.error.errors[0].reason, or the OAuth `error` string (e.g. 'invalid_grant')
  }
}

// Dead access/refresh token → the sweeper flips channel_connections.status='token_expired' and stops.
function isTokenError(err) {
  if (!(err instanceof SheetsError)) return false;
  if (err.status === 401) return true;
  if (err.status === 403 && err.googleStatus === 'UNAUTHENTICATED') return true;
  return err.reason === 'invalid_grant';
}

// Account can't read the sheet (not shared / wrong id) → binding.status='error', last_error=
// 'sheet_not_accessible'. NOT token death (do not reconnect — the token is fine).
function isPermissionError(err) {
  return err instanceof SheetsError && err.status === 403 && err.googleStatus !== 'UNAUTHENTICATED';
}

// Sheets API per-project quota exceeded (HTTP 429 / RESOURCE_EXHAUSTED) → back off, do NOT stamp rows.
function isQuotaError(err) {
  return err instanceof SheetsError && (err.status === 429 || err.googleStatus === 'RESOURCE_EXHAUSTED');
}

function createSheetsClient({ fetchImpl, timeoutMs, clientId, clientSecret, redirectUri } = {}) {
  const g = config.google || {};
  const cid = clientId || g.oauthClientId;
  const csecret = clientSecret || g.oauthClientSecret;
  const redir = redirectUri || g.oauthRedirectUri;
  const tmo = timeoutMs || g.sheetsTimeoutMs || 8000;

  function requireOauthConfig() {
    if (!cid || !csecret) throw new SheetsError('google oauth is not configured (GOOGLE_OAUTH_CLIENT_ID/SECRET)');
  }

  async function doFetch(url, opts = {}) {
    const f = fetchImpl || globalThis.fetch;
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), tmo);
    try {
      const res = await f(String(url), { ...opts, signal: ctrl.signal });
      const body = await res.json().catch(() => ({}));
      return { res, body };
    } catch (e) {
      if (e instanceof SheetsError) throw e;
      throw new SheetsError(`google fetch failed: ${e.message}`, {});
    } finally {
      clearTimeout(timer);
    }
  }

  // Throw a typed SheetsError from either error shape:
  //   Sheets/Drive: { error: { code, message, status, errors:[{reason}] } }
  //   OAuth token:  { error: 'invalid_grant', error_description: '...' }
  function throwGoogle(body, status, fallback) {
    const e = body && body.error;
    if (e && typeof e === 'object') {
      throw new SheetsError(e.message || fallback || `google http ${status}`, {
        status,
        googleStatus: e.status || null,
        reason: (e.errors && e.errors[0] && e.errors[0].reason) || null,
      });
    }
    const reason = typeof e === 'string' ? e : null;
    throw new SheetsError((body && body.error_description) || reason || fallback || `google http ${status}`, {
      status,
      // a dead refresh token surfaces as HTTP 400 invalid_grant → classify as token death
      googleStatus: reason === 'invalid_grant' ? 'UNAUTHENTICATED' : null,
      reason,
    });
  }

  async function tokenRequest(params, fallback) {
    requireOauthConfig();
    const { res, body } = await doFetch(OAUTH_TOKEN_URL, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: params.toString(),
    });
    if (!res.ok || !body.access_token) throwGoogle(body, res.status, fallback);
    return body;
  }

  // Exchange the OAuth code for tokens. With access_type=offline + prompt=consent on the auth URL,
  // this returns a refresh_token; the caller MUST treat a missing refresh_token as a hard failure.
  async function exchangeCode({ code, redirectUri: rUri } = {}) {
    if (!code) throw new SheetsError('missing oauth code');
    const body = await tokenRequest(new URLSearchParams({
      code,
      client_id: cid,
      client_secret: csecret,
      redirect_uri: rUri || redir,
      grant_type: 'authorization_code',
    }), 'oauth code exchange failed');
    return {
      accessToken: body.access_token,
      refreshToken: body.refresh_token || null,
      expiresIn: Number(body.expires_in) || null,
      scope: body.scope || null,
      idToken: body.id_token || null,
    };
  }

  // Refresh a short-lived access token. A dead/revoked refresh token → invalid_grant → SheetsError
  // that isTokenError() flags true (caller flips status='token_expired'). No new refresh_token is
  // returned on a normal refresh.
  async function refreshAccessToken(refreshToken) {
    if (!refreshToken) throw new SheetsError('missing refresh token', { status: 401, googleStatus: 'UNAUTHENTICATED' });
    const body = await tokenRequest(new URLSearchParams({
      client_id: cid,
      client_secret: csecret,
      refresh_token: refreshToken,
      grant_type: 'refresh_token',
    }), 'token refresh failed');
    return {
      accessToken: body.access_token,
      expiresIn: Number(body.expires_in) || null,
      scope: body.scope || null,
      refreshToken: body.refresh_token || null,
    };
  }

  // The connected Google account's email — shown as the connection label on the Connect page.
  async function getUserInfo(accessToken) {
    if (!accessToken) throw new SheetsError('missing access token');
    const { res, body } = await doFetch(USERINFO_URL, { headers: { Authorization: `Bearer ${accessToken}` } });
    if (!res.ok) throwGoogle(body, res.status, 'userinfo failed');
    return { email: body.email || null, sub: body.sub || null };
  }

  // Spreadsheet metadata: title + the list of tabs (sheetId/gid, title, grid size). Used to populate
  // the tab picker and as the bind-time probe read that proves the account can open the sheet.
  async function getSpreadsheet(accessToken, spreadsheetId, { fields } = {}) {
    if (!accessToken) throw new SheetsError('missing access token');
    if (!spreadsheetId) throw new SheetsError('missing spreadsheetId');
    const url = new URL(`${SHEETS_BASE}/${encodeURIComponent(spreadsheetId)}`);
    url.searchParams.set('fields', fields
      || 'properties.title,sheets.properties(sheetId,title,gridProperties(rowCount,columnCount))');
    const { res, body } = await doFetch(url, { headers: { Authorization: `Bearer ${accessToken}` } });
    if (!res.ok) throwGoogle(body, res.status, 'get spreadsheet failed');
    return body;
  }

  // Read a single A1 range as rows (array-of-arrays). The caller bounds the range (e.g. A1:Z5001) so
  // a huge sheet can't be slurped in one call.
  async function getValues(accessToken, spreadsheetId, range) {
    if (!accessToken) throw new SheetsError('missing access token');
    if (!spreadsheetId || !range) throw new SheetsError('missing spreadsheetId or range');
    const url = new URL(`${SHEETS_BASE}/${encodeURIComponent(spreadsheetId)}/values/${encodeURIComponent(range)}`);
    url.searchParams.set('majorDimension', 'ROWS');
    const { res, body } = await doFetch(url, { headers: { Authorization: `Bearer ${accessToken}` } });
    if (!res.ok) throwGoogle(body, res.status, 'get values failed');
    return Array.isArray(body.values) ? body.values : [];
  }

  // List the connected account's Google Sheets (Drive files.list, mimeType=spreadsheet). Metadata ONLY
  // (id + name) — needs the drive.metadata.readonly scope; a token without it 403s (the route maps that
  // to a 'reconnect to browse' prompt). Bounded pageSize, newest-first; an optional name filter narrows
  // server-side. Powers the optional "Browse my sheets" picker (the default bind flow stays Drive-free).
  async function listSpreadsheets(accessToken, { pageSize = 200, query } = {}) {
    if (!accessToken) throw new SheetsError('missing access token');
    let q = "mimeType='application/vnd.google-apps.spreadsheet' and trashed=false";
    if (query) q += ` and name contains '${String(query).replace(/['\\]/g, '\\$&')}'`;
    const url = new URL(DRIVE_FILES_URL);
    url.searchParams.set('q', q);
    url.searchParams.set('fields', 'files(id,name)');
    url.searchParams.set('orderBy', 'modifiedTime desc');
    url.searchParams.set('pageSize', String(Math.min(Math.max(Number(pageSize) || 200, 1), 1000)));
    url.searchParams.set('spaces', 'drive');
    url.searchParams.set('corpora', 'user');
    const { res, body } = await doFetch(url, { headers: { Authorization: `Bearer ${accessToken}` } });
    if (!res.ok) throwGoogle(body, res.status, 'list spreadsheets failed');
    return Array.isArray(body.files) ? body.files : [];
  }

  // Write multiple A1 ranges in ONE request (values:batchUpdate). data = [{ range, values: [[...]] }].
  // Requires the WRITABLE spreadsheets scope — a read-only token 403s here. Content-Type MUST be set
  // explicitly (native fetch does not infer it from a string body). Returns the API response
  // (totalUpdatedCells, responses[].updatedRange) so the caller stamps ONLY ranges that actually wrote.
  async function batchUpdateValues(accessToken, spreadsheetId, data) {
    if (!accessToken) throw new SheetsError('missing access token');
    if (!spreadsheetId) throw new SheetsError('missing spreadsheetId');
    if (!Array.isArray(data) || data.length === 0) return { totalUpdatedCells: 0, responses: [] };
    const url = `${SHEETS_BASE}/${encodeURIComponent(spreadsheetId)}/values:batchUpdate`;
    const { res, body } = await doFetch(url, {
      method: 'POST',
      headers: { Authorization: `Bearer ${accessToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ valueInputOption: 'USER_ENTERED', data }),
    });
    if (!res.ok) throwGoogle(body, res.status, 'batch update failed');
    return body;
  }

  // Best-effort refresh-token revocation on disconnect (never throws).
  async function revokeToken(token) {
    if (!token) return false;
    try {
      const { res } = await doFetch(OAUTH_REVOKE_URL, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ token }).toString(),
      });
      return !!(res && res.ok);
    } catch (_) {
      return false;
    }
  }

  return { exchangeCode, refreshAccessToken, getUserInfo, getSpreadsheet, getValues, listSpreadsheets, batchUpdateValues, revokeToken };
}

module.exports = { createSheetsClient, SheetsError, isTokenError, isPermissionError, isQuotaError };
