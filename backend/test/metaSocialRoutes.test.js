'use strict';

// Route-level Meta service tests. These drive the real Express router over HTTP so the
// production auth/RBAC/IP/scope middleware order, request validation, OAuth handoff, and
// outbound idempotency behavior are covered together. External Meta calls and Postgres are
// replaced with narrow in-memory fakes; no live tenant, database, or Meta account is touched.

const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');

const socialRouter = require('../src/routes/social');
const { signAccessToken } = require('../src/middleware/auth');
const { config } = require('../src/config');
const { adminPool, metaSessionPool } = require('../src/db');
const tenantSecurity = require('../src/services/tenantSecurity');
const channelConnections = require('../src/services/channelConnections');
const oauthStore = require('../src/services/facebookOAuthStore');
const metaGraph = require('../src/services/metaGraph');
const metaHistoryBackfill = require('../src/services/metaHistoryBackfill');
const metaWebhookSpool = require('../src/services/metaWebhookSpool');
const metaIngestHealth = require('../src/services/metaIngestHealth');
const metaPermissions = require('../src/services/metaPermissions');
const socialOutbound = require('../src/services/socialOutbound');
const socialEventSweeper = require('../src/jobs/socialEventSweeper');
const leadgenSweeper = require('../src/jobs/leadgenSweeper');
const realtime = require('../src/services/realtime');

const TENANT_A = '11111111-1111-4111-8111-111111111111';
const TENANT_B = '22222222-2222-4222-8222-222222222222';
const BRANCH_A = '33333333-3333-4333-8333-333333333333';
const USER_ADMIN = '44444444-4444-4444-8444-444444444444';
const USER_MANAGER = '55555555-5555-4555-8555-555555555555';
const USER_AGENT = '66666666-6666-4666-8666-666666666666';
const USER_HR_ONLY = '77777777-7777-4777-8777-777777777777';
const USER_OTHER = '88888888-8888-4888-8888-888888888888';
const THREAD_CROSS = '91111111-1111-4111-8111-111111111111';
const THREAD_PERMISSION = '92222222-2222-4222-8222-222222222222';
const THREAD_STALE = '93333333-3333-4333-8333-333333333333';
const THREAD_SEND = '94444444-4444-4444-8444-444444444444';
const THREAD_LIKE = '96666666-6666-4666-8666-666666666666';
const THREAD_READ = '98888888-8888-4888-8888-888888888888';
const MESSAGE_OLDER = '90000000-0000-4000-8000-000000000011';
const MESSAGE_NEWER = '90000000-0000-4000-8000-000000000012';
const CONNECTION_A = '90000000-0000-4000-8000-000000000001';

let server;
let baseUrl;
let savedConfig;

function token({
  userId = USER_ADMIN,
  tenantId = TENANT_A,
  branchId = null,
  role = 'admin',
} = {}) {
  return signAccessToken({
    id: userId,
    tenant_id: tenantId,
    branch_id: branchId,
    role,
    name: `Route ${role}`,
    email: `${userId}@meta-route.invalid`,
    token_version: 1,
  });
}

async function api(method, path, { accessToken, body, headers = {}, redirect = 'manual' } = {}) {
  const requestHeaders = { ...headers };
  if (accessToken) requestHeaders.authorization = `Bearer ${accessToken}`;
  if (body !== undefined) requestHeaders['content-type'] = 'application/json';
  const response = await fetch(`${baseUrl}${path}`, {
    method,
    headers: requestHeaders,
    body: body === undefined ? undefined : JSON.stringify(body),
    redirect,
  });
  const text = await response.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = text; }
  }
  return { status: response.status, json, headers: response.headers };
}

function mockInfrastructure(t, {
  ingestHealth = metaIngestHealth.emptyHealth(true),
  instagramIngestHealth = metaIngestHealth.emptyHealth(true),
  oauthTableReady = async () => true,
  retryFailed = async () => ({
    requeued: { lead: 0, social: 0, total: 0 },
    ingest_health: metaIngestHealth.emptyHealth(true),
  }),
} = {}) {
  t.mock.method(channelConnections, 'tableReady', async () => true);
  t.mock.method(oauthStore, 'tableReady', oauthTableReady);
  t.mock.method(socialEventSweeper, 'tableReady', async () => true);
  t.mock.method(leadgenSweeper, 'tableReady', async () => true);
  t.mock.method(metaWebhookSpool, 'tableReady', async () => true);
  t.mock.method(metaIngestHealth, 'getHealth', async (_tenantId, _queryable, options = {}) => (
    options.platform === 'instagram' ? instagramIngestHealth : ingestHealth
  ));
  t.mock.method(metaIngestHealth, 'retryFailed', retryFailed);
}

function mockCompletionAfterSave(t, {
  target,
  failPostSaveRead = false,
  failCleanup = false,
  failOauthReadinessAfterSave = false,
}) {
  let oauthReadinessCalls = 0;
  mockInfrastructure(t, {
    oauthTableReady: async () => {
      oauthReadinessCalls += 1;
      if (failOauthReadinessAfterSave && oauthReadinessCalls > 1) {
        throw new Error('oauth_readiness_private_failure');
      }
      return true;
    },
  });
  const instagram = target === 'instagram';
  const resultId = `${instagram ? 'ig' : 'fb'}_${'a'.repeat(40)}`;
  const page = {
    id: '33333',
    name: 'Completion Page',
    accessToken: 'page-token-not-returned',
    tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'],
    perms: instagram
      ? [
          ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
          ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
        ]
      : [...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS],
    instagram: instagram
      ? { id: '99999', username: 'completion_account' }
      : null,
  };
  const ready = {
    id: resultId,
    tenantId: TENANT_A,
    userId: USER_ADMIN,
    desiredPageId: page.id,
    pages: [page],
    metaUserRef: 'meta-user-ref-for-test',
    expiresAt: new Date(Date.now() + 60_000),
  };
  const state = {
    saved: false,
    sessionStatus: 'ready',
    upsertCalls: 0,
    releaseCalls: 0,
    cleanupCalls: 0,
    pruneCalls: 0,
    postSaveReadFailures: 0,
    crossPlatformReads: 0,
    savedCapabilities: {},
    currentStatus: 'active',
    pageTokenEnc: 'encrypted-not-returned',
    forcedNullReads: 0,
    forceClaimFailure: false,
    claimFailureStatus: null,
    resultExpiresAt: ready.expiresAt,
    get oauthReadinessCalls() {
      return oauthReadinessCalls;
    },
  };

  t.mock.method(oauthStore, 'pruneExpired', async () => {
    state.pruneCalls += 1;
  });
  t.mock.method(oauthStore, 'getReady', async (id) => (
    id === resultId && state.sessionStatus === 'ready' ? ready : null
  ));
  t.mock.method(oauthStore, 'getResultState', async (id) => (
    id === resultId && state.sessionStatus !== 'deleted'
      ? {
          ...ready,
          status: state.sessionStatus,
          expiresAt: state.resultExpiresAt,
        }
      : null
  ));
  t.mock.method(oauthStore, 'claimReady', async ({ id, tenantId, userId }) => {
    if (id !== resultId || tenantId !== TENANT_A || userId !== USER_ADMIN
        || state.sessionStatus !== 'ready') return null;
    if (state.forceClaimFailure) {
      if (state.claimFailureStatus) state.sessionStatus = state.claimFailureStatus;
      return null;
    }
    state.sessionStatus = 'processing';
    return ready;
  });
  t.mock.method(oauthStore, 'releaseClaim', async () => {
    state.releaseCalls += 1;
    state.sessionStatus = 'ready';
    return true;
  });
  t.mock.method(oauthStore, 'deleteClaimedSession', async () => {
    state.cleanupCalls += 1;
    if (failCleanup) throw new Error('oauth_cleanup_private_failure');
    state.sessionStatus = 'deleted';
    return true;
  });

  t.mock.method(metaSessionPool, 'connect', async () => ({
    async query(sql) {
      assert.match(String(sql), /pg_(?:try_advisory_lock|advisory_unlock)/);
      if (String(sql).includes('pg_advisory_unlock')) {
        return { rows: [{ pg_advisory_unlock: true }], rowCount: 1 };
      }
      return { rows: [{ locked: true }], rowCount: 1 };
    },
    release() {},
  }));

  let shouldFailRead = failPostSaveRead;
  t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
    assert.equal(tenantId, TENANT_A);
    if (platform !== target) {
      state.crossPlatformReads += 1;
      throw new Error('cross_platform_completion_read');
    }
    if (state.forcedNullReads > 0) {
      state.forcedNullReads -= 1;
      return null;
    }
    if (!state.saved) return null;
    if (shouldFailRead) {
      shouldFailRead = false;
      state.postSaveReadFailures += 1;
      throw new Error('post_save_status_read_private_failure');
    }
    return instagram
      ? {
          id: 'instagram-connection-id',
          platform: 'instagram',
          external_account_id: page.instagram.id,
          ig_business_id: page.instagram.id,
          ig_username: page.instagram.username,
          page_token_enc: state.pageTokenEnc,
          status: state.currentStatus,
          scopes: page.perms,
          subscribed_fields: [...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS],
          capabilities: {
            page_tasks: page.tasks,
            facebook_page_id: page.id,
            ...state.savedCapabilities,
          },
          last_error: null,
        }
      : {
          id: 'facebook-connection-id',
          platform: 'facebook',
          external_account_id: page.id,
          fb_page_id: page.id,
          fb_page_name: page.name,
          page_token_enc: state.pageTokenEnc,
          status: state.currentStatus,
          scopes: page.perms,
          subscribed_fields: [...socialRouter.FACEBOOK_SUBSCRIBED_FIELDS],
          capabilities: { page_tasks: page.tasks, ...state.savedCapabilities },
          last_error: null,
        };
  });

  const save = async (_tenantId, values) => {
    state.upsertCalls += 1;
    state.saved = true;
    state.savedCapabilities = { ...(values.capabilities || {}) };
    return { ok: true };
  };
  if (instagram) {
    t.mock.method(channelConnections, 'upsertInstagram', save);
    t.mock.method(channelConnections, 'updateInstagramReadiness', async () => ({ ok: true }));
  } else {
    t.mock.method(channelConnections, 'upsertFacebook', save);
    t.mock.method(channelConnections, 'updateFacebookReadiness', async () => ({ ok: true }));
  }
  t.mock.method(metaGraph, 'subscribePageFields', async () => true);
  t.mock.method(metaGraph, 'subscribeInstagramFields', async () => true);
  t.mock.method(metaGraph, 'fetchSubscribedFields', async () => (
    instagram
      ? [...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS]
      : [...socialRouter.FACEBOOK_SUBSCRIBED_FIELDS]
  ));
  t.mock.method(metaHistoryBackfill, 'scheduleConnection', async () => ({ scheduled: true }));

  return { resultId, state };
}

function readyFacebookThread(id, accountId = '12345') {
  return {
    id,
    platform: 'facebook',
    channel_kind: 'comment',
    external_thread_key: `facebook:comment:${id}`,
    context: { account_external_id: accountId, reply_supported: true },
    external_user_id: 'PSID-ROUTE-1',
    last_inbound_at: new Date().toISOString(),
    external_account_id: accountId,
    connection_status: 'active',
    // Comment moderation is withheld from the requested scope set pending App
    // Review, but the reply/like machinery it gates is unchanged. Grant the
    // withheld scopes here so these route tests keep covering that machinery
    // instead of stopping at the permission gate.
    connection_scopes: [
      ...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS,
      ...socialRouter.FACEBOOK_WITHHELD_COMMENT_SCOPES,
    ],
    connection_subscribed_fields: socialRouter.FACEBOOK_SUBSCRIBED_FIELDS,
    connection_capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
    connection_last_error: null,
    connection_token_set: true,
    has_comment_target: true,
    has_message_target: false,
  };
}

function readyInstagramDmThread(id, accountId = '17841000') {
  return {
    id,
    platform: 'instagram',
    channel_kind: 'dm',
    external_thread_key: `instagram:dm:${id}`,
    context: { account_external_id: accountId, messaging_surface: true },
    external_user_id: 'IGSID-ROUTE-1',
    last_inbound_at: new Date().toISOString(),
    external_account_id: accountId,
    connection_status: 'active',
    connection_scopes: [
      ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
      ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
    ],
    connection_subscribed_fields: [...metaGraph.INSTAGRAM_PAGE_SUBSCRIBED_FIELDS],
    connection_capabilities: {
      page_tasks: ['MESSAGING', 'MODERATE'],
      instagram_auth_variant: 'facebook_page',
      facebook_page_id: 'PAGE-ROUTE-77',
    },
    connection_last_error: null,
    connection_token_set: true,
    has_comment_target: false,
    has_message_target: true,
  };
}

async function exerciseCode190Reply(t, {
  idempotencyKey,
  statusResult = null,
  statusError = null,
}) {
  t.mock.method(socialEventSweeper, 'tableReady', async () => true);
  const accountId = '36666';
  t.mock.method(adminPool, 'query', async (sql, params = []) => {
    if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
      assert.deepEqual(params, [TENANT_A, THREAD_SEND]);
      return { rows: [readyFacebookThread(THREAD_SEND, accountId)], rowCount: 1 };
    }
    if (sql.includes('SELECT external_message_id,parent_external_id,id')) {
      assert.deepEqual(params, [
        TENANT_A, THREAD_SEND, ['comment', 'mention'], MESSAGE_OLDER,
      ]);
      return {
        rows: [{
          id: MESSAGE_OLDER,
          external_message_id: 'facebook-comment-expired-token',
          parent_external_id: null,
        }],
        rowCount: 1,
      };
    }
    throw new Error(`unexpected token-expiry route query: ${sql}`);
  });

  const opaqueGeneration = 'opaque-process-local-token-generation';
  t.mock.method(channelConnections, 'resolveByAccount', async (platform, externalId) => {
    assert.equal(platform, 'facebook');
    assert.equal(externalId, accountId);
    return {
      tenantId: TENANT_A,
      connectionId: CONNECTION_A,
      platform,
      externalAccountId: externalId,
      pageToken: 'provider-token-used-by-in-flight-request',
      tokenGeneration: opaqueGeneration,
      status: 'active',
    };
  });
  t.mock.method(socialOutbound, 'inspect', async () => null);
  let requestPayload = null;
  t.mock.method(socialOutbound, 'claim', async (input) => {
    requestPayload = input.requestPayload;
    return {
      kind: 'execute',
      operation: {
        id: '98888888-8888-4888-8888-888888888888',
        tenant_id: input.tenantId,
        thread_id: input.threadId,
        request_payload: input.requestPayload,
        request_hash: input.requestHash,
      },
    };
  });
  t.mock.method(metaGraph, 'replyFacebookComment', async () => {
    throw new metaGraph.GraphError('Meta access token expired', {
      status: 400,
      code: 190,
    });
  });
  let statusMutation = null;
  t.mock.method(channelConnections, 'markStatusByAccount', async (...args) => {
    statusMutation = args;
    if (statusError) throw statusError;
    return statusResult;
  });
  let rejectedInput = null;
  let retryableInput = null;
  t.mock.method(socialOutbound, 'markRejected', async (input) => {
    rejectedInput = input;
    return { status: 'rejected' };
  });
  t.mock.method(socialOutbound, 'markRetryableTokenFailure', async (input) => {
    retryableInput = input;
    return { status: 'rejected', last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE };
  });

  const response = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
    accessToken: token({ role: 'super_admin' }),
    headers: { 'Idempotency-Key': idempotencyKey },
    body: { text: 'Will receive code 190', target_message_id: MESSAGE_OLDER },
  });
  return {
    response,
    statusMutation,
    rejectedInput,
    retryableInput,
    requestPayload,
    opaqueGeneration,
    accountId,
  };
}

before(async () => {
  savedConfig = {
    apiBaseUrl: config.apiBaseUrl,
    appBaseUrl: config.appBaseUrl,
    dbEncryptionKey: config.dbEncryptionKey,
    meta: { ...config.meta },
  };
  config.apiBaseUrl = 'https://api.meta-route.invalid';
  config.appBaseUrl = 'https://app.meta-route.invalid';
  config.dbEncryptionKey = '11'.repeat(32);
  Object.assign(config.meta, {
    appId: 'route-app-id',
    appSecret: 'route-app-secret',
    verifyToken: 'route-verify-token',
    loginConfigId: null,
    facebookLoginConfigId: null,
    instagramLoginConfigId: null,
    graphApiVersion: 'v26.0',
    publicTrafficApproved: false,
    oauthScopes: [...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS],
    facebookOauthScopes: [...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS],
    instagramOauthScopes: [
      ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
      ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
    ],
  });

  // Exercise ipGate without consulting a real tenant-security row.
  mock.method(tenantSecurity, 'getSecurity', async () => ({ ipAllowlist: [] }));
  mock.method(tenantSecurity, 'ipAllowed', () => true);

  const app = express();
  app.disable('x-powered-by');
  app.use(express.json());
  app.use('/v1/social', socialRouter);
  app.use((error, req, res, next) => { // eslint-disable-line no-unused-vars
    res.status(500).json({ error: error.message || 'test_route_error' });
  });
  await new Promise((resolve) => { server = app.listen(0, '127.0.0.1', resolve); });
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
  } finally {
    config.apiBaseUrl = savedConfig.apiBaseUrl;
    config.appBaseUrl = savedConfig.appBaseUrl;
    config.dbEncryptionKey = savedConfig.dbEncryptionKey;
    Object.assign(config.meta, savedConfig.meta);
    mock.restoreAll();
  }
});

describe('Meta OAuth route handoff and ownership', { concurrency: 1 }, () => {
  it('rejects cross-channel completion results before any connection or OAuth-store read', async (t) => {
    let connectionReads = 0;
    let oauthReads = 0;
    t.mock.method(channelConnections, 'getForTenant', async () => {
      connectionReads += 1;
      return null;
    });
    t.mock.method(oauthStore, 'pruneExpired', async () => {
      oauthReads += 1;
    });

    const facebookResultOnInstagram = await api(
      'POST',
      '/v1/social/instagram/oauth/complete',
      {
        accessToken: token(),
        body: { result_id: `fb_${'a'.repeat(40)}` },
      },
    );
    const instagramResultOnFacebook = await api(
      'POST',
      '/v1/social/facebook/oauth/complete',
      {
        accessToken: token(),
        body: { result_id: `ig_${'b'.repeat(40)}` },
      },
    );

    assert.equal(facebookResultOnInstagram.status, 400);
    assert.equal(facebookResultOnInstagram.json.error, 'invalid_oauth_target');
    assert.equal(instagramResultOnFacebook.status, 400);
    assert.equal(instagramResultOnFacebook.json.error, 'invalid_oauth_target');
    assert.equal(connectionReads, 0);
    assert.equal(oauthReads, 0);
  });

  it('keeps setup admin-only and creates an owner-bound Meta OAuth state', async (t) => {
    mockInfrastructure(t);
    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    let created = null;
    t.mock.method(oauthStore, 'createStarted', async (value) => { created = value; });

    const noToken = await api('POST', '/v1/social/facebook/oauth/start', { body: {} });
    assert.equal(noToken.status, 401);
    assert.equal(noToken.json.error, 'missing_token');

    const denied = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token({ userId: USER_AGENT, role: 'user' }),
      body: {},
    });
    assert.equal(denied.status, 403);
    assert.equal(denied.json.error, 'forbidden');
    assert.equal(created, null, 'non-admin request must not create an OAuth state');

    const allowed = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(),
      body: { page_id: '12345' },
    });
    assert.equal(allowed.status, 200, JSON.stringify(allowed.json));
    assert.ok(created);
    assert.equal(created.tenantId, TENANT_A);
    assert.equal(created.userId, USER_ADMIN);
    assert.equal(created.desiredPageId, '12345');
    assert.ok(created.expiresAt > new Date());
    const authUrl = new URL(allowed.json.auth_url);
    assert.equal(authUrl.origin, 'https://www.facebook.com');
    assert.equal(authUrl.searchParams.get('state'), created.id);
    assert.equal(authUrl.searchParams.get('redirect_uri'), allowed.json.redirect_uri);
    assert.match(authUrl.searchParams.get('scope'), /leads_retrieval/);
  });

  it('starts and completes page-less Instagram Business Login without Page discovery', async (t) => {
    mockInfrastructure(t);
    const previous = {
      appId: config.meta.instagramAppId,
      appSecret: config.meta.instagramAppSecret,
      scopes: config.meta.instagramBusinessOauthScopes,
    };
    Object.assign(config.meta, {
      instagramAppId: 'instagram-app-id',
      instagramAppSecret: 'instagram-app-secret',
      instagramBusinessOauthScopes: [...metaPermissions.INSTAGRAM_BUSINESS_OAUTH_SCOPES],
    });
    let session = null;
    let readyBundle = null;
    let pageDiscoveryCalls = 0;
    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    t.mock.method(oauthStore, 'createStarted', async (value) => { session = value; });
    t.mock.method(oauthStore, 'getStarted', async (id) => (id === session?.id ? session : null));
    t.mock.method(oauthStore, 'markReady', async (value) => {
      readyBundle = value;
      session = {
        ...session,
        status: 'ready',
        pages: value.pages,
        metaUserRef: value.metaUserRef,
        expiresAt: value.expiresAt,
      };
      return value.id === session?.id;
    });
    t.mock.method(oauthStore, 'getReady', async (id) => (
      id === session?.id && session.status === 'ready' ? session : null
    ));
    t.mock.method(oauthStore, 'getResultState', async (id) => (
      id === session?.id ? session : null
    ));
    t.mock.method(oauthStore, 'claimReady', async ({ id, tenantId, userId }) => {
      if (id !== session?.id || tenantId !== TENANT_A || userId !== USER_ADMIN
          || session.status !== 'ready') return null;
      session.status = 'processing';
      return session;
    });
    t.mock.method(oauthStore, 'releaseClaim', async () => false);
    t.mock.method(oauthStore, 'deleteClaimedSession', async () => {
      session = null;
      return true;
    });
    t.mock.method(metaGraph, 'exchangeInstagramBusinessCode', async ({ code, redirectUri }) => {
      assert.equal(code, 'instagram-code');
      assert.equal(redirectUri, 'https://api.meta-route.invalid/v1/social/instagram/oauth/callback');
      return {
        accessToken: 'short-ig-token',
        userId: '1234567890',
        permissions: [...config.meta.instagramBusinessOauthScopes],
      };
    });
    t.mock.method(metaGraph, 'exchangeInstagramLongLivedToken', async (tokenValue) => {
      assert.equal(tokenValue, 'short-ig-token');
      return { accessToken: 'long-ig-token', expiresIn: 5184000 };
    });
    t.mock.method(metaGraph, 'fetchInstagramBusinessIdentity', async (tokenValue) => {
      assert.equal(tokenValue, 'long-ig-token');
      return {
        id: '1234567890',
        userId: '9988776655',
        username: 'page_less_demo',
        name: 'Page-less Demo',
        accountType: 'BUSINESS',
        profilePictureUrl: null,
      };
    });
    t.mock.method(metaGraph, 'fetchManagedPages', async () => {
      pageDiscoveryCalls += 1;
      return [];
    });
    t.mock.method(metaGraph, 'fetchSubscribedFields', async (_id, _token, options) => {
      assert.equal(options?.authVariant, 'instagram_business');
      // The direct edge exposes no per-app field readback; the connect flow
      // must supply the required set as the verification fallback.
      assert.deepEqual(options?.fallbackFields, ['comments', 'messages']);
      return ['comments', 'messages'];
    });
    t.mock.method(metaGraph, 'subscribeInstagramBusinessFields', async (id, accessToken, fields) => {
      assert.equal(id, '9988776655');
      assert.equal(accessToken, 'long-ig-token');
      assert.deepEqual(fields, ['comments', 'messages']);
      return true;
    });
    t.mock.method(metaHistoryBackfill, 'scheduleConnection', async (values) => {
      assert.equal(values.authVariant, 'instagram_business');
      assert.equal(values.facebookPageId, null);
      return { scheduled: true };
    });
    t.mock.method(metaSessionPool, 'connect', async () => ({
      async query(sql) {
        assert.match(String(sql), /pg_(?:try_advisory_lock|advisory_unlock)/);
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: true }], rowCount: 1 };
        }
        return { rows: [{ locked: true }], rowCount: 1 };
      },
      release() {},
    }));
    let savedConnection = null;
    t.mock.method(channelConnections, 'getForTenant', async (_tenantId, platform) => {
      assert.equal(platform, 'instagram');
      return savedConnection;
    });
    t.mock.method(channelConnections, 'upsertInstagram', async (_tenantId, values) => {
      savedConnection = {
        id: CONNECTION_A,
        platform: 'instagram',
        external_account_id: values.businessId,
        ig_business_id: values.businessId,
        ig_username: values.username,
        page_token_enc: 'encrypted-not-returned',
        status: 'active',
        scopes: values.scopes,
        subscribed_fields: [],
        capabilities: values.capabilities,
        last_error: null,
      };
      return { ok: true };
    });
    t.mock.method(channelConnections, 'updateInstagramReadiness', async (_tenantId, _id, values) => {
      savedConnection.subscribed_fields = values.subscribedFields;
      savedConnection.last_error = values.lastError;
    });
    try {
      const started = await api('POST', '/v1/social/instagram/oauth/start', {
        accessToken: token(),
        body: { login_method: 'instagram_business' },
      });
      assert.equal(started.status, 200, JSON.stringify(started.json));
      const authUrl = new URL(started.json.auth_url);
      assert.equal(authUrl.origin, 'https://www.instagram.com');
      assert.match(session.id, /^ig_business_/);
      assert.equal(authUrl.searchParams.get('config_id'), null);
      assert.equal(authUrl.searchParams.get('enable_fb_login'), 'false');
      assert.equal(authUrl.searchParams.get('force_reauth'), 'true');
      assert.deepEqual(
        authUrl.searchParams.get('scope').split(','),
        [...metaPermissions.INSTAGRAM_BUSINESS_OAUTH_SCOPES],
      );
      assert.equal(started.json.login_method, 'instagram_business');

      const wrongCallback = await api(
        'GET',
        `/v1/social/facebook/oauth/callback?code=instagram-code&state=${encodeURIComponent(session.id)}`,
      );
      assert.equal(wrongCallback.status, 302);
      assert.match(wrongCallback.headers.get('location'), /ig_oauth_error=invalid_oauth_target/);

      const callback = await api(
        'GET',
        `/v1/social/instagram/oauth/callback?code=instagram-code&state=${encodeURIComponent(session.id)}`,
      );
      assert.equal(callback.status, 302);
      assert.match(callback.headers.get('location'), /ig_oauth=ig_business_/);
      assert.equal(pageDiscoveryCalls, 0);
      assert.equal(readyBundle.pages.length, 1);
      const account = readyBundle.pages[0];
      assert.equal(account.id, '9988776655');
      assert.equal(account.instagramProfileId, '1234567890');
      assert.equal(account.authVariant, 'instagram_business');
      assert.equal(account.accessToken, 'long-ig-token');
      assert.deepEqual(account.tasks, []);

      const completed = await api('POST', '/v1/social/instagram/oauth/complete', {
        accessToken: token(),
        body: { result_id: readyBundle.id },
      });
      assert.equal(completed.status, 200, JSON.stringify(completed.json));
      assert.equal(completed.json.needs_page_selection, undefined);
      assert.equal(completed.json.instagram.connection_method, 'instagram_business');
      assert.equal(completed.json.instagram.requires_facebook_page, false);
      assert.deepEqual(completed.json.instagram.required_page_permissions, []);
      assert.deepEqual(completed.json.instagram.required_page_tasks, []);
      assert.deepEqual(
        completed.json.instagram.required_permissions,
        [...socialRouter.INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS],
      );
      assert.equal(completed.json.instagram.operations_ready, true);
    } finally {
      config.meta.instagramAppId = previous.appId;
      config.meta.instagramAppSecret = previous.appSecret;
      config.meta.instagramBusinessOauthScopes = previous.scopes;
    }
  });

  it('keeps Facebook and Instagram status isolated and redacts provider errors', async (t) => {
    mockInfrastructure(t);
    const reads = [];
    const facebookProviderError = 'facebook-provider-secret access_token=fb-private-token';
    const instagramProviderError = 'instagram-provider-secret access_token=ig-private-token';
    t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      reads.push(platform);
      if (platform === 'instagram') {
        return {
          platform,
          status: 'active',
          external_account_id: '654321',
          ig_business_id: '654321',
          ig_username: 'isolated_account',
          page_token_enc: 'encrypted-not-returned',
          scopes: [
            ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
            ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
          ],
          subscribed_fields: [...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS],
          capabilities: { page_tasks: [...socialRouter.INSTAGRAM_REQUIRED_PAGE_TASKS] },
          last_error: instagramProviderError,
        };
      }
      assert.equal(platform, 'facebook');
      return {
        platform,
        status: 'active',
        external_account_id: '123456',
        fb_page_id: '123456',
        fb_page_name: 'Isolated Facebook Page',
        page_token_enc: 'encrypted-not-returned',
        scopes: [...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS],
        subscribed_fields: [...socialRouter.FACEBOOK_SUBSCRIBED_FIELDS],
        capabilities: { page_tasks: [...socialRouter.FACEBOOK_REQUIRED_PAGE_TASKS] },
        last_error: facebookProviderError,
      };
    });

    const facebook = await api('GET', '/v1/social/facebook', { accessToken: token() });
    assert.equal(facebook.status, 200, JSON.stringify(facebook.json));
    assert.equal(facebook.json.facebook.page_id, '123456');
    assert.equal(Object.hasOwn(facebook.json, 'instagram'), false);
    assert.equal(Object.hasOwn(facebook.json.facebook, 'instagram'), false);
    assert.equal(facebook.json.facebook.last_error, 'connection_attention_required');
    assert.doesNotMatch(JSON.stringify(facebook.json), /facebook-provider-secret|fb-private-token/);

    const instagram = await api('GET', '/v1/social/instagram', { accessToken: token() });
    assert.equal(instagram.status, 200, JSON.stringify(instagram.json));
    assert.equal(instagram.json.instagram.business_id, '654321');
    assert.equal(Object.hasOwn(instagram.json, 'facebook'), false);
    assert.equal(instagram.json.instagram.last_error, 'connection_attention_required');
    assert.doesNotMatch(JSON.stringify(instagram.json), /instagram-provider-secret|ig-private-token/);
    assert.deepEqual(reads, ['facebook', 'instagram']);
  });

  it('forces platform-specific start and retry endpoints without body selectors', async (t) => {
    const retriedPlatforms = [];
    mockInfrastructure(t, {
      retryFailed: async (tenantId, _pool, options = {}) => {
        assert.equal(tenantId, TENANT_A);
        retriedPlatforms.push(options.platform);
        return {
          platform: options.platform,
          requeued: { lead: 0, social: 0, total: 0 },
          ingest_health: metaIngestHealth.emptyHealth(true),
        };
      },
    });
    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    const created = [];
    t.mock.method(oauthStore, 'createStarted', async (value) => { created.push(value); });

    const savedFacebookConfigId = config.meta.facebookLoginConfigId;
    const savedInstagramConfigId = config.meta.instagramLoginConfigId;
    config.meta.facebookLoginConfigId = 'facebook-reviewed-config';
    config.meta.instagramLoginConfigId = 'instagram-reviewed-config';
    try {
      const facebookStart = await api('POST', '/v1/social/facebook/oauth/start', {
        accessToken: token(), body: {},
      });
      assert.equal(facebookStart.status, 200, JSON.stringify(facebookStart.json));
      assert.equal(facebookStart.json.platform, 'facebook');
      const facebookUrl = new URL(facebookStart.json.auth_url);
      assert.equal(facebookUrl.searchParams.get('config_id'), 'facebook-reviewed-config');
      assert.match(facebookUrl.searchParams.get('state'), /^fb_/);

      const instagramStart = await api('POST', '/v1/social/instagram/oauth/start', {
        accessToken: token(), body: {},
      });
      assert.equal(instagramStart.status, 200, JSON.stringify(instagramStart.json));
      assert.equal(instagramStart.json.platform, 'instagram');
      const instagramUrl = new URL(instagramStart.json.auth_url);
      assert.equal(instagramUrl.searchParams.get('config_id'), 'instagram-reviewed-config');
      assert.match(instagramUrl.searchParams.get('state'), /^ig_/);
      assert.deepEqual(
        created.map(({ id }) => id),
        [facebookUrl.searchParams.get('state'), instagramUrl.searchParams.get('state')],
      );

      const facebookRetry = await api('POST', '/v1/social/facebook/retry-failed', {
        accessToken: token(), body: {},
      });
      assert.equal(facebookRetry.status, 200, JSON.stringify(facebookRetry.json));
      assert.equal(facebookRetry.json.platform, 'facebook');

      const instagramRetry = await api('POST', '/v1/social/instagram/retry-failed', {
        accessToken: token(), body: {},
      });
      assert.equal(instagramRetry.status, 200, JSON.stringify(instagramRetry.json));
      assert.equal(instagramRetry.json.platform, 'instagram');
      assert.deepEqual(retriedPlatforms, ['facebook', 'instagram']);
    } finally {
      config.meta.facebookLoginConfigId = savedFacebookConfigId;
      config.meta.instagramLoginConfigId = savedInstagramConfigId;
    }
  });

  it('GET exposes missing encryption and blocks Meta readiness', async (t) => {
    mockInfrastructure(t);
    t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      if (platform === 'instagram') {
        return {
          status: 'active',
          ig_business_id: '654321',
          page_token_enc: 'encrypted-not-returned',
          scopes: socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
          subscribed_fields: socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS,
          last_error: null,
        };
      }
      return {
        status: 'active',
        fb_page_id: '123456',
        fb_page_name: 'Encryption Test Page',
        page_token_enc: 'encrypted-not-returned',
        scopes: socialRouter.FACEBOOK_REQUIRED_PERMISSIONS,
        subscribed_fields: socialRouter.FACEBOOK_SUBSCRIBED_FIELDS,
        capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
        last_error: null,
      };
    });

    const savedKey = config.dbEncryptionKey;
    config.dbEncryptionKey = null;
    try {
      const response = await api('GET', '/v1/social/facebook', {
        accessToken: token(),
      });
      const instagramResponse = await api('GET', '/v1/social/instagram', {
        accessToken: token(),
      });

      assert.equal(response.status, 200, JSON.stringify(response.json));
      assert.equal(response.json.facebook.encryption_ready, false);
      assert.equal(response.json.facebook.operations_ready, false);
      assert.equal(response.json.facebook.production_ready, false);
      assert.equal(Object.hasOwn(response.json, 'instagram'), false);
      assert.equal(Object.hasOwn(response.json.facebook, 'page_token'), false);
      assert.equal(instagramResponse.status, 200, JSON.stringify(instagramResponse.json));
      assert.equal(instagramResponse.json.instagram.encryption_ready, false);
      assert.equal(instagramResponse.json.instagram.operations_ready, false);
      assert.equal(instagramResponse.json.instagram.production_ready, false);
      assert.equal(Object.hasOwn(instagramResponse.json, 'facebook'), false);
      assert.equal(Object.hasOwn(instagramResponse.json.instagram, 'page_token'), false);
    } finally {
      config.dbEncryptionKey = savedKey;
    }
  });

  it('requires separate Login for Business configurations per channel', async (t) => {
    mockInfrastructure(t);
    const facebookRow = {
      platform: 'facebook',
      status: 'active',
      external_account_id: '123456',
      fb_page_id: '123456',
      page_token_enc: 'encrypted-not-returned',
      scopes: socialRouter.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: socialRouter.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
      last_error: null,
    };
    const instagramRow = {
      platform: 'instagram',
      status: 'active',
      external_account_id: '654321',
      ig_business_id: '654321',
      page_token_enc: 'encrypted-not-returned',
      scopes: [
        ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
        ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
      ],
      subscribed_fields: socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: [...socialRouter.INSTAGRAM_REQUIRED_PAGE_TASKS] },
      last_error: null,
    };
    t.mock.method(channelConnections, 'getForTenant', async (_tenantId, platform) => (
      platform === 'instagram' ? instagramRow : facebookRow
    ));
    const statuses = async () => {
      const [facebook, instagram] = await Promise.all([
        api('GET', '/v1/social/facebook', { accessToken: token() }),
        api('GET', '/v1/social/instagram', { accessToken: token() }),
      ]);
      assert.equal(facebook.status, 200, JSON.stringify(facebook.json));
      assert.equal(instagram.status, 200, JSON.stringify(instagram.json));
      return { facebook: facebook.json.facebook, instagram: instagram.json.instagram };
    };
    const savedFacebookConfigId = config.meta.facebookLoginConfigId;
    const savedLegacyConfigId = config.meta.loginConfigId;
    const savedInstagramConfigId = config.meta.instagramLoginConfigId;
    const savedPublicTraffic = config.meta.publicTrafficApproved;
    const savedIsProd = config.isProd;
    config.meta.facebookLoginConfigId = null;
    config.meta.loginConfigId = null;
    config.meta.instagramLoginConfigId = null;
    config.meta.publicTrafficApproved = true;
    try {
      let shaped = await statuses();
      assert.equal(shaped.facebook.operations_ready, true);
      assert.equal(shaped.instagram.operations_ready, true);
      assert.equal(shaped.facebook.business_login_configured, false);
      assert.equal(shaped.instagram.business_login_configured, false);
      assert.equal(shaped.facebook.production_ready, false);
      assert.equal(shaped.instagram.production_ready, false);

      config.meta.facebookLoginConfigId = 'reviewed-facebook-config';
      shaped = await statuses();
      assert.equal(shaped.facebook.production_ready, true);
      assert.equal(shaped.instagram.production_ready, false);

      config.meta.instagramLoginConfigId = 'reviewed-instagram-config';
      shaped = await statuses();
      assert.equal(shaped.facebook.production_ready, true);
      assert.equal(shaped.instagram.production_ready, true);

      config.meta.instagramLoginConfigId = ' reviewed-facebook-config ';
      shaped = await statuses();
      assert.equal(shaped.facebook.business_login_configured, false);
      assert.equal(shaped.instagram.business_login_configured, false);
      assert.equal(shaped.facebook.production_ready, false);
      assert.equal(shaped.instagram.production_ready, false);
      config.isProd = true;
      const duplicateFacebookStart = await api(
        'POST', '/v1/social/facebook/oauth/start', { accessToken: token(), body: {} },
      );
      const duplicateInstagramStart = await api(
        'POST', '/v1/social/instagram/oauth/start', { accessToken: token(), body: {} },
      );
      assert.equal(duplicateFacebookStart.status, 503);
      assert.equal(
        duplicateFacebookStart.json.error,
        'meta_business_login_configs_not_distinct',
      );
      assert.equal(duplicateInstagramStart.status, 503);
      assert.equal(
        duplicateInstagramStart.json.error,
        'meta_business_login_configs_not_distinct',
      );
    } finally {
      config.meta.facebookLoginConfigId = savedFacebookConfigId;
      config.meta.loginConfigId = savedLegacyConfigId;
      config.meta.instagramLoginConfigId = savedInstagramConfigId;
      config.meta.publicTrafficApproved = savedPublicTraffic;
      config.isProd = savedIsProd;
    }
  });

  it('blocks a new Meta OAuth handoff when a required queue worker is disabled', async (t) => {
    mockInfrastructure(t);
    const saved = config.socialInbox.sweeperEnabled;
    config.socialInbox.sweeperEnabled = false;
    try {
      const response = await api('POST', '/v1/social/facebook/oauth/start', {
        accessToken: token(), body: {},
      });
      assert.equal(response.status, 503, JSON.stringify(response.json));
      assert.equal(response.json.error, 'meta_workers_disabled');
      assert.deepEqual(response.json.missing_workers, ['social_inbox']);
    } finally {
      config.socialInbox.sweeperEnabled = saved;
    }
  });

  it('exposes sanitized ingest health and keeps failed-row retry admin-only', async (t) => {
    const ingestHealth = {
      available: true,
      needs_action: true,
      lead: { pending: 2, retrying: 1, blocked: 1, failed: 0, retryable: 0 },
      social: { pending: 0, retrying: 0, blocked: 0, failed: 2, retryable: 2 },
      total: { pending: 2, retrying: 1, blocked: 1, failed: 2, retryable: 2 },
    };
    const retryPlatforms = [];
    mockInfrastructure(t, {
      ingestHealth,
      retryFailed: async (tenantId, _pool, options = {}) => {
        retryPlatforms.push(options.platform);
        assert.equal(tenantId, TENANT_A);
        return {
          requeued: { lead: 0, social: 2, total: 2 },
          ingest_health: {
            ...metaIngestHealth.emptyHealth(true),
            lead: { pending: 2, retrying: 1, blocked: 0, failed: 0, retryable: 0 },
            social: { pending: 2, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
            total: { pending: 4, retrying: 1, blocked: 0, failed: 0, retryable: 0 },
          },
        };
      },
    });
    t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      if (platform === 'instagram') {
        return {
          status: 'active',
          ig_business_id: '654321',
          page_token_enc: 'encrypted-not-returned',
          scopes: socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
          subscribed_fields: socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS,
          capabilities: {},
          last_error: null,
        };
      }
      return {
        status: 'active',
        fb_page_id: '123456',
        fb_page_name: 'Ingest Health Page',
        page_token_enc: 'encrypted-not-returned',
        scopes: socialRouter.FACEBOOK_REQUIRED_PERMISSIONS,
        subscribed_fields: socialRouter.FACEBOOK_SUBSCRIBED_FIELDS,
        capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
        last_error: null,
      };
    });

    const savedPublicTraffic = config.meta.publicTrafficApproved;
    config.meta.publicTrafficApproved = true;
    try {
      const status = await api('GET', '/v1/social/facebook', {
        accessToken: token(),
      });
      assert.equal(status.status, 200, JSON.stringify(status.json));
      assert.deepEqual(status.json.facebook.ingest_health, ingestHealth);
      assert.equal(status.json.facebook.operations_ready, false);
      assert.equal(status.json.facebook.production_ready, false);
      assert.equal(Object.hasOwn(status.json.facebook, 'instagram'), false);
      assert.equal(JSON.stringify(status.json.facebook.ingest_health).includes('last_error'), false);

      const instagramStatus = await api('GET', '/v1/social/instagram', {
        accessToken: token(),
      });
      assert.equal(instagramStatus.status, 200, JSON.stringify(instagramStatus.json));
      assert.equal(instagramStatus.json.instagram.ingest_health.needs_action, false);
      assert.equal(Object.hasOwn(instagramStatus.json, 'facebook'), false);

      const denied = await api('POST', '/v1/social/facebook/retry-failed', {
        accessToken: token({ userId: USER_AGENT, role: 'user' }),
        body: {},
      });
      assert.equal(denied.status, 403);
      assert.equal(retryPlatforms.length, 0);

      const selectorRejected = await api('POST', '/v1/social/facebook/retry-failed', {
        accessToken: token(),
        body: { connection_id: 'do-not-accept-client-routing' },
      });
      assert.equal(selectorRejected.status, 400);
      assert.equal(retryPlatforms.length, 0);

      const retried = await api('POST', '/v1/social/facebook/retry-failed', {
        accessToken: token(),
        body: {},
      });
      assert.equal(retried.status, 200, JSON.stringify(retried.json));
      assert.deepEqual(retried.json.requeued, { lead: 0, social: 2, total: 2 });
      assert.equal(retried.json.ingest_health.needs_action, false);
      assert.deepEqual(retryPlatforms, ['facebook']);

      const instagramRetried = await api('POST', '/v1/social/instagram/retry-failed', {
        accessToken: token(),
        body: {},
      });
      assert.equal(instagramRetried.status, 200, JSON.stringify(instagramRetried.json));
      assert.deepEqual(retryPlatforms, ['facebook', 'instagram']);
    } finally {
      config.meta.publicTrafficApproved = savedPublicTraffic;
    }
  });

  it('treats the AI inbound jobs migration as a hard Meta dependency', async (t) => {
    t.mock.method(channelConnections, 'tableReady', async () => true);
    t.mock.method(oauthStore, 'tableReady', async () => true);
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(leadgenSweeper, 'tableReady', async () => false);
    t.mock.method(metaWebhookSpool, 'tableReady', async () => true);
    t.mock.method(channelConnections, 'getForTenant', async () => null);

    const status = await api('GET', '/v1/social/facebook', {
      accessToken: token(),
    });
    assert.equal(status.status, 200, JSON.stringify(status.json));
    assert.equal(status.json.not_migrated, true);
    assert.equal(status.json.facebook.deployment_ready, false);
    assert.equal(status.json.facebook.operations_ready, false);
    assert.equal(status.json.facebook.ingest_health.available, false);
    assert.deepEqual(status.json.missing_migrations, ['migrate-ai-inbound-jobs.sql']);

    const start = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(),
      body: {},
    });
    assert.equal(start.status, 503, JSON.stringify(start.json));
    assert.equal(start.json.error, 'not_migrated');
    assert.deepEqual(start.json.missing_migrations, ['migrate-ai-inbound-jobs.sql']);

    const retry = await api('POST', '/v1/social/facebook/retry-failed', {
      accessToken: token(),
      body: {},
    });
    assert.equal(retry.status, 503, JSON.stringify(retry.json));
    assert.equal(retry.json.error, 'not_migrated');
    assert.deepEqual(retry.json.missing_migrations, ['migrate-ai-inbound-jobs.sql']);
  });

  it('keeps Instagram ready when the Facebook leadgen table and worker are unavailable', async (t) => {
    t.mock.method(channelConnections, 'tableReady', async () => true);
    t.mock.method(oauthStore, 'tableReady', async () => true);
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(leadgenSweeper, 'tableReady', async () => {
      throw new Error('instagram_must_not_probe_facebook_leadgen');
    });
    t.mock.method(metaWebhookSpool, 'tableReady', async () => true);
    t.mock.method(metaIngestHealth, 'getHealth', async (tenantId, _pool, options = {}) => {
      assert.equal(tenantId, TENANT_A);
      assert.equal(options.platform, 'instagram');
      return metaIngestHealth.emptyHealth(true);
    });
    const retryPlatforms = [];
    t.mock.method(metaIngestHealth, 'retryFailed', async (tenantId, _pool, options = {}) => {
      assert.equal(tenantId, TENANT_A);
      retryPlatforms.push(options.platform);
      return {
        requeued: { lead: 0, social: 0, total: 0 },
        ingest_health: metaIngestHealth.emptyHealth(true),
      };
    });
    const reads = [];
    t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      reads.push(platform);
      assert.equal(platform, 'instagram');
      return {
        platform: 'instagram',
        status: 'active',
        external_account_id: '654321',
        ig_business_id: '654321',
        ig_username: 'leadgen_independent',
        page_token_enc: 'encrypted-not-returned',
        scopes: [
          ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
          ...socialRouter.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
        ],
        subscribed_fields: [...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS],
        capabilities: { page_tasks: [...socialRouter.INSTAGRAM_REQUIRED_PAGE_TASKS] },
        last_error: null,
      };
    });
    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    t.mock.method(oauthStore, 'createStarted', async () => {});

    const savedLeadgenWorker = config.leadgen.sweeperEnabled;
    config.leadgen.sweeperEnabled = false;
    try {
      const status = await api('GET', '/v1/social/instagram', { accessToken: token() });
      assert.equal(status.status, 200, JSON.stringify(status.json));
      assert.equal(status.json.not_migrated, false);
      assert.deepEqual(status.json.missing_migrations, []);
      assert.equal(status.json.instagram.deployment_ready, true);
      assert.equal(status.json.instagram.workers_ready, true);
      assert.deepEqual(status.json.instagram.missing_workers, []);
      assert.deepEqual(reads, ['instagram']);

      const start = await api('POST', '/v1/social/instagram/oauth/start', {
        accessToken: token(), body: {},
      });
      assert.equal(start.status, 200, JSON.stringify(start.json));
      assert.equal(start.json.platform, 'instagram');

      const retry = await api('POST', '/v1/social/instagram/retry-failed', {
        accessToken: token(), body: {},
      });
      assert.equal(retry.status, 200, JSON.stringify(retry.json));
      assert.deepEqual(retryPlatforms, ['instagram']);
    } finally {
      config.leadgen.sweeperEnabled = savedLeadgenWorker;
    }
  });

  it('keeps Meta setup blocked until the encrypted webhook overflow spool is migrated', async (t) => {
    t.mock.method(channelConnections, 'tableReady', async () => true);
    t.mock.method(oauthStore, 'tableReady', async () => true);
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(leadgenSweeper, 'tableReady', async () => true);
    t.mock.method(metaWebhookSpool, 'tableReady', async () => false);
    t.mock.method(metaIngestHealth, 'getHealth', async () => metaIngestHealth.emptyHealth(true));
    t.mock.method(channelConnections, 'getForTenant', async () => null);

    const status = await api('GET', '/v1/social/facebook', {
      accessToken: token(),
    });

    assert.equal(status.status, 200, JSON.stringify(status.json));
    assert.equal(status.json.not_migrated, true);
    assert.equal(status.json.facebook.deployment_ready, false);
    assert.equal(status.json.facebook.ingest_health.available, true);
    assert.deepEqual(status.json.missing_migrations, ['migrate-meta-webhook-spool.sql']);

    const start = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(),
      body: {},
    });
    assert.equal(start.status, 503, JSON.stringify(start.json));
    assert.deepEqual(start.json.missing_migrations, ['migrate-meta-webhook-spool.sql']);
  });

  it('returns Facebook success after a post-save status read failure without releasing or duplicating', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'facebook',
      failPostSaveRead: true,
      failOauthReadinessAfterSave: true,
    });

    const completed = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(completed.json.facebook.connected, true);
    assert.equal(completed.json.facebook.page_id, '33333');
    assert.equal(Object.hasOwn(completed.json, 'instagram'), false);
    assert.equal(state.postSaveReadFailures, 1);
    assert.equal(state.upsertCalls, 1);
    assert.equal(state.cleanupCalls, 1);
    assert.equal(state.releaseCalls, 0);
    assert.equal(state.sessionStatus, 'deleted');
    assert.equal(state.crossPlatformReads, 0);
    assert.equal(state.pruneCalls, 1);
    assert.equal(state.oauthReadinessCalls, 1);

    const replay = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.equal(replay.json.facebook.connected, true);
    assert.equal(JSON.stringify(replay.json).includes('oauth_result_digest'), false);
    assert.equal(state.upsertCalls, 1, 'successful durable save must not be repeated');
    assert.equal(state.releaseCalls, 0, 'successful durable save must never return to ready');
    assert.equal(state.pruneCalls, 1, 'applied replay must not touch the consumed OAuth store');
    assert.equal(
      state.oauthReadinessCalls,
      1,
      'applied replay must not probe OAuth/readiness after the durable save',
    );
  });

  it('returns Instagram success when completed-session cleanup fails and blocks duplicate replay', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'instagram',
      failCleanup: true,
    });

    const completed = await api('POST', '/v1/social/instagram/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(completed.json.instagram.connected, true);
    assert.equal(completed.json.instagram.business_id, '99999');
    assert.equal(Object.hasOwn(completed.json, 'facebook'), false);
    assert.equal(state.upsertCalls, 1);
    assert.equal(state.cleanupCalls, 1);
    assert.equal(state.releaseCalls, 0);
    assert.equal(state.sessionStatus, 'processing');
    assert.equal(state.crossPlatformReads, 0);

    const replay = await api('POST', '/v1/social/instagram/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.equal(replay.json.instagram.connected, true);
    assert.equal(JSON.stringify(replay.json).includes('oauth_result_digest'), false);
    assert.equal(state.upsertCalls, 1, 'cleanup failure must not permit a duplicate durable save');
    assert.equal(state.releaseCalls, 0, 'cleanup failure must not release a completed claim');

    const otherAdmin = await api('POST', '/v1/social/instagram/oauth/complete', {
      accessToken: token({ userId: USER_OTHER }),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(otherAdmin.status, 403, JSON.stringify(otherAdmin.json));
    assert.equal(otherAdmin.json.error, 'oauth_result_forbidden');
    assert.equal(state.upsertCalls, 1);
  });

  it('acknowledges an exact applied result after the current Facebook connection is revoked', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'facebook',
    });

    const completed = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(completed.json.facebook.connected, true);
    assert.equal(state.upsertCalls, 1);

    state.currentStatus = 'revoked';
    state.pageTokenEnc = null;
    const replay = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });

    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.equal(replay.json.facebook.connected, false);
    assert.equal(replay.json.facebook.status, null);
    assert.equal(replay.json.facebook.page_id, null);
    assert.equal(replay.json.facebook.page_name, null);
    assert.equal(state.upsertCalls, 1, 'revoked current state must never replay the durable save');
    assert.equal(state.pruneCalls, 1, 'applied replay must not touch the consumed OAuth store');
    assert.equal(JSON.stringify(replay.json).includes('oauth_result_digest'), false);
  });

  it('rechecks the applied marker under lock before an absent OAuth handoff becomes 410', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'facebook',
    });

    const completed = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(state.sessionStatus, 'deleted');

    // Model the precise race: the first lock-authoritative read happened just
    // before another request committed the marker and deleted the OAuth row.
    // The terminal path must reread the selected channel under the tenant lock.
    state.forcedNullReads = 1;
    const replay = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });

    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.equal(replay.json.facebook.connected, true);
    assert.equal(replay.json.facebook.page_id, '33333');
    assert.equal(state.upsertCalls, 1, 'terminal race recovery must not repeat the durable save');
    assert.equal(state.pruneCalls, 2, 'only the negative pre-read may reach the OAuth store');
    assert.equal(state.crossPlatformReads, 0);
  });

  it('returns 410 rather than a false in-progress result when a ready claim expires while waiting', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'facebook',
    });
    state.forceClaimFailure = true;
    state.resultExpiresAt = new Date(Date.now() - 1_000);

    const completed = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });

    assert.equal(completed.status, 410, JSON.stringify(completed.json));
    assert.equal(completed.json.error, 'oauth_result_expired');
    assert.equal(state.upsertCalls, 0);
    assert.equal(state.releaseCalls, 0);
    assert.equal(state.sessionStatus, 'ready');
    assert.equal(state.crossPlatformReads, 0);
  });

  it('reserves 409 for a live processing claim observed after the final lock wait', async (t) => {
    const { resultId, state } = mockCompletionAfterSave(t, {
      target: 'instagram',
    });
    state.forceClaimFailure = true;
    state.claimFailureStatus = 'processing';
    state.resultExpiresAt = new Date(Date.now() + 60_000);

    const completed = await api('POST', '/v1/social/instagram/oauth/complete', {
      accessToken: token(),
      body: { result_id: resultId, page_id: '33333' },
    });

    assert.equal(completed.status, 409, JSON.stringify(completed.json));
    assert.equal(completed.json.error, 'oauth_result_in_progress');
    assert.equal(state.upsertCalls, 0);
    assert.equal(state.releaseCalls, 0);
    assert.equal(state.sessionStatus, 'processing');
    assert.equal(state.crossPlatformReads, 0);
  });

  it('runs callback -> safe Page picker -> selected one-time finalization over HTTP', async (t) => {
    mockInfrastructure(t);
    let session = null;
    let savedBundle = null;
    let connectionSaved = false;
    let expectedPageId = '22222';
    const historySchedules = [];
    let managedPages = [
      {
        id: '11111', name: 'First Page', accessToken: 'page-token-1',
        tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'], instagram: null,
      },
      {
        id: '22222', name: 'Selected Page', accessToken: 'page-token-2',
        tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'], instagram: null,
      },
    ];

    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    t.mock.method(oauthStore, 'createStarted', async (value) => {
      session = { ...value, status: 'started', pages: null };
    });
    t.mock.method(oauthStore, 'getStarted', async (id) => (
      session && session.id === id && session.status === 'started' ? session : null
    ));
    t.mock.method(oauthStore, 'markReady', async ({ id, pages, metaUserRef, expiresAt }) => {
      if (!session || session.id !== id || session.status !== 'started') return false;
      session = { ...session, status: 'ready', pages, metaUserRef, expiresAt };
      return true;
    });
    t.mock.method(oauthStore, 'getReady', async (id) => (
      session && session.id === id && session.status === 'ready' ? session : null
    ));
    t.mock.method(oauthStore, 'getResultState', async (id) => (
      session && session.id === id ? session : null
    ));
    t.mock.method(oauthStore, 'claimReady', async ({ id, tenantId, userId }) => {
      if (!session || session.id !== id || session.status !== 'ready'
          || session.tenantId !== tenantId || session.userId !== userId) return null;
      session = { ...session, status: 'processing' };
      return session;
    });
    t.mock.method(oauthStore, 'releaseClaim', async () => false);
    t.mock.method(oauthStore, 'deleteClaimedSession', async (id, tenantId, userId) => {
      if (session && session.id === id && session.tenantId === tenantId
          && session.userId === userId && session.status === 'processing') {
        session = null;
        return true;
      }
      return false;
    });

    t.mock.method(metaGraph, 'exchangeCodeForUserToken', async ({ code }) => {
      assert.equal(code, 'callback-code');
      return { accessToken: 'short-user-token' };
    });
    t.mock.method(metaGraph, 'exchangeLongLivedUserToken', async (short) => {
      assert.equal(short, 'short-user-token');
      return { accessToken: 'long-user-token' };
    });
    const managedPageFetches = [];
    t.mock.method(metaGraph, 'fetchManagedPages', async (userToken, options = {}) => {
      assert.equal(userToken, 'long-user-token');
      const includeInstagram = options.includeInstagram === true;
      managedPageFetches.push(includeInstagram);
      return managedPages.map((page) => includeInstagram
        ? page
        : Object.fromEntries(
          Object.entries(page).filter(([key]) => key !== 'instagram'),
        ));
    });
    t.mock.method(metaGraph, 'fetchUserPermissions', async () => ({
      granted: [
        ...socialRouter.FACEBOOK_REQUIRED_PERMISSIONS,
        ...socialRouter.INSTAGRAM_REQUIRED_PERMISSIONS,
      ],
      denied: [],
    }));
    t.mock.method(metaGraph, 'fetchUserIdentity', async () => ({ id: '123456789012345' }));
    t.mock.method(metaGraph, 'subscribePageFields', async (pageId, pageToken, fields) => {
      assert.equal(pageId, expectedPageId);
      assert.equal(
        pageToken,
        managedPages.find((page) => page.id === expectedPageId).accessToken,
      );
      assert.ok(
        socialRouter.FACEBOOK_SUBSCRIBED_FIELDS.every((field) => fields.includes(field)),
      );
    });
    t.mock.method(metaGraph, 'subscribeInstagramFields', async (pageId, pageToken, fields) => {
      assert.equal(pageId, expectedPageId);
      assert.equal(
        pageToken,
        managedPages.find((page) => page.id === expectedPageId).accessToken,
      );
      assert.ok(
        socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS.every((field) => fields.includes(field)),
      );
      return true;
    });
    t.mock.method(metaGraph, 'fetchSubscribedFields', async () => ([
      ...new Set([
        ...socialRouter.FACEBOOK_SUBSCRIBED_FIELDS,
        ...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS,
      ]),
    ]));
    t.mock.method(metaHistoryBackfill, 'scheduleConnection', async (values) => {
      historySchedules.push(values);
      if (values.ready && savedBundle) {
        const target = values.platform === 'facebook'
          ? savedBundle.facebook
          : savedBundle.instagram;
        if (target) {
          target.capabilities = {
            ...(target.capabilities || {}),
            history_backfill: metaHistoryBackfill.initialState({
              platform: values.platform,
              accountId: values.accountId,
              facebookPageId: values.facebookPageId,
              now: new Date('2026-07-11T12:00:00Z'),
            }),
          };
        }
      }
      return { scheduled: values.ready === true };
    });

    t.mock.method(metaSessionPool, 'connect', async () => ({
      async query(sql, params) {
        assert.match(sql, /pg_(?:try_advisory_lock|advisory_unlock)/);
        assert.equal(params.length, 1);
        assert.ok(
          params[0] === `meta:tenant:${TENANT_A}`
            || /^meta:account:(?:facebook|instagram):\d+$/.test(params[0])
            || /^meta:user:[a-f0-9]{64}$/.test(params[0]),
          `unexpected advisory key ${params[0]}`,
        );
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: true }], rowCount: 1 };
        }
        return { rows: [{ locked: true }], rowCount: 1 };
      },
      release() {},
    }));
    t.mock.method(channelConnections, 'getForTenant', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      if (!connectionSaved) return null;
      if (platform === 'instagram') {
        if (!savedBundle.instagram) return null;
        return {
          id: 'ig-connection-route',
          platform: 'instagram',
          external_account_id: savedBundle.instagram.businessId,
          ig_business_id: savedBundle.instagram.businessId,
          ig_username: savedBundle.instagram.username,
          page_token_enc: 'encrypted-not-returned',
          status: 'active',
          scopes: savedBundle.instagram.scopes,
          subscribed_fields: [...socialRouter.INSTAGRAM_SUBSCRIBED_FIELDS],
          capabilities: savedBundle.instagram.capabilities,
          last_error: null,
          last_synced_at: new Date(),
        };
      }
      if (!savedBundle.facebook) return null;
      return {
        id: 'fb-connection-route',
        platform: 'facebook',
        external_account_id: savedBundle.facebook.pageId,
        fb_page_id: savedBundle.facebook.pageId,
        fb_page_name: savedBundle.facebook.pageName,
        page_token_enc: 'encrypted-not-returned',
        status: 'active',
        scopes: savedBundle.facebook.scopes,
        subscribed_fields: [...socialRouter.FACEBOOK_SUBSCRIBED_FIELDS],
        capabilities: savedBundle.facebook.capabilities,
        last_error: null,
        last_synced_at: new Date(),
      };
    });
    t.mock.method(channelConnections, 'upsertFacebook', async (tenantId, facebook) => {
      assert.equal(tenantId, TENANT_A);
      savedBundle = { ...(savedBundle || {}), facebook };
      connectionSaved = true;
      return { ok: true };
    });
    t.mock.method(channelConnections, 'upsertInstagram', async (tenantId, instagram) => {
      assert.equal(tenantId, TENANT_A);
      savedBundle = { ...(savedBundle || {}), instagram };
      connectionSaved = true;
      return { ok: true };
    });
    t.mock.method(channelConnections, 'updateFacebookReadiness', async () => ({ ok: true }));
    t.mock.method(channelConnections, 'updateInstagramReadiness', async () => ({ ok: true }));
    t.mock.method(channelConnections, 'disconnect', async (tenantId, platform) => {
      assert.equal(tenantId, TENANT_A);
      if (savedBundle) savedBundle[platform] = undefined;
    });
    t.mock.method(channelConnections, 'resolveByAccount', async (platform, accountId) => ({
      tenantId: TENANT_A,
      connectionId: 'fb-connection-route',
      platform,
      externalAccountId: accountId,
      pageToken: 'previous-page-token',
      status: 'active',
    }));
    const unsubscribed = [];
    t.mock.method(metaGraph, 'unsubscribeAccount', async (accountId, pageToken) => {
      assert.equal(pageToken, 'previous-page-token');
      unsubscribed.push(accountId);
      return { success: true };
    });

    const denied = await api(
      'GET',
      '/v1/social/facebook/oauth/callback?error=access_denied&error_description=provider-secret&state=ig_untrusted',
    );
    assert.equal(denied.status, 302);
    const deniedLocation = denied.headers.get('location');
    assert.match(deniedLocation, /\/app\/social\/instagram-connect/);
    assert.match(deniedLocation, /ig_oauth_error=oauth_denied/);
    assert.doesNotMatch(deniedLocation, /access_denied|provider-secret/);

    const started = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(), body: {},
    });
    assert.equal(started.status, 200, JSON.stringify(started.json));
    const state = new URL(started.json.auth_url).searchParams.get('state');
    assert.equal(state, session.id);

    const callback = await api(
      'GET', `/v1/social/facebook/oauth/callback?code=callback-code&state=${encodeURIComponent(state)}`,
    );
    assert.equal(callback.status, 302);
    assert.equal(callback.headers.get('cache-control'), 'no-store');
    const returnLocation = callback.headers.get('location');
    assert.match(returnLocation, new RegExp(`fb_oauth=${state}`));
    assert.doesNotMatch(returnLocation, /callback-code|user-token|page-token/);

    const picker = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: state },
    });
    assert.equal(picker.status, 200, JSON.stringify(picker.json));
    assert.equal(picker.json.needs_page_selection, true);
    assert.deepEqual(picker.json.pages.map((page) => page.id), ['11111', '22222']);
    assert.ok(picker.json.pages.every((page) => !Object.hasOwn(page, 'accessToken')));
    assert.ok(picker.json.pages.every((page) => !Object.hasOwn(page, 'access_token')));
    assert.equal(session.status, 'ready', 'preview must not consume the one-time result');

    const completed = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: state, page_id: '22222' },
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(completed.json.facebook.connected, true);
    assert.equal(completed.json.facebook.page_id, '22222');
    assert.equal(completed.json.facebook.page_token_set, true);
    assert.equal(completed.json.facebook.encryption_ready, true);
    assert.equal(completed.json.facebook.operations_ready, true);
    assert.equal(completed.json.facebook.history_backfill.status, 'scheduled');
    assert.equal(completed.json.facebook.subscription_health.status, 'scheduled');
    assert.equal(Object.hasOwn(completed.json, 'instagram'), false);
    assert.equal(Object.hasOwn(completed.json.facebook, 'instagram'), false);
    assert.equal(Object.hasOwn(completed.json.facebook.subscription_health, 'lease_owner'), false);
    assert.equal(Object.hasOwn(completed.json.facebook.history_backfill, 'conversation_after'), false);
    assert.equal(completed.json.subscribed, true);
    assert.equal(Object.hasOwn(completed.json.facebook, 'page_token'), false);
    assert.equal(savedBundle.facebook.pageId, '22222');
    assert.equal(savedBundle.facebook.pageToken, 'page-token-2');
    assert.equal(historySchedules.length, 1);
    assert.deepEqual(
      historySchedules.map(({ platform, accountId, facebookPageId, ready }) => ({
        platform, accountId, facebookPageId, ready,
      })),
      [{ platform: 'facebook', accountId: '22222', facebookPageId: '22222', ready: true }],
    );
    assert.equal(session, null, 'successful completion consumes the handoff result');

    const replay = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: state, page_id: '22222' },
    });
    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.equal(replay.json.facebook.page_id, '22222');
    assert.equal(historySchedules.length, 1, 'applied replay must not rerun provider/save work');
    assert.equal(JSON.stringify(replay.json).includes('oauth_result_digest'), false);

    // A tenant with exactly one manageable Page must complete in one app-side
    // request; no picker or manual Page id is required.
    managedPages = [{
      id: '33333', name: 'Only Page', accessToken: 'page-token-3',
      tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'],
      instagram: { id: '99999', username: 'linked_account' },
    }];
    expectedPageId = '33333';
    const onePageStarted = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(), body: {},
    });
    assert.equal(onePageStarted.status, 200, JSON.stringify(onePageStarted.json));
    const onePageState = new URL(onePageStarted.json.auth_url).searchParams.get('state');
    const onePageCallback = await api(
      'GET',
      `/v1/social/facebook/oauth/callback?code=callback-code&state=${encodeURIComponent(onePageState)}`,
    );
    assert.equal(onePageCallback.status, 302);

    const onePageCompleted = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: onePageState },
    });
    assert.equal(onePageCompleted.status, 200, JSON.stringify(onePageCompleted.json));
    assert.equal(onePageCompleted.json.needs_page_selection, undefined);
    assert.equal(onePageCompleted.json.facebook.page_id, '33333');
    assert.equal(Object.hasOwn(onePageCompleted.json, 'instagram'), false);
    assert.equal(Object.hasOwn(onePageCompleted.json.facebook, 'instagram'), false);
    assert.equal(savedBundle.facebook.pageId, '33333');
    assert.equal(historySchedules.length, 2);
    assert.equal(historySchedules[1].platform, 'facebook');
    assert.equal(historySchedules[1].accountId, '33333');
    assert.equal(historySchedules[1].ready, true);
    assert.equal(savedBundle.instagram, undefined,
      'Facebook completion must never claim the linked Instagram account');
    assert.equal(
      savedBundle.facebook.capabilities.subscription_repair.status,
      'scheduled',
    );
    assert.equal(session, null);
    assert.deepEqual(unsubscribed, ['22222']);

    const instagramStarted = await api('POST', '/v1/social/instagram/oauth/start', {
      accessToken: token(), body: {},
    });
    assert.equal(instagramStarted.status, 200, JSON.stringify(instagramStarted.json));
    assert.equal(instagramStarted.json.platform, 'instagram');
    const instagramState = new URL(instagramStarted.json.auth_url).searchParams.get('state');
    assert.match(instagramState, /^ig_/);
    const instagramCallback = await api(
      'GET',
      `/v1/social/facebook/oauth/callback?code=callback-code&state=${encodeURIComponent(instagramState)}`,
    );
    assert.equal(instagramCallback.status, 302);
    assert.match(instagramCallback.headers.get('location'), /\/app\/social\/instagram-connect/);
    assert.match(instagramCallback.headers.get('location'), new RegExp(`ig_oauth=${instagramState}`));

    const instagramCompleted = await api('POST', '/v1/social/instagram/oauth/complete', {
      accessToken: token(),
      body: { result_id: instagramState },
    });
    assert.equal(instagramCompleted.status, 200, JSON.stringify(instagramCompleted.json));
    assert.equal(instagramCompleted.json.instagram.connected, true);
    assert.equal(instagramCompleted.json.instagram.business_id, '99999');
    assert.equal(Object.hasOwn(instagramCompleted.json, 'facebook'), false);
    assert.equal(savedBundle.instagram.businessId, '99999');
    assert.equal(savedBundle.instagram.capabilities.facebook_page_id, '33333');
    assert.equal(historySchedules.length, 3);
    assert.equal(historySchedules[2].platform, 'instagram');
    assert.equal(historySchedules[2].accountId, '99999');
    assert.equal(historySchedules[2].ready, true);
    assert.equal(
      savedBundle.instagram.capabilities.subscription_repair.status,
      'scheduled',
    );
    assert.deepEqual(
      managedPageFetches,
      [false, false, true],
      'Facebook OAuth must not request linked Instagram fields',
    );

    const facebookDisconnected = await api('DELETE', '/v1/social/facebook', {
      accessToken: token(),
    });
    assert.equal(facebookDisconnected.status, 200, JSON.stringify(facebookDisconnected.json));
    assert.equal(facebookDisconnected.json.facebook.connected, false);
    assert.equal(Object.hasOwn(facebookDisconnected.json, 'instagram'), false);
    assert.ok(savedBundle.instagram, 'disconnecting Facebook must preserve Instagram');
    assert.deepEqual(
      unsubscribed,
      ['22222'],
      'Facebook disconnect must preserve the shared Page subscription used by Instagram',
    );

    const facebookReconnectStarted = await api('POST', '/v1/social/facebook/oauth/start', {
      accessToken: token(), body: {},
    });
    const facebookReconnectState = new URL(
      facebookReconnectStarted.json.auth_url,
    ).searchParams.get('state');
    const facebookReconnectCallback = await api(
      'GET',
      `/v1/social/facebook/oauth/callback?code=callback-code&state=${encodeURIComponent(facebookReconnectState)}`,
    );
    assert.equal(facebookReconnectCallback.status, 302);
    const facebookReconnected = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: facebookReconnectState },
    });
    assert.equal(facebookReconnected.status, 200, JSON.stringify(facebookReconnected.json));
    assert.equal(facebookReconnected.json.facebook.page_id, '33333');

    const instagramDisconnected = await api('DELETE', '/v1/social/instagram', {
      accessToken: token(),
    });
    assert.equal(instagramDisconnected.status, 200, JSON.stringify(instagramDisconnected.json));
    assert.equal(instagramDisconnected.json.instagram.connected, false);
    assert.equal(Object.hasOwn(instagramDisconnected.json, 'facebook'), false);
    assert.ok(savedBundle.facebook, 'disconnecting Instagram must preserve Facebook');
    assert.deepEqual(
      unsubscribed,
      ['22222'],
      'Instagram disconnect must preserve the shared Page subscription used by Facebook',
    );

    const lastFacebookDisconnected = await api('DELETE', '/v1/social/facebook', {
      accessToken: token(),
    });
    assert.equal(
      lastFacebookDisconnected.status,
      200,
      JSON.stringify(lastFacebookDisconnected.json),
    );
    assert.deepEqual(
      unsubscribed,
      ['22222', '33333'],
      'the last linked channel must unsubscribe the Facebook Page edge, never the Instagram id',
    );
  });

  it('rejects wrong-tenant/wrong-user results and expires stale owner results', async (t) => {
    const wrongTenantId = 'wrong-tenant-result-0001';
    const wrongUserId = 'wrong-user-result-00001';
    const staleId = 'stale-owner-result-0001';
    t.mock.method(oauthStore, 'pruneExpired', async () => {});
    t.mock.method(oauthStore, 'getReady', async (id) => {
      if (id === wrongTenantId || id === wrongUserId) {
        return {
          id, tenantId: TENANT_A, userId: USER_ADMIN,
          pages: [], expiresAt: new Date(Date.now() + 60000),
        };
      }
      return null;
    });
    t.mock.method(oauthStore, 'getResultState', async (id) => (
      id === staleId
        ? {
            tenantId: TENANT_A,
            userId: USER_ADMIN,
            status: 'ready',
            expiresAt: new Date(Date.now() - 1),
          }
        : null
    ));

    const wrongTenant = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token({ tenantId: TENANT_B }),
      body: { result_id: wrongTenantId },
    });
    assert.equal(wrongTenant.status, 403);
    assert.equal(wrongTenant.json.error, 'oauth_result_forbidden');

    const wrongUser = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token({ userId: USER_OTHER }),
      body: { result_id: wrongUserId },
    });
    assert.equal(wrongUser.status, 403);
    assert.equal(wrongUser.json.error, 'oauth_result_forbidden');

    const stale = await api('POST', '/v1/social/facebook/oauth/complete', {
      accessToken: token(), body: { result_id: staleId },
    });
    assert.equal(stale.status, 410);
    assert.equal(stale.json.error, 'oauth_result_expired');
  });
});

describe('Social Inbox route RBAC and row scope', { concurrency: 1 }, () => {
  // Owner's rule, 23-Aug-2026 (see threadOwnerClause in routes/social.js): a social chat is owned by
  // the user it is ASSIGNED to, not by a branch - "jisko chat assign wo bas usko hi dikhe, and all
  // nhi". A manager therefore gets the SAME per-user scope as an agent; only admin/super_admin see
  // everything. The linked customer no longer decides visibility, so the old c.branch_id /
  // c.assigned_agent_id predicates this test used to assert are gone on purpose.
  it('scopes the inbox by assigned user for everyone except admins', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    let calls = [];
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      calls.push({ sql, params });
      if (sql.includes('SELECT 1 FROM anvatrix.users')) {
        return params[1] === USER_HR_ONLY
          ? { rows: [], rowCount: 0 }
          : { rows: [{ '?column?': 1 }], rowCount: 1 };
      }
      if (sql.includes('SELECT COUNT(*)::int AS total')) {
        return { rows: [{ total: 0 }], rowCount: 1 };
      }
      if (sql.includes('ORDER BY t.last_message_at DESC')) {
        return { rows: [], rowCount: 0 };
      }
      throw new Error(`unexpected inbox query: ${sql}`);
    });

    const cases = [
      {
        name: 'admin sees every thread',
        accessToken: token(),
        expectedParams: [TENANT_A, 50, 0],
        owner: null,
      },
      {
        // The security property that replaced branch scope: a manager WITH a branch still only
        // sees their own assigned chats. BRANCH_A must never reach the query.
        name: 'manager is scoped to itself, not to its branch',
        accessToken: token({
          userId: USER_MANAGER, branchId: BRANCH_A, role: 'manager',
        }),
        expectedParams: [TENANT_A, USER_MANAGER, 50, 0],
        owner: USER_MANAGER,
      },
      {
        name: 'agent is scoped to itself',
        accessToken: token({ userId: USER_AGENT, role: 'user' }),
        expectedParams: [TENANT_A, USER_AGENT, 50, 0],
        owner: USER_AGENT,
      },
    ];

    for (const item of cases) {
      calls = [];
      // eslint-disable-next-line no-await-in-loop
      const response = await api('GET', '/v1/social/inbox', {
        accessToken: item.accessToken,
      });
      assert.equal(response.status, 200, `${item.name}: ${JSON.stringify(response.json)}`);
      const countCall = calls.find((call) => call.sql.includes('SELECT COUNT(*)::int AS total'));
      const listCall = calls.find((call) => call.sql.includes('ORDER BY t.last_message_at DESC'));
      assert.ok(countCall, `${item.name} count query`);
      assert.ok(listCall, `${item.name} list query`);
      assert.match(countCall.sql, /t\.tenant_id=\$1/);
      assert.match(listCall.sql, /t\.tenant_id=\$1/);
      assert.equal(listCall.params[0], TENANT_A);
      assert.deepEqual(listCall.params, item.expectedParams);
      if (item.owner) {
        // Own chats PLUS the unassigned pool they are allowed to pick up - and nothing else.
        assert.ok(
          listCall.sql.includes('t.assigned_user_id IS NULL OR t.assigned_user_id = $2'),
          `${item.name}: scoped to the assigned user`,
        );
        assert.ok(!listCall.params.includes(BRANCH_A), `${item.name}: branch never scopes the inbox`);
      } else {
        // The column still appears in the SELECT list; what must be absent is the PREDICATE.
        assert.ok(
          !listCall.sql.includes('t.assigned_user_id IS NULL OR t.assigned_user_id ='),
          'an admin is not narrowed at all',
        );
      }
    }

    calls = [];
    const hrOnly = await api('GET', '/v1/social/inbox', {
      accessToken: token({ userId: USER_HR_ONLY, role: 'user' }),
    });
    assert.equal(hrOnly.status, 403);
    assert.equal(hrOnly.json.error, 'crm_access_required');
    assert.equal(calls.filter((call) => call.sql.includes('social_threads')).length, 0);
  });

  it('denies cross-tenant/currently-stale actions and rechecks action permissions', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    const threadReads = [];
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        threadReads.push({ sql, params });
        const id = params[1];
        const account = id === THREAD_CROSS ? '31111'
          : id === THREAD_PERMISSION ? '32222' : '33333';
        const row = readyFacebookThread(id, account);
        if (id === THREAD_PERMISSION) {
          row.connection_scopes = row.connection_scopes.filter(
            (scope) => scope !== 'pages_manage_engagement',
          );
        }
        return { rows: [row], rowCount: 1 };
      }
      throw new Error(`unexpected social action query: ${sql}`);
    });
    t.mock.method(socialOutbound, 'inspect', async () => null);
    let claims = 0;
    let providerCalls = 0;
    t.mock.method(socialOutbound, 'claim', async () => { claims += 1; return null; });
    t.mock.method(metaGraph, 'replyFacebookComment', async () => {
      providerCalls += 1;
      return { id: 'must-not-send' };
    });
    t.mock.method(channelConnections, 'resolveByAccount', async (platform, accountId) => {
      assert.equal(platform, 'facebook');
      if (accountId === '31111') {
        return {
          tenantId: TENANT_B, connectionId: CONNECTION_A,
          pageToken: 'other-tenant-token', status: 'active',
        };
      }
      if (accountId === '33333') {
        return {
          tenantId: TENANT_A, connectionId: CONNECTION_A,
          pageToken: 'stale-token', status: 'token_expired',
        };
      }
      return {
        tenantId: TENANT_A, connectionId: CONNECTION_A,
        pageToken: 'active-token', status: 'active',
      };
    });

    const auth = token({ role: 'super_admin' });
    const request = (threadId, key) => api('POST', `/v1/social/inbox/${threadId}/reply`, {
      accessToken: auth,
      headers: { 'Idempotency-Key': key },
      body: { text: 'Do not dispatch' },
    });

    const crossTenant = await request(THREAD_CROSS, 'cross-tenant-route-1');
    assert.equal(crossTenant.status, 409);
    assert.equal(crossTenant.json.error, 'social_connection_not_ready');

    const permission = await request(THREAD_PERMISSION, 'permission-route-1');
    assert.equal(permission.status, 409);
    assert.equal(permission.json.error, 'permission_not_ready');

    const stale = await request(THREAD_STALE, 'stale-route-key-1');
    assert.equal(stale.status, 409);
    assert.equal(stale.json.error, 'social_connection_not_ready');

    assert.equal(claims, 0, 'blocked actions must not claim an irreversible operation');
    assert.equal(providerCalls, 0, 'blocked actions must not reach Meta');
    assert.equal(threadReads.length, 3);
    for (const read of threadReads) {
      assert.deepEqual(read.params.slice(0, 1), [TENANT_A]);
      assert.match(read.sql, /t\.tenant_id=\$1 AND t\.id=\$2/);
    }
  });

  it('rejects a stale read snapshot so a concurrently-arrived message stays unread', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    let updateCalls = 0;
    let emits = 0;
    t.mock.method(realtime, 'emit', () => { emits += 1; });
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('UPDATE anvatrix.social_threads t SET unread_count=0')) {
        updateCalls += 1;
        assert.match(sql, /t\.xmin::text=\$4/);
        assert.match(sql, /m\.id=\$3/);
        assert.match(sql, /NOT EXISTS \(\s*SELECT 1 FROM anvatrix\.social_messages newer/);
        assert.match(sql, /\(newer\.occurred_at,newer\.id\) > \(m\.occurred_at,m\.id\)/);
        assert.deepEqual(params, [TENANT_A, THREAD_READ, MESSAGE_NEWER, '1200']);
        return { rows: [], rowCount: 0 };
      }
      if (sql.includes('AS thread_exists') && sql.includes('AS watermark_exists')) {
        return {
          rows: [{ thread_exists: true, watermark_exists: true }], rowCount: 1,
        };
      }
      throw new Error(`unexpected read watermark query: ${sql}`);
    });

    const response = await api('POST', `/v1/social/inbox/${THREAD_READ}/read`, {
      accessToken: token({ role: 'super_admin' }),
      body: { through_message_id: MESSAGE_NEWER, read_version: '1200' },
    });

    assert.equal(response.status, 409, JSON.stringify(response.json));
    assert.equal(response.json.error, 'read_snapshot_stale');
    assert.equal(updateCalls, 1);
    assert.equal(emits, 0, 'a stale snapshot must not clear or broadcast unread state');
  });

  it('returns an opaque read snapshot bound to the fetched newest message', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        assert.match(sql, /t\.xmin::text AS read_version/);
        return {
          rows: [{
            ...readyFacebookThread(THREAD_READ, '36666'),
            read_version: '1300',
            unread_count: 1,
          }],
          rowCount: 1,
        };
      }
      if (sql.includes('FROM anvatrix.social_messages m')) {
        assert.deepEqual(params, [TENANT_A, THREAD_READ, 51, null]);
        return {
          rows: [{
            id: MESSAGE_NEWER,
            platform: 'facebook',
            external_message_id: 'provider-newest',
            direction: 'inbound',
            message_type: 'comment',
            body: 'Newest fetched comment',
            media: [],
            delivery_status: 'received',
            occurred_at: new Date('2026-07-11T12:00:00Z'),
            is_deleted: false,
            is_edited: false,
          }],
          rowCount: 1,
        };
      }
      throw new Error(`unexpected message snapshot query: ${sql}`);
    });

    const response = await api('GET', `/v1/social/inbox/${THREAD_READ}/messages`, {
      accessToken: token({ role: 'super_admin' }),
    });
    assert.equal(response.status, 200, JSON.stringify(response.json));
    assert.deepEqual(response.json.read_snapshot, {
      through_message_id: MESSAGE_NEWER,
      read_version: '1300',
    });
  });

  it('requires an explicit comment target when a thread has multiple replyable comments', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        return { rows: [readyFacebookThread(THREAD_SEND, '34444')], rowCount: 1 };
      }
      if (sql.includes('SELECT external_message_id,parent_external_id,id')) {
        assert.deepEqual(params, [TENANT_A, THREAD_SEND, ['comment', 'mention']]);
        assert.match(sql, /raw_payload->>'is_deleted'/);
        return {
          rows: [
            { id: MESSAGE_NEWER, external_message_id: 'facebook-comment-new', parent_external_id: null },
            { id: MESSAGE_OLDER, external_message_id: 'facebook-comment-old', parent_external_id: null },
          ],
          rowCount: 2,
        };
      }
      throw new Error(`unexpected ambiguous target query: ${sql}`);
    });
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: TENANT_A, connectionId: CONNECTION_A,
      pageToken: 'active-page-token', status: 'active',
    }));
    t.mock.method(socialOutbound, 'inspect', async () => null);
    let claims = 0;
    t.mock.method(socialOutbound, 'claim', async () => { claims += 1; return null; });

    const response = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
      accessToken: token({ role: 'super_admin' }),
      headers: { 'Idempotency-Key': 'ambiguous-comment-target-1' },
      body: { text: 'Which comment?' },
    });
    assert.equal(response.status, 409, JSON.stringify(response.json));
    assert.equal(response.json.error, 'reply_target_required');
    assert.equal(claims, 0);
  });

  it('rejects an explicitly selected comment after the provider deleted it', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        assert.equal((sql.match(/raw_payload->>'is_deleted'/g) || []).length, 2);
        return { rows: [readyFacebookThread(THREAD_SEND, '34444')], rowCount: 1 };
      }
      if (sql.includes('SELECT external_message_id,parent_external_id,id')) {
        assert.match(sql, /id=\$4/);
        assert.match(sql, /raw_payload->>'is_deleted'/);
        assert.deepEqual(params, [
          TENANT_A, THREAD_SEND, ['comment', 'mention'], MESSAGE_OLDER,
        ]);
        return { rows: [], rowCount: 0 };
      }
      throw new Error(`unexpected deleted target query: ${sql}`);
    });
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: TENANT_A, connectionId: CONNECTION_A,
      pageToken: 'active-page-token', status: 'active',
    }));
    t.mock.method(socialOutbound, 'inspect', async () => null);
    let claims = 0;
    t.mock.method(socialOutbound, 'claim', async () => { claims += 1; return null; });

    const response = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
      accessToken: token({ role: 'super_admin' }),
      headers: { 'Idempotency-Key': 'deleted-comment-target-1' },
      body: { text: 'Do not send this', target_message_id: MESSAGE_OLDER },
    });
    assert.equal(response.status, 409, JSON.stringify(response.json));
    assert.equal(response.json.error, 'reply_target_missing');
    assert.equal(claims, 0);
  });

  it('replays the exact successful reply and rejects a changed-body key without re-sending', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        assert.deepEqual(params, [TENANT_A, THREAD_SEND]);
        return { rows: [readyFacebookThread(THREAD_SEND, '34444')], rowCount: 1 };
      }
      if (sql.includes('SELECT external_message_id,parent_external_id')) {
        assert.match(sql, /id=\$4/);
        assert.deepEqual(params, [
          TENANT_A, THREAD_SEND, ['comment', 'mention'], MESSAGE_OLDER,
        ]);
        return {
          rows: [{
            id: MESSAGE_OLDER,
            external_message_id: 'facebook-comment-1',
            parent_external_id: null,
          }],
          rowCount: 1,
        };
      }
      throw new Error(`unexpected idempotency query: ${sql}`);
    });
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: TENANT_A, connectionId: CONNECTION_A,
      pageToken: 'active-page-token', status: 'active',
    }));
    t.mock.method(realtime, 'emit', () => {});

    let terminal = null;
    let providerCalls = 0;
    let claimCalls = 0;
    let materializeCalls = 0;
    t.mock.method(socialOutbound, 'inspect', async ({ requestHash }) => {
      if (!terminal) return null;
      if (terminal.requestHash !== requestHash) return { kind: 'conflict' };
      return {
        kind: 'terminal', replayed: true, statusCode: 201, body: terminal.body,
      };
    });
    t.mock.method(socialOutbound, 'claim', async (input) => {
      claimCalls += 1;
      assert.equal(input.requestPayload.connection_id, CONNECTION_A);
      assert.equal(input.requestPayload.target_message_id, MESSAGE_OLDER);
      return {
        kind: 'execute',
        operation: {
          id: '95555555-5555-4555-8555-555555555555',
          tenant_id: input.tenantId,
          thread_id: input.threadId,
          request_payload: input.requestPayload,
          request_hash: input.requestHash,
        },
      };
    });
    t.mock.method(metaGraph, 'replyFacebookComment', async (targetId, text, pageToken) => {
      providerCalls += 1;
      assert.equal(targetId, 'facebook-comment-1');
      assert.equal(text, 'Stable hello');
      assert.equal(pageToken, 'active-page-token');
      return { id: 'provider-reply-1' };
    });
    t.mock.method(socialOutbound, 'markSent', async ({ responseBody, operationId }) => {
      assert.equal(operationId, '95555555-5555-4555-8555-555555555555');
      terminal = {
        requestHash: socialOutbound.requestHash({
          method: 'POST',
          endpoint: `/v1/social/inbox/${THREAD_SEND}/reply`,
          body: { text: 'Stable hello', target_message_id: MESSAGE_OLDER },
          actorUserId: USER_ADMIN,
        }),
        body: { ...responseBody },
      };
      return { status: 'sent' };
    });
    t.mock.method(socialOutbound, 'materializeReply', async () => {
      materializeCalls += 1;
      delete terminal.body.sync_pending;
      return { inserted: true, tenant_id: TENANT_A, thread_id: THREAD_SEND };
    });

    const accessToken = token({ role: 'super_admin' });
    const common = {
      accessToken,
      headers: { 'Idempotency-Key': 'stable-social-reply-1' },
      body: { text: 'Stable hello', target_message_id: MESSAGE_OLDER },
    };
    const first = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, common);
    assert.equal(first.status, 201, JSON.stringify(first.json));
    assert.deepEqual(first.json, { id: 'provider-reply-1', sent: true });

    const replay = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, common);
    assert.equal(replay.status, 201, JSON.stringify(replay.json));
    assert.deepEqual(replay.json, first.json);
    assert.equal(replay.headers.get('idempotent-replayed'), 'true');

    const conflict = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
      ...common, body: { text: 'Changed body', target_message_id: MESSAGE_OLDER },
    });
    assert.equal(conflict.status, 422);
    assert.equal(conflict.json.error, 'idempotency_key_reused_with_different_body');
    assert.equal(providerCalls, 1);
    assert.equal(claimCalls, 1);
    assert.equal(materializeCalls, 1);
  });

  it('keeps current-generation Meta code 190 terminal and expires that connection', async (t) => {
    const result = await exerciseCode190Reply(t, {
      idempotencyKey: 'current-token-generation-fence-1',
      statusResult: { ok: true, stale: false },
    });
    assert.equal(result.response.status, 409, JSON.stringify(result.response.json));
    assert.deepEqual(result.response.json, { error: 'social_token_expired' });
    assert.equal(result.retryableInput, null);
    assert.equal(result.rejectedInput.tenantId, TENANT_A);
    assert.equal(result.rejectedInput.responseCode, 409);
    assert.deepEqual(result.rejectedInput.responseBody, { error: 'social_token_expired' });
  });

  it('makes stale-generation Meta code 190 retryable under the same idempotency key', async (t) => {
    const result = await exerciseCode190Reply(t, {
      idempotencyKey: 'stale-token-generation-fence-1',
      statusResult: { ok: false, stale: true },
    });
    assert.equal(result.response.status, 409, JSON.stringify(result.response.json));
    assert.deepEqual(result.response.json, socialOutbound.RETRYABLE_TOKEN_BODY);
    assert.equal(result.response.headers.get('retry-after'), '1');
    assert.equal(result.rejectedInput, null);
    assert.deepEqual(result.retryableInput, {
      tenantId: TENANT_A,
      operationId: '98888888-8888-4888-8888-888888888888',
    });
    assert.deepEqual(result.statusMutation, [
      'facebook',
      result.accountId,
      'token_expired',
      'Meta access token expired',
      {
        tenantId: TENANT_A,
        connectionId: CONNECTION_A,
        tokenGeneration: result.opaqueGeneration,
      },
    ]);
    assert.equal(Object.hasOwn(result.requestPayload, 'token_generation'), false,
      'the opaque generation must remain in-process and out of the persisted operation');
    assert.equal(JSON.stringify(result.requestPayload).includes(result.opaqueGeneration), false);
    assert.equal(JSON.stringify(result.requestPayload).includes('provider-token-used'), false);
  });

  it('makes Meta code 190 retryable when connection expiry persistence fails', async (t) => {
    const result = await exerciseCode190Reply(t, {
      idempotencyKey: 'failed-token-status-write-1',
      statusError: new Error('connection_status_write_failed'),
    });
    assert.equal(result.response.status, 409, JSON.stringify(result.response.json));
    assert.deepEqual(result.response.json, socialOutbound.RETRYABLE_TOKEN_BODY);
    assert.equal(result.response.headers.get('retry-after'), '1');
    assert.equal(result.rejectedInput, null);
    assert.deepEqual(result.retryableInput, {
      tenantId: TENANT_A,
      operationId: '98888888-8888-4888-8888-888888888888',
    });
  });

  it('returns thread_not_found for a purged thread without claiming or dispatching', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        assert.deepEqual(params, [TENANT_A, THREAD_SEND]);
        return { rows: [], rowCount: 0 };
      }
      throw new Error(`unexpected purged-thread query: ${sql}`);
    });
    let claims = 0;
    let sends = 0;
    t.mock.method(socialOutbound, 'claim', async () => { claims += 1; return null; });
    t.mock.method(metaGraph, 'sendInstagramMessage', async () => { sends += 1; return {}; });
    t.mock.method(metaGraph, 'sendFacebookMessage', async () => { sends += 1; return {}; });

    const response = await api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
      accessToken: token({ role: 'super_admin' }),
      headers: { 'Idempotency-Key': 'purged-thread-reply-1' },
      body: { text: 'Hello after purge' },
    });
    assert.equal(response.status, 404, JSON.stringify(response.json));
    assert.deepEqual(response.json, { error: 'thread_not_found' });
    assert.equal(claims, 0);
    assert.equal(sends, 0);
  });

  it('threads the linked Page id into page-backed Instagram DM sends and maps code-10 subcodes', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    const accountId = '17841999';
    t.mock.method(adminPool, 'query', async (sql) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        return { rows: [readyInstagramDmThread(THREAD_SEND, accountId)], rowCount: 1 };
      }
      throw new Error(`unexpected mapping query: ${sql}`);
    });
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: TENANT_A,
      connectionId: CONNECTION_A,
      platform: 'instagram',
      externalAccountId: accountId,
      pageToken: 'ig-linked-page-token',
      status: 'active',
      authVariant: 'facebook_page',
      capabilities: {
        instagram_auth_variant: 'facebook_page',
        facebook_page_id: 'PAGE-ROUTE-77',
      },
    }));
    t.mock.method(socialOutbound, 'inspect', async () => null);
    t.mock.method(socialOutbound, 'claim', async (input) => ({
      kind: 'execute',
      operation: {
        id: '98888888-8888-4888-8888-888888888888',
        tenant_id: input.tenantId,
        thread_id: input.threadId,
        request_payload: input.requestPayload,
        request_hash: input.requestHash,
      },
    }));
    let sendOptions = null;
    let graphError = null;
    t.mock.method(metaGraph, 'sendInstagramMessage', async (senderId, recipientId, text, pageToken, options) => {
      assert.equal(senderId, accountId);
      assert.equal(recipientId, 'IGSID-ROUTE-1');
      assert.equal(pageToken, 'ig-linked-page-token');
      sendOptions = options;
      throw graphError;
    });
    const rejections = [];
    t.mock.method(socialOutbound, 'markRejected', async (input) => {
      rejections.push(input);
      return { status: 'rejected' };
    });

    async function attempt(key, error) {
      graphError = error;
      return api('POST', `/v1/social/inbox/${THREAD_SEND}/reply`, {
        accessToken: token({ role: 'super_admin' }),
        headers: { 'Idempotency-Key': key },
        body: { text: 'Mapping check' },
      });
    }

    const windowClosed = await attempt('map-window-1', new metaGraph.GraphError(
      'This message is sent outside of allowed window',
      { status: 400, code: 10, subcode: 2018278, fbtraceId: 'trace-window' },
    ));
    assert.equal(windowClosed.status, 409, JSON.stringify(windowClosed.json));
    assert.equal(windowClosed.json.error, 'messaging_window_closed');
    assert.equal(windowClosed.json.details.provider_code, 10);
    assert.equal(windowClosed.json.details.provider_subcode, 2018278);
    assert.equal(windowClosed.json.details.fbtrace_id, 'trace-window');
    assert.deepEqual(sendOptions, {
      authVariant: 'facebook_page',
      facebookPageId: 'PAGE-ROUTE-77',
    });

    const accessOff = await attempt('map-access-1', new metaGraph.GraphError(
      'Message access has been disabled by the recipient',
      { status: 400, code: 10, subcode: 2534022 },
    ));
    assert.equal(accessOff.status, 409);
    assert.equal(accessOff.json.error, 'social_message_access_disabled');

    const permission = await attempt('map-permission-1', new metaGraph.GraphError(
      'Application does not have permission for this action',
      { status: 400, code: 10 },
    ));
    assert.equal(permission.status, 409);
    assert.equal(permission.json.error, 'social_permission_missing');

    const unknown = await attempt('map-unknown-1', new metaGraph.GraphError(
      'No matching user found',
      { status: 400, code: 100, subcode: 2534014, fbtraceId: 'trace-unknown' },
    ));
    assert.equal(unknown.status, 409);
    assert.equal(unknown.json.error, 'social_provider_rejected');
    assert.equal(unknown.json.details.provider_code, 100);
    assert.equal(unknown.json.details.provider_message, 'No matching user found');
    assert.equal(rejections.length, 4);
    assert.equal(
      rejections[3].lastError,
      'No matching user found [code=100 subcode=2534014 fbtrace=trace-unknown]',
    );
  });

  it('likes a Facebook comment once and replays the same idempotency key', async (t) => {
    t.mock.method(socialEventSweeper, 'tableReady', async () => true);
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      if (sql.includes('SELECT t.id,t.platform,t.channel_kind')) {
        assert.deepEqual(params, [TENANT_A, THREAD_LIKE]);
        return { rows: [readyFacebookThread(THREAD_LIKE, '35555')], rowCount: 1 };
      }
      if (sql.includes('SELECT external_message_id,parent_external_id')) {
        assert.match(sql, /id=\$4/);
        assert.deepEqual(params, [
          TENANT_A, THREAD_LIKE, ['comment', 'mention'], MESSAGE_OLDER,
        ]);
        return {
          rows: [{
            id: MESSAGE_OLDER,
            external_message_id: 'facebook-comment-like-1',
            parent_external_id: null,
          }],
          rowCount: 1,
        };
      }
      throw new Error(`unexpected like query: ${sql}`);
    });
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: TENANT_A, connectionId: CONNECTION_A,
      pageToken: 'active-like-page-token', status: 'active',
    }));

    let terminal = null;
    let providerCalls = 0;
    let claimCalls = 0;
    t.mock.method(socialOutbound, 'inspect', async ({ requestHash }) => {
      if (!terminal) return null;
      if (terminal.requestHash !== requestHash) return { kind: 'conflict' };
      return { kind: 'terminal', replayed: true, statusCode: 200, body: terminal.body };
    });
    t.mock.method(socialOutbound, 'claim', async (input) => {
      claimCalls += 1;
      assert.equal(input.actionKind, 'like');
      assert.equal(input.requestPayload.connection_id, CONNECTION_A);
      assert.equal(input.requestPayload.target_external_id, 'facebook-comment-like-1');
      assert.equal(input.requestPayload.target_message_id, MESSAGE_OLDER);
      return {
        kind: 'execute',
        operation: {
          id: '97777777-7777-4777-8777-777777777777',
          tenant_id: input.tenantId,
          thread_id: input.threadId,
          request_payload: input.requestPayload,
          request_hash: input.requestHash,
        },
      };
    });
    t.mock.method(metaGraph, 'likeFacebookObject', async (targetId, pageToken) => {
      providerCalls += 1;
      assert.equal(targetId, 'facebook-comment-like-1');
      assert.equal(pageToken, 'active-like-page-token');
      return { success: true };
    });
    t.mock.method(socialOutbound, 'markSent', async ({ responseBody, operationId }) => {
      assert.equal(operationId, '97777777-7777-4777-8777-777777777777');
      terminal = {
        requestHash: socialOutbound.requestHash({
          method: 'POST',
          endpoint: `/v1/social/inbox/${THREAD_LIKE}/like`,
          body: { target_message_id: MESSAGE_OLDER },
          actorUserId: USER_ADMIN,
        }),
        body: { ...responseBody },
      };
      return { status: 'sent' };
    });

    const request = {
      accessToken: token({ role: 'super_admin' }),
      headers: { 'Idempotency-Key': 'stable-social-like-1' },
      body: { target_message_id: MESSAGE_OLDER },
    };
    const first = await api('POST', `/v1/social/inbox/${THREAD_LIKE}/like`, request);
    assert.equal(first.status, 200, JSON.stringify(first.json));
    assert.deepEqual(first.json, { reacted: true, reaction: 'like' });

    const replay = await api('POST', `/v1/social/inbox/${THREAD_LIKE}/like`, request);
    assert.equal(replay.status, 200, JSON.stringify(replay.json));
    assert.deepEqual(replay.json, first.json);
    assert.equal(replay.headers.get('idempotent-replayed'), 'true');
    assert.equal(providerCalls, 1);
    assert.equal(claimCalls, 1);
  });
});
