'use strict';
// ============================================================================
// Minimal Meta Graph API client for the leadgen sweeper (Day 111).
//
// A FB leadgen webhook carries only the leadgen_id; the real answers must be fetched with a SECOND
// Graph call GET /<leadgen_id> using the per-tenant Page access token (leads_retrieval permission).
// This runs in the sweeper, OUT of any DB transaction (Meta p99 is multiple seconds → never hold a
// pool connection across it). Bounded by an AbortController (config.bsp.sendTimeoutMs). The token is
// sent as a Bearer header, NEVER as a URL query param (so it can't leak into logs).
// ============================================================================
const { config } = require('../config');
const { neverSent } = require('./netErrors');
const logger = require('../logger');

function graphVersion() {
  return (config.meta && config.meta.graphApiVersion) || 'v26.0';
}

function instagramGraphVersion() {
  return (config.meta && config.meta.instagramGraphApiVersion) || 'v26.0';
}

function isInstagramBusinessLogin(authVariant) {
  return authVariant === 'instagram_business';
}

function instagramGraphOrigin(authVariant) {
  return isInstagramBusinessLogin(authVariant)
    ? 'https://graph.instagram.com'
    : 'https://graph.facebook.com';
}

function instagramGraphVersionFor(authVariant) {
  return isInstagramBusinessLogin(authVariant) ? instagramGraphVersion() : graphVersion();
}

function waGraphVersion() {
  return (config.bsp && config.bsp.graphApiVersion)
    || (config.meta && config.meta.graphApiVersion)
    || 'v26.0';
}

async function readJson(res) {
  return res.json().catch(() => ({}));
}

// A rejection that provably never reached Meta is TRANSIENT, not ambiguous: the caller may retry it.
// Our own deadline is different — the request did go out and the answer never came, so that one
// stays "may already have been delivered" and is never re-sent.
function fetchFailure(error, aborted, what) {
  if (error && (error.name === 'AbortError' || aborted)) {
    return new GraphError(`graph ${what} timed out`, { status: 504, outcomeUnknown: true });
  }
  const provablyUnsent = neverSent(error);
  return new GraphError(`graph ${what} failed: ${error.message}`, {
    status: 502, outcomeUnknown: !provablyUnsent, isTransient: provablyUnsent,
  });
}

async function boundedFetch(url, options = {}) {
  const ctrl = new AbortController();
  const timer = setTimeout(
    () => ctrl.abort(),
    (config.bsp && config.bsp.sendTimeoutMs) || 5000,
  );
  try {
    return await fetch(url, { ...options, signal: ctrl.signal });
  } catch (error) {
    throw fetchFailure(error, ctrl.signal.aborted, 'request');
  } finally {
    clearTimeout(timer);
  }
}

function responseMetadata(res) {
  if (!res || !res.headers || typeof res.headers.get !== 'function') {
    return { retryAfterMs: null, usage: {} };
  }
  const retryAfter = res.headers.get('retry-after');
  let retryAfterMs = null;
  if (retryAfter) {
    const seconds = Number(retryAfter);
    if (Number.isFinite(seconds) && seconds >= 0) {
      retryAfterMs = seconds * 1000;
    } else {
      const at = Date.parse(retryAfter);
      if (Number.isFinite(at)) retryAfterMs = Math.max(0, at - Date.now());
    }
  }
  const usage = {};
  for (const header of ['x-app-usage', 'x-page-usage', 'x-business-use-case-usage']) {
    const value = res.headers.get(header);
    if (!value) continue;
    try {
      usage[header] = JSON.parse(value);
    } catch (_) {
      // Usage headers are advisory. A malformed header must not fail the request.
    }
  }
  return { retryAfterMs, usage };
}

function throwGraph(body, status, fallback, res = null) {
  const err = (body && body.error) || {};
  const metadata = responseMetadata(res);
  throw new GraphError(err.message || fallback || `graph http ${status}`, {
    status,
    code: err.code != null ? Number(err.code) : null,
    subcode: err.error_subcode != null ? Number(err.error_subcode) : null,
    fbType: err.type || null,
    fbtraceId: err.fbtrace_id || null,
    outcomeUnknown: status === 408 || status >= 500,
    isTransient: err.is_transient === true,
    retryAfterMs: metadata.retryAfterMs,
    usage: metadata.usage,
  });
}

class GraphError extends Error {
  constructor(message, {
    status = null, code = null, subcode = null, fbType = null, fbtraceId = null,
    outcomeUnknown = false, isTransient = false, retryAfterMs = null, usage = {},
  } = {}) {
    super(message);
    this.name = 'GraphError';
    this.status = status;
    this.subcode = subcode;
    this.code = code; // FB error.code — 190 = access token expired/revoked (→ flip token_expired)
    this.fbType = fbType; // e.g. 'OAuthException'
    this.fbtraceId = fbtraceId; // Meta's request trace id — the handle Meta support asks for
    this.outcomeUnknown = outcomeUnknown === true;
    this.isTransient = isTransient === true;
    this.retryAfterMs = retryAfterMs;
    this.usage = usage && typeof usage === 'object' ? usage : {};
  }
}

// True for an error that means the page token is dead (expired/revoked) — the sweeper flips the
// connection status and stops hammering Graph for that tenant.
function isTokenError(err) {
  return err instanceof GraphError
    && (err.code === 190 || (err.code == null && err.status === 401));
}

async function exchangeCodeForUserToken({ code, redirectUri }) {
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret) throw new GraphError('meta app is not configured');
  const url = new URL(`https://graph.facebook.com/${graphVersion()}/oauth/access_token`);
  url.searchParams.set('client_id', meta.appId);
  url.searchParams.set('client_secret', meta.appSecret);
  url.searchParams.set('redirect_uri', redirectUri);
  url.searchParams.set('code', code);
  const res = await boundedFetch(url);
  const body = await readJson(res);
  if (!res.ok || !body.access_token) throwGraph(body, res.status, 'oauth code exchange failed');
  return {
    accessToken: body.access_token,
    tokenType: body.token_type || null,
    expiresIn: body.expires_in || null,
  };
}

async function exchangeEmbeddedSignupCode(
  code,
  redirectUri = null,
  timeoutMs = (config.bsp && config.bsp.sendTimeoutMs) || 5000,
) {
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret) throw new GraphError('meta app is not configured');
  const url = new URL(`https://graph.facebook.com/${waGraphVersion()}/oauth/access_token`);
  url.searchParams.set('client_id', meta.appId);
  url.searchParams.set('client_secret', meta.appSecret);
  url.searchParams.set('code', code);
  if (redirectUri) url.searchParams.set('redirect_uri', redirectUri);
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  let res;
  let body;
  try {
    res = await fetch(url, { signal: ctrl.signal });
    body = await readJson(res);
  } catch (e) {
    const timedOut = e && (e.name === 'AbortError' || ctrl.signal.aborted);
    throw new GraphError(
      timedOut
        ? 'embedded signup code exchange timed out'
        : 'embedded signup code exchange request failed',
      { status: timedOut ? 504 : 502 },
    );
  } finally {
    clearTimeout(timer);
  }
  if (!res.ok || !body.access_token) throwGraph(body, res.status, 'embedded signup code exchange failed');
  return {
    accessToken: body.access_token,
    tokenType: body.token_type || null,
    expiresIn: body.expires_in || null,
  };
}

async function exchangeLongLivedUserToken(userToken) {
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret) throw new GraphError('meta app is not configured');
  const url = new URL(`https://graph.facebook.com/${graphVersion()}/oauth/access_token`);
  url.searchParams.set('grant_type', 'fb_exchange_token');
  url.searchParams.set('client_id', meta.appId);
  url.searchParams.set('client_secret', meta.appSecret);
  url.searchParams.set('fb_exchange_token', userToken);
  const res = await boundedFetch(url);
  const body = await readJson(res);
  if (!res.ok || !body.access_token) throwGraph(body, res.status, 'long-lived token exchange failed');
  return {
    accessToken: body.access_token,
    tokenType: body.token_type || null,
    expiresIn: body.expires_in || null,
  };
}

function firstInstagramOAuthRecord(body) {
  if (body && Array.isArray(body.data)) return body.data[0] || {};
  return body && typeof body === 'object' ? body : {};
}

// Instagram API with Instagram Login has a distinct OAuth exchange endpoint
// and credential pair. It must never fall back to the Facebook app secret:
// doing so can make a deployment look configured while every real login fails.
async function exchangeInstagramBusinessCode({ code, redirectUri }) {
  const meta = config.meta || {};
  if (!meta.instagramAppId || !meta.instagramAppSecret) {
    throw new GraphError('Instagram business login app is not configured');
  }
  if (!code || !redirectUri) throw new GraphError('missing Instagram authorization code');
  const bodyParams = new FormData();
  bodyParams.set('client_id', meta.instagramAppId);
  bodyParams.set('client_secret', meta.instagramAppSecret);
  bodyParams.set('grant_type', 'authorization_code');
  bodyParams.set('redirect_uri', redirectUri);
  bodyParams.set('code', code);
  const res = await boundedFetch('https://api.instagram.com/oauth/access_token', {
    method: 'POST',
    body: bodyParams,
  });
  const body = await readJson(res);
  const record = firstInstagramOAuthRecord(body);
  if (!res.ok || !record.access_token) {
    throwGraph(body, res.status, 'Instagram authorization code exchange failed', res);
  }
  const permissions = Array.isArray(record.permissions)
    ? record.permissions
    : String(record.permissions || '').split(',');
  return {
    accessToken: String(record.access_token),
    userId: record.user_id == null ? null : String(record.user_id),
    permissions: [...new Set(permissions.map(String).map((x) => x.trim()).filter(Boolean))],
  };
}

async function exchangeInstagramLongLivedToken(accessToken) {
  const meta = config.meta || {};
  if (!meta.instagramAppSecret) {
    throw new GraphError('Instagram business login app is not configured');
  }
  if (!accessToken) throw new GraphError('missing Instagram access token');
  const url = new URL('https://graph.instagram.com/access_token');
  url.searchParams.set('grant_type', 'ig_exchange_token');
  url.searchParams.set('client_secret', meta.instagramAppSecret);
  url.searchParams.set('access_token', accessToken);
  const res = await boundedFetch(url, { method: 'GET' });
  const body = await readJson(res);
  const record = firstInstagramOAuthRecord(body);
  if (!res.ok || !record.access_token) {
    throwGraph(body, res.status, 'Instagram long-lived token exchange failed', res);
  }
  const expiresIn = Number(record.expires_in);
  if (!Number.isFinite(expiresIn) || expiresIn <= 0) {
    throw new GraphError('Instagram long-lived token expiry missing', { status: 502 });
  }
  return {
    accessToken: String(record.access_token),
    tokenType: record.token_type || null,
    expiresIn,
  };
}

async function refreshInstagramLongLivedToken(accessToken) {
  if (!accessToken) throw new GraphError('missing Instagram access token');
  const url = new URL('https://graph.instagram.com/refresh_access_token');
  url.searchParams.set('grant_type', 'ig_refresh_token');
  url.searchParams.set('access_token', accessToken);
  const res = await boundedFetch(url);
  const body = await readJson(res);
  const record = firstInstagramOAuthRecord(body);
  if (!res.ok || !record.access_token) {
    throwGraph(body, res.status, 'Instagram token refresh failed', res);
  }
  const expiresIn = Number(record.expires_in);
  if (!Number.isFinite(expiresIn) || expiresIn <= 0) {
    throw new GraphError('Instagram refreshed token expiry missing', { status: 502 });
  }
  return {
    accessToken: String(record.access_token),
    tokenType: record.token_type || null,
    expiresIn,
  };
}

async function fetchInstagramBusinessIdentity(accessToken) {
  if (!accessToken) throw new GraphError('missing Instagram access token');
  const url = new URL(`https://graph.instagram.com/${instagramGraphVersion()}/me`);
  url.searchParams.set(
    'fields',
    'id,user_id,username,name,account_type,profile_picture_url',
  );
  const res = await boundedFetch(url, {
    method: 'GET',
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  const body = await readJson(res);
  const record = firstInstagramOAuthRecord(body);
  const userId = record.user_id;
  if (!res.ok) {
    throwGraph(body, res.status, 'fetch Instagram professional account failed', res);
  }
  if (userId == null || record.id == null) {
    throw new GraphError('Instagram professional account identity missing', { status: 502 });
  }
  return {
    id: String(record.id),
    userId: String(userId),
    username: record.username == null ? null : String(record.username),
    name: record.name == null ? null : String(record.name),
    accountType: record.account_type == null ? null : String(record.account_type),
    profilePictureUrl: record.profile_picture_url == null
      ? null
      : String(record.profile_picture_url),
  };
}

function shapePageRecord(p) {
  return {
    id: String(p.id),
    name: p.name ? String(p.name) : 'Unnamed Facebook Page',
    accessToken: p.access_token || null,
    tasks: Array.isArray(p.tasks) ? p.tasks.map(String) : [],
    perms: [],
    instagram: p.instagram_business_account && p.instagram_business_account.id != null
      ? {
        id: String(p.instagram_business_account.id),
        username: p.instagram_business_account.username
          ? String(p.instagram_business_account.username)
          : null,
        profilePictureUrl: p.instagram_business_account.profile_picture_url
          ? String(p.instagram_business_account.profile_picture_url)
          : null,
      }
      : null,
  };
}

// Inspect the user token's grant record. debug_token is the only Graph surface that reports
// which exact asset ids each permission was granted on (granular_scopes[].target_ids); the
// /me/* edges hide Pages owned through a Business portfolio when business_management is absent.
// debug_token has no header form for the inspected token — input_token must be a query param.
// The URL is never logged and tracing strips query strings (redactSpanUrl); the app credential
// stays in the Authorization header.
async function fetchTokenGranularScopes(userToken) {
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret) throw new GraphError('meta app is not configured');
  if (!userToken) throw new GraphError('missing user token');
  const url = new URL(`https://graph.facebook.com/${graphVersion()}/debug_token`);
  url.searchParams.set('input_token', userToken);
  const res = await boundedFetch(url, {
    headers: { Authorization: `Bearer ${meta.appId}|${meta.appSecret}` },
  });
  const body = await readJson(res);
  const data = body && body.data && typeof body.data === 'object' ? body.data : null;
  if (!res.ok || !data) throwGraph(body, res.status, 'debug token inspection failed', res);
  const raw = Array.isArray(data.granular_scopes) ? data.granular_scopes : [];
  return raw.filter((s) => s && s.scope).map((s) => ({
    scope: String(s.scope),
    // Per the debug_token reference, target_ids is omitted when the permission applies to
    // every object the person can act on — represented here as null (= applies to all).
    targetIds: Array.isArray(s.target_ids) ? s.target_ids.map(String) : null,
  }));
}

function scopeAppliesToPage(granularScopes, scope, pageId) {
  const entry = granularScopes.find((s) => s.scope === scope);
  if (!entry) return false;
  return entry.targetIds === null || entry.targetIds.includes(String(pageId));
}

// The tasks[] array exists only on the /me/accounts edge — exactly the surface that hides
// business-owned Pages (the Page node has no tasks field). For a Page recovered via granular
// scopes, stand in with the per-Page grants the person actually made; the readiness gates
// (FACEBOOK_REQUIRED_PAGE_TASKS = MESSAGING/ADVERTISE, INSTAGRAM_REQUIRED_PAGE_TASKS =
// MESSAGING) accept these the same way. The Instagram Login for Business configuration never
// requests pages_messaging — there the person's instagram_manage_messages grant for the linked
// IG account is the messaging consent, exercised through this Page's token.
function derivePageTasks(granularScopes, pageId, instagramId = null) {
  const tasks = [];
  if (scopeAppliesToPage(granularScopes, 'pages_messaging', pageId)
    || (instagramId && scopeAppliesToPage(granularScopes, 'instagram_manage_messages', instagramId))) {
    tasks.push('MESSAGING');
  }
  if (scopeAppliesToPage(granularScopes, 'pages_manage_ads', pageId)) tasks.push('ADVERTISE');
  if (scopeAppliesToPage(granularScopes, 'pages_manage_engagement', pageId)) tasks.push('MODERATE');
  return tasks;
}

// Read one Page directly by id with the user token. Works for any Page the person granted the
// app access to via granular scopes, including business-owned Pages absent from /me/accounts.
// Deliberately does not request `tasks` — that field does not exist on the Page node.
async function fetchPageNode(pageId, userToken, { includeInstagram = false } = {}) {
  if (!pageId || !userToken) throw new GraphError('missing pageId or user token');
  const fields = [
    'id',
    'name',
    'access_token',
    ...(includeInstagram
      ? ['instagram_business_account{id,username,profile_picture_url}']
      : []),
  ].join(',');
  const url = new URL(`https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(pageId)}`);
  url.searchParams.set('fields', fields);
  const res = await boundedFetch(url, { headers: { Authorization: `Bearer ${userToken}` } });
  const body = await readJson(res);
  if (!res.ok || body.id == null) throwGraph(body, res.status, 'fetch granted page failed', res);
  return shapePageRecord(body);
}

async function fetchManagedPages(userToken, { includeInstagram = false } = {}) {
  if (!userToken) throw new GraphError('missing user token');
  const pages = [];
  const fields = [
    'id',
    'name',
    'access_token',
    'tasks',
    ...(includeInstagram
      ? ['instagram_business_account{id,username,profile_picture_url}']
      : []),
  ].join(',');
  let url = `https://graph.facebook.com/${graphVersion()}/me/accounts`
    + `?fields=${encodeURIComponent(fields)}&limit=100`;
  for (let i = 0; i < 5 && url; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    const res = await boundedFetch(url, { headers: { Authorization: `Bearer ${userToken}` } });
    // eslint-disable-next-line no-await-in-loop
    const body = await readJson(res);
    if (!res.ok) throwGraph(body, res.status, 'fetch managed pages failed');
    const data = Array.isArray(body.data) ? body.data : [];
    for (const p of data) {
      if (!p || p.id == null) continue;
      pages.push(shapePageRecord(p));
    }
    url = body && body.paging && body.paging.next ? body.paging.next : null;
  }

  // /me/accounts omits Pages owned by a Business portfolio unless the token carries
  // business_management (Graph API v17.0 changelog, "User Accounts"; applies to v17+). This app
  // deliberately never requests business_management, so a person whose Page lives in a portfolio
  // gets {"data":[]} above even though the consent screen bound every permission to that exact
  // Page. debug_token granular_scopes is the authoritative grant record — recover such Pages
  // from pages_show_list target_ids and read each Page node directly. This supplemental path
  // must never break a discovery that already produced pages, and with zero pages the caller's
  // existing no_pages handling still applies.
  try {
    const granularScopes = await fetchTokenGranularScopes(userToken);
    const listed = granularScopes.find((s) => s.scope === 'pages_show_list');
    const grantedIds = listed && Array.isArray(listed.targetIds) ? listed.targetIds : [];
    const known = new Set(pages.map((p) => p.id));
    const hiddenIds = grantedIds.filter((id) => !known.has(id)).slice(0, 100);
    const results = await Promise.allSettled(
      hiddenIds.map((id) => fetchPageNode(id, userToken, { includeInstagram })),
    );
    results.forEach((result, i) => {
      if (result.status === 'fulfilled') {
        const page = result.value;
        page.tasks = derivePageTasks(
          granularScopes,
          page.id,
          page.instagram ? page.instagram.id : null,
        );
        pages.push(page);
      } else {
        logger.warn(
          { pageId: hiddenIds[i], err: result.reason && result.reason.message },
          '[metaGraph] granted page from granular scopes could not be read',
        );
      }
    });
    if (hiddenIds.length) {
      logger.info(
        {
          hidden: hiddenIds.length,
          recovered: results.filter((r) => r.status === 'fulfilled').length,
        },
        '[metaGraph] recovered business-owned pages hidden from /me/accounts',
      );
    }
  } catch (e) {
    logger.warn({ err: e.message }, '[metaGraph] granular-scopes page discovery failed');
  }
  return pages;
}

// The compliance callbacks identify the person who authorized the app by their app-scoped Meta
// user id, not by a Page id. Fetch it during OAuth; callers store only a keyed reference.
async function fetchUserIdentity(userToken) {
  if (!userToken) throw new GraphError('missing user token');
  const url = new URL(`https://graph.facebook.com/${graphVersion()}/me`);
  url.searchParams.set('fields', 'id');
  const res = await boundedFetch(url, { headers: { Authorization: `Bearer ${userToken}` } });
  const body = await readJson(res);
  if (!res.ok || body.id == null) throwGraph(body, res.status, 'fetch Meta user identity failed');
  const id = String(body.id);
  if (!/^\d{1,64}$/.test(id)) throw new GraphError('invalid Meta user identity');
  return { id };
}

// Read the result of Meta's consent screen. The OAuth request describes what the CRM needs; this
// endpoint proves what the person actually granted/declined so the UI can show an actionable
// readiness checklist instead of a misleading green "connected" banner.
async function fetchUserPermissions(userToken) {
  if (!userToken) throw new GraphError('missing user token');
  const granted = [];
  const declined = [];
  let url = `https://graph.facebook.com/${graphVersion()}/me/permissions?limit=100`;
  for (let i = 0; i < 5 && url; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    const res = await boundedFetch(url, { headers: { Authorization: `Bearer ${userToken}` } });
    // eslint-disable-next-line no-await-in-loop
    const body = await readJson(res);
    if (!res.ok) throwGraph(body, res.status, 'fetch granted permissions failed');
    for (const item of Array.isArray(body.data) ? body.data : []) {
      if (!item || !item.permission) continue;
      const target = item.status === 'granted' ? granted : declined;
      target.push(String(item.permission));
    }
    url = body && body.paging && body.paging.next ? body.paging.next : null;
  }
  return { granted: [...new Set(granted)], declined: [...new Set(declined)] };
}

// Fetch a leadgen record. Returns { fieldData:[{name,values}], createdTime, adId, formId, raw }.
// Throws GraphError on any HTTP/FB error (the sweeper inspects isTokenError()).
async function fetchLead(leadgenId, pageToken) {
  if (!leadgenId || !pageToken) throw new GraphError('missing leadgenId or pageToken');
  const url = `https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(leadgenId)}`
    + '?fields=field_data,created_time,ad_id,form_id';
  const ctrl = new AbortController();
  const timeoutMs = (config.bsp && config.bsp.sendTimeoutMs) || 5000;
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  let res;
  let body;
  try {
    res = await fetch(url, {
      method: 'GET',
      headers: { Authorization: `Bearer ${pageToken}` },
      signal: ctrl.signal,
    });
    body = await res.json().catch(() => ({}));
  } catch (e) {
    throw new GraphError(`graph fetch failed: ${e.message}`, {});
  } finally {
    clearTimeout(timer);
  }
  if (!res.ok) {
    const err = (body && body.error) || {};
    throw new GraphError(err.message || `graph http ${res.status}`, {
      status: res.status,
      code: err.code != null ? Number(err.code) : null,
      fbType: err.type || null,
    });
  }
  return {
    fieldData: Array.isArray(body.field_data) ? body.field_data : [],
    createdTime: body.created_time || null,
    adId: body.ad_id || null,
    formId: body.form_id || null,
    raw: body,
  };
}

// Subscribe the shared Anvatrix Meta App to a Page's leadgen webhook so Meta delivers this Page's
// Lead Ads events to /v1/webhooks/meta. POST /{page_id}/subscribed_apps?subscribed_fields=leadgen with
// the PAGE token (needs pages_manage_metadata). Without this, a connected Page's leads never reach us
// (Meta only delivers to apps subscribed to that Page). Returns true on success; throws GraphError.
async function subscribePageFields(pageId, pageToken, fields = ['leadgen']) {
  if (!pageId || !pageToken) throw new GraphError('missing pageId or pageToken');
  const normalized = [...new Set((fields || []).map(String).map((x) => x.trim()).filter(Boolean))];
  if (!normalized.length) throw new GraphError('missing subscribed fields');
  const url = `https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(pageId)}/subscribed_apps`;
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), (config.bsp && config.bsp.sendTimeoutMs) || 5000);
  let res;
  let body;
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: { Authorization: `Bearer ${pageToken}`, 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ subscribed_fields: normalized.join(',') }).toString(),
      signal: ctrl.signal,
    });
    body = await res.json().catch(() => ({}));
  } catch (e) {
    throw new GraphError(`subscribe failed: ${e.message}`, {});
  } finally {
    clearTimeout(timer);
  }
  if (!res.ok || (body && body.success === false)) {
    const err = (body && body.error) || {};
    throw new GraphError(err.message || `subscribe http ${res.status}`, {
      status: res.status,
      code: err.code != null ? Number(err.code) : null,
      fbType: err.type || null,
    });
  }
  return true;
}

async function subscribePageLeadgen(pageId, pageToken) {
  return subscribePageFields(pageId, pageToken, ['leadgen']);
}

// Read back the fields Meta actually persisted for this app/account. A successful
// POST proves only that Meta accepted the subscription mutation; readiness must be
// based on the server's current subscription record, not on the requested input.
// Direct Instagram Login caveat: graph.instagram.com documents no per-app field
// readback ("account level webhooks customization is not supported"), so for that
// variant our own app's presence in subscribed_apps is the subscription proof and
// the caller's `fallbackFields` (its required set) stands in when Meta returns no
// usable field list; app-level dashboard fields govern actual delivery.
async function fetchSubscribedFields(
  accountId,
  pageToken,
  { authVariant = 'facebook_page', fallbackFields = [] } = {},
) {
  if (!accountId || !pageToken) throw new GraphError('missing account or page token');
  const direct = isInstagramBusinessLogin(authVariant);
  const url = new URL(
    `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
      + `/${encodeURIComponent(accountId)}/subscribed_apps`,
  );
  url.searchParams.set('fields', 'id,subscribed_fields');
  url.searchParams.set('limit', '100');
  const res = await boundedFetch(url, {
    headers: { Authorization: `Bearer ${pageToken}` },
  });
  const body = await readJson(res);
  if (!res.ok) throwGraph(body, res.status, 'fetch subscribed fields failed', res);
  const rows = Array.isArray(body.data) ? body.data : [];
  const normalize = (fields) => [...new Set(
    (Array.isArray(fields) ? fields : [])
      .map(String)
      .map((field) => field.trim())
      .filter(Boolean),
  )];
  const configuredAppId = direct
    ? config.meta && config.meta.instagramAppId
    : config.meta && config.meta.appId;
  const appId = configuredAppId ? String(configuredAppId) : null;
  // Without a configured id the legacy first-row pick is only safe on the Page
  // edge; a direct claim must go through the guarded matching below so the
  // multiple-app refusal still applies.
  let own = appId
    ? (rows.find((row) => row && String(row.id) === appId) || null)
    : (direct ? null : (rows[0] || null));
  if (!own && direct && rows.length) {
    // The IG-user token was issued by exactly one app, but graph.instagram.com
    // may answer with the parent Meta app id (or another namespace) instead of
    // the Instagram app id. Accept the parent id or an unambiguous single row;
    // never guess between multiple apps (the borrow-protection invariant).
    const parentAppId = config.meta && config.meta.appId ? String(config.meta.appId) : null;
    own = (parentAppId && rows.find((row) => row && String(row.id) === parentAppId))
      || (rows.length === 1 ? rows[0] : null)
      || null;
    if (own) {
      logger.warn(
        { accountId, returnedAppId: own.id, configuredAppId: appId },
        '[metaGraph] direct subscribed_apps id did not match the Instagram app id; accepted own-app row',
      );
    } else {
      logger.warn(
        { accountId, returnedAppIds: rows.map((row) => row && row.id), configuredAppId: appId },
        '[metaGraph] direct subscribed_apps returned multiple unmatched apps; refusing to borrow fields',
      );
    }
  }
  if (!own) return [];
  const ownFields = normalize(own.subscribed_fields);
  if (direct && !ownFields.length) return normalize(fallbackFields);
  return ownFields;
}

// Fetch the person behind a messaging-scoped id. This application uses Meta's
// Facebook Login + linked Page model, so the stored Page token is the credential
// for both the Messenger PSID and linked-Instagram IGSID lookups. Keep this
// deliberately limited to the small identity card used by the CRM; profile
// picture URLs are provider-owned and are refreshed by the social worker.
async function fetchSocialUserProfile(
  platform,
  externalUserId,
  pageToken,
  { authVariant = 'facebook_page' } = {},
) {
  if (!['facebook', 'instagram'].includes(platform)) {
    throw new GraphError('unsupported social profile platform');
  }
  if (!externalUserId || !pageToken) throw new GraphError('missing social profile input');
  const fields = platform === 'instagram'
    ? 'id,name,username,profile_pic,is_verified_user'
    : 'id,name,first_name,last_name,profile_pic';
  const variant = platform === 'instagram' ? authVariant : 'facebook_page';
  const url = new URL(
    `${instagramGraphOrigin(variant)}/${instagramGraphVersionFor(variant)}`
      + `/${encodeURIComponent(externalUserId)}`,
  );
  url.searchParams.set('fields', fields);
  const res = await boundedFetch(url, {
    headers: { Authorization: `Bearer ${pageToken}` },
  });
  const body = await readJson(res);
  if (!res.ok) throwGraph(body, res.status, 'fetch social user profile failed');
  const joinedName = [body.first_name, body.last_name].filter(Boolean).join(' ').trim();
  return {
    id: body.id == null ? String(externalUserId) : String(body.id),
    displayName: body.name ? String(body.name) : (joinedName || null),
    username: body.username ? String(body.username) : null,
    avatarUrl: body.profile_pic ? String(body.profile_pic) : null,
    isVerified: body.is_verified_user === true,
  };
}

// Current Instagram comment webhook examples can omit from.id even though the
// comment node exposes the commenter's IGSID. Resolve that stable provider id
// off the public webhook acknowledgement path; callers retain a provisional,
// event-scoped identity if Meta cannot hydrate it.
async function fetchInstagramCommentActor(
  commentId,
  pageToken,
  { authVariant = 'facebook_page' } = {},
) {
  if (!commentId || !pageToken) throw new GraphError('missing Instagram comment input');
  const url = new URL(
    `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
      + `/${encodeURIComponent(commentId)}`,
  );
  url.searchParams.set('fields', 'id,from');
  const res = await boundedFetch(url, {
    headers: { Authorization: `Bearer ${pageToken}` },
  });
  const body = await readJson(res);
  if (!res.ok) throwGraph(body, res.status, 'fetch Instagram comment actor failed', res);
  const actor = body && body.from && typeof body.from === 'object' ? body.from : {};
  return {
    commentId: body.id == null ? String(commentId) : String(body.id),
    actorId: actor.id == null ? null : String(actor.id),
    username: actor.username == null ? null : String(actor.username),
    displayName: actor.name == null ? null : String(actor.name),
  };
}

async function getGraphJson(url, pageToken, fallback) {
  if (!pageToken) throw new GraphError('missing page token');
  const res = await boundedFetch(url, {
    headers: { Authorization: `Bearer ${pageToken}` },
  });
  const body = await readJson(res);
  if (!res.ok) throwGraph(body, res.status, fallback, res);
  return { body, metadata: responseMetadata(res) };
}

// Facebook Login for Business exposes both Messenger and linked-Instagram
// history from the Facebook Page node. The IG business id remains the routing
// account id in our queue, but it is deliberately not used in this URL.
async function fetchConversationPage({
  pageId, platform, pageToken, after = null, limit = 1, authVariant = 'facebook_page',
}) {
  if (!pageId || !['facebook', 'instagram', 'messenger'].includes(platform) || !pageToken) {
    throw new GraphError('missing conversation page input');
  }
  const variant = platform === 'instagram' ? authVariant : 'facebook_page';
  const conversationOwner = isInstagramBusinessLogin(variant)
    ? 'me'
    : encodeURIComponent(pageId);
  const url = new URL(
    `${instagramGraphOrigin(variant)}/${instagramGraphVersionFor(variant)}`
      + `/${conversationOwner}/conversations`,
  );
  url.searchParams.set('platform', platform === 'instagram' ? 'instagram' : 'messenger');
  url.searchParams.set('fields', 'id,updated_time');
  url.searchParams.set('limit', String(Math.max(1, Math.min(Number(limit) || 1, 50))));
  if (after) url.searchParams.set('after', String(after));
  const { body, metadata } = await getGraphJson(url, pageToken, 'fetch conversations failed');
  const paging = body && body.paging && typeof body.paging === 'object' ? body.paging : {};
  const cursors = paging.cursors && typeof paging.cursors === 'object' ? paging.cursors : {};
  return {
    conversations: Array.isArray(body.data) ? body.data : [],
    after: paging.next && cursors.after ? String(cursors.after) : null,
    hasNext: !!paging.next,
    usage: metadata.usage,
  };
}

async function fetchConversationMessages({
  conversationId, pageToken, limit = 20, authVariant = 'facebook_page',
}) {
  if (!conversationId || !pageToken) throw new GraphError('missing conversation input');
  const boundedLimit = Math.max(1, Math.min(Number(limit) || 20, 20));
  const url = new URL(
    `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
      + `/${encodeURIComponent(conversationId)}`,
  );
  url.searchParams.set(
    'fields',
    `id,participants,messages.limit(${boundedLimit})`,
  );
  const { body, metadata } = await getGraphJson(url, pageToken, 'fetch conversation messages failed');
  const messages = body && body.messages && typeof body.messages === 'object'
    ? body.messages
    : {};
  const participants = body && body.participants && typeof body.participants === 'object'
    ? body.participants
    : {};
  return {
    conversationId: body.id == null ? String(conversationId) : String(body.id),
    messages: Array.isArray(messages.data) ? messages.data : [],
    participants: Array.isArray(participants.data) ? participants.data : [],
    usage: metadata.usage,
  };
}

async function fetchMessageDetails({ messageId, pageToken, authVariant = 'facebook_page' }) {
  if (!messageId || !pageToken) throw new GraphError('missing message detail input');
  const url = new URL(
    `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
      + `/${encodeURIComponent(messageId)}`,
  );
  url.searchParams.set(
    'fields',
    isInstagramBusinessLogin(authVariant)
      ? 'id,created_time,from,to,message'
      : 'id,created_time,from,to,message,attachments,reply_to',
  );
  const { body, metadata } = await getGraphJson(url, pageToken, 'fetch message details failed');
  return { message: body, usage: metadata.usage };
}

// Facebook Login for Business activates a linked Instagram professional account
// through its Facebook Page's subscribed_apps edge using that Page's token.
// That edge accepts Page webhook field names only. Instagram object fields such
// as comments, mentions, live_comments and messaging_seen are configured once in
// the Meta App Dashboard and must never be sent to this Page endpoint.
const INSTAGRAM_PAGE_SUBSCRIBED_FIELDS = Object.freeze([
  'messages',
]);

// Per-account fields for Instagram API with Instagram Login. These are
// subscribed on the professional account itself, with its Instagram user
// token; no Facebook Page node or Page task participates.
const INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS = Object.freeze([
  'comments',
  'messages',
]);

// The Instagram business id remains the webhook routing id, but it is not the
// subscription mutation target for this Facebook Login variant.
async function subscribeInstagramFields(
  facebookPageId,
  pageToken,
  fields = INSTAGRAM_PAGE_SUBSCRIBED_FIELDS,
) {
  if (!facebookPageId || !pageToken) {
    throw new GraphError('missing linked Facebook Page or page token');
  }
  return subscribePageFields(facebookPageId, pageToken, fields);
}

async function subscribeInstagramBusinessFields(
  instagramUserId,
  accessToken,
  fields = INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
) {
  if (!instagramUserId || !accessToken) {
    throw new GraphError('missing Instagram professional account or access token');
  }
  const normalized = [...new Set(
    (fields || []).map(String).map((field) => field.trim()).filter(Boolean),
  )];
  if (!normalized.length) throw new GraphError('missing subscribed fields');
  const url = `${instagramGraphOrigin('instagram_business')}`
    + `/${instagramGraphVersion()}/${encodeURIComponent(instagramUserId)}/subscribed_apps`;
  const res = await boundedFetch(url, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${accessToken}`,
      'content-type': 'application/x-www-form-urlencoded',
    },
    body: new URLSearchParams({ subscribed_fields: normalized.join(',') }).toString(),
  });
  const body = await readJson(res);
  if (!res.ok || body.success === false) {
    throwGraph(body, res.status, 'subscribe Instagram professional account failed', res);
  }
  return true;
}

async function unsubscribeAccount(
  accountId,
  pageToken,
  { authVariant = 'facebook_page' } = {},
) {
  if (!accountId || !pageToken) throw new GraphError('missing account or page token');
  const url = `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
    + `/${encodeURIComponent(accountId)}/subscribed_apps`;
  const res = await boundedFetch(url, { method: 'DELETE', headers: { Authorization: `Bearer ${pageToken}` } });
  const body = await readJson(res);
  if (!res.ok || body.success === false) throwGraph(body, res.status, 'unsubscribe failed');
  return true;
}

async function sendFacebookMessage(pageId, recipientId, text, pageToken) {
  if (!pageId || !recipientId || !text || !pageToken) throw new GraphError('missing Facebook message input');
  return postGraphJson(
    `https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(pageId)}/messages`,
    pageToken,
    { recipient: { id: String(recipientId) }, messaging_type: 'RESPONSE', message: { text: String(text) } },
  );
}

async function replyFacebookComment(commentId, text, pageToken) {
  if (!commentId || !text || !pageToken) throw new GraphError('missing Facebook comment reply input');
  return postGraphJson(
    `https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(commentId)}/comments`,
    pageToken,
    { message: String(text) },
  );
}

async function likeFacebookObject(objectId, pageToken) {
  if (!objectId || !pageToken) throw new GraphError('missing Facebook object input');
  return postGraphJson(
    `https://graph.facebook.com/${graphVersion()}/${encodeURIComponent(objectId)}/likes`,
    pageToken,
  );
}

// The /messages edge is rooted differently per login variant: direct Instagram Login
// posts to the IG professional account id on graph.instagram.com, while the page-backed
// variant must post to the linked Facebook PAGE id (or /me, which the Page token resolves)
// on graph.facebook.com — Meta rejects the IG account id there.
function instagramMessagesSenderId(igBusinessId, authVariant, facebookPageId) {
  return isInstagramBusinessLogin(authVariant) ? igBusinessId : (facebookPageId || 'me');
}

async function sendInstagramMessage(
  igBusinessId,
  recipientId,
  text,
  pageToken,
  { authVariant = 'facebook_page', facebookPageId = null } = {},
) {
  if (!igBusinessId || !recipientId || !text || !pageToken) throw new GraphError('missing Instagram message input');
  const senderId = instagramMessagesSenderId(igBusinessId, authVariant, facebookPageId);
  const url = `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
    + `/${encodeURIComponent(senderId)}/messages`;
  return postGraphJson(url, pageToken, {
    recipient: { id: String(recipientId) },
    message: { text: String(text) },
  });
}
async function reactInstagramMessage(
  igBusinessId,
  recipientId,
  messageId,
  pageToken,
  { authVariant = 'facebook_page', facebookPageId = null } = {},
) {
  if (!igBusinessId || !recipientId || !messageId || !pageToken) {
    throw new GraphError('missing Instagram message reaction input');
  }
  const senderId = instagramMessagesSenderId(igBusinessId, authVariant, facebookPageId);
  return postGraphJson(
    `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
      + `/${encodeURIComponent(senderId)}/messages`,
    pageToken,
    {
      recipient: { id: String(recipientId) },
      sender_action: 'react',
      payload: { message_id: String(messageId), reaction: 'love' },
    },
  );
}
async function replyInstagramComment(
  commentId,
  text,
  pageToken,
  { authVariant = 'facebook_page' } = {},
) {
  if (!commentId || !text || !pageToken) throw new GraphError('missing Instagram comment reply input');
  const url = `${instagramGraphOrigin(authVariant)}/${instagramGraphVersionFor(authVariant)}`
    + `/${encodeURIComponent(commentId)}/replies`;
  return postGraphJson(url, pageToken, { message: String(text) });
}

async function postGraphJson(url, accessToken, payload = null) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), (config.bsp && config.bsp.sendTimeoutMs) || 5000);
  let res;
  let body;
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        ...(payload ? { 'content-type': 'application/json' } : {}),
      },
      body: payload ? JSON.stringify(payload) : undefined,
      signal: ctrl.signal,
    });
    body = await readJson(res);
  } catch (e) {
    throw fetchFailure(e, ctrl.signal.aborted, 'post');
  } finally {
    clearTimeout(timer);
  }
  if (!res.ok || (body && body.success === false)) {
    throwGraph(body, res.status, 'graph post failed', res);
  }
  return body;
}

// ── WhatsApp Cloud API read helpers (connect verification + live health) ──────────────
// Owner ask 22-Aug-2026. All use the caller-supplied token (a tenant's business / System
// User token), never a page token, and never persist anything.
const WHATSAPP_PHONE_FIELDS = [
  'id', 'display_phone_number', 'verified_name', 'quality_rating', 'status',
  'code_verification_status', 'name_status', 'platform_type',
].join(',');

async function fetchWhatsAppPhoneNumber(phoneNumberId, accessToken) {
  if (!phoneNumberId || !accessToken) throw new GraphError('missing phoneNumberId or access token');
  const url = new URL(`https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(phoneNumberId)}`);
  url.searchParams.set('fields', WHATSAPP_PHONE_FIELDS);
  const { body } = await getGraphJson(url, accessToken, 'fetch WhatsApp phone number failed');
  return {
    id: body.id == null ? String(phoneNumberId) : String(body.id),
    displayPhoneNumber: body.display_phone_number ? String(body.display_phone_number) : null,
    verifiedName: body.verified_name ? String(body.verified_name) : null,
    qualityRating: body.quality_rating ? String(body.quality_rating) : null,
    status: body.status ? String(body.status) : null,
    codeVerificationStatus: body.code_verification_status ? String(body.code_verification_status) : null,
    nameStatus: body.name_status ? String(body.name_status) : null,
    platformType: body.platform_type ? String(body.platform_type) : null,
  };
}

// The Meta app a token belongs to. For an own-Cloud-API connection this is the CLIENT's app,
// whose subscription to the WABA decides where inbound webhooks go.
async function fetchWhatsAppTokenApp(accessToken) {
  if (!accessToken) throw new GraphError('missing access token');
  const url = new URL(`https://graph.facebook.com/${waGraphVersion()}/app`);
  url.searchParams.set('fields', 'id,name');
  const { body } = await getGraphJson(url, accessToken, 'fetch token app failed');
  if (body.id == null) throw new GraphError('token app identity missing', { status: 502 });
  return { id: String(body.id), name: body.name ? String(body.name) : null };
}

// GET /{waba}/subscribed_apps → every app subscribed to the WABA and, per app, the alternate
// callback URL it set (null = app-dashboard default).
async function fetchWhatsAppSubscribedApps(wabaId, accessToken) {
  if (!wabaId || !accessToken) throw new GraphError('missing WABA id or access token');
  const url = new URL(
    `https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(wabaId)}/subscribed_apps`,
  );
  const { body } = await getGraphJson(url, accessToken, 'fetch WABA subscribed apps failed');
  const rows = Array.isArray(body.data) ? body.data : [];
  return rows.map((row) => {
    const app = row && row.whatsapp_business_api_data && typeof row.whatsapp_business_api_data === 'object'
      ? row.whatsapp_business_api_data
      : {};
    return {
      appId: app.id == null ? null : String(app.id),
      appName: app.name ? String(app.name) : null,
      overrideCallbackUri: row && row.override_callback_uri ? String(row.override_callback_uri) : null,
    };
  });
}

async function fetchWhatsAppWabaPhoneNumberIds(wabaId, accessToken) {
  if (!wabaId || !accessToken) throw new GraphError('missing WABA id or access token');
  const url = new URL(
    `https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(wabaId)}/phone_numbers`,
  );
  url.searchParams.set('fields', 'id');
  url.searchParams.set('limit', '100');
  const { body } = await getGraphJson(url, accessToken, 'fetch WABA phone numbers failed');
  return (Array.isArray(body.data) ? body.data : [])
    .map((row) => (row && row.id != null ? String(row.id) : null))
    .filter(Boolean);
}

async function subscribeWhatsAppBusinessAccount(wabaId, accessToken) {
  if (!wabaId || !accessToken) throw new GraphError('missing WABA id or access token');
  const url = `https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(wabaId)}/subscribed_apps`;
  await postGraphJson(url, accessToken);
  return true;
}

async function overrideWhatsAppWebhook({ wabaId, accessToken, callbackUrl, verifyToken }) {
  if (!wabaId || !accessToken || !callbackUrl || !verifyToken) {
    throw new GraphError('missing webhook override input');
  }
  const url = `https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(wabaId)}/subscribed_apps`;
  await postGraphJson(url, accessToken, {
    override_callback_uri: callbackUrl,
    verify_token: verifyToken,
  });
  return true;
}

async function registerWhatsAppPhone({ phoneNumberId, accessToken, pin }) {
  if (!phoneNumberId || !accessToken || !pin) throw new GraphError('missing phone registration input');
  const url = `https://graph.facebook.com/${waGraphVersion()}/${encodeURIComponent(phoneNumberId)}/register`;
  await postGraphJson(url, accessToken, {
    messaging_product: 'whatsapp',
    pin,
  });
  return true;
}

module.exports = {
  exchangeCodeForUserToken,
  exchangeEmbeddedSignupCode,
  exchangeLongLivedUserToken,
  exchangeInstagramBusinessCode,
  exchangeInstagramLongLivedToken,
  refreshInstagramLongLivedToken,
  fetchInstagramBusinessIdentity,
  fetchManagedPages,
  fetchTokenGranularScopes,
  derivePageTasks,
  fetchPageNode,
  fetchUserIdentity,
  fetchUserPermissions,
  fetchLead,
  subscribePageFields,
  subscribePageLeadgen,
  fetchSubscribedFields,
  fetchSocialUserProfile,
  fetchInstagramCommentActor,
  fetchConversationPage,
  fetchConversationMessages,
  fetchMessageDetails,
  INSTAGRAM_PAGE_SUBSCRIBED_FIELDS,
  INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
  subscribeInstagramFields,
  subscribeInstagramBusinessFields,
  unsubscribeAccount,
  sendFacebookMessage,
  replyFacebookComment,
  likeFacebookObject,
  sendInstagramMessage,
  reactInstagramMessage,
  replyInstagramComment,
  fetchWhatsAppPhoneNumber,
  fetchWhatsAppTokenApp,
  fetchWhatsAppSubscribedApps,
  fetchWhatsAppWabaPhoneNumberIds,
  subscribeWhatsAppBusinessAccount,
  overrideWhatsAppWebhook,
  registerWhatsAppPhone,
  isTokenError,
  GraphError,
};
