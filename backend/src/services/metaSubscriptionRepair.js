'use strict';

// Durable Meta subscription health + repair. OAuth performs the first subscribe,
// while this service continuously proves the provider-side state and repairs
// drift/transient failures without asking a customer to reconnect. State lives in
// channel_connections.capabilities so existing installations need no new table.
const crypto = require('node:crypto');
const { adminPool, metaSessionPool } = require('../db');
const { config } = require('../config');
const channelConnections = require('./channelConnections');
const metaAdvisoryLocks = require('./metaAdvisoryLocks');
const metaGraph = require('./metaGraph');

const REPAIR_KEY = 'subscription_repair';
const VERSION = 1;

const FACEBOOK_SUBSCRIBED_FIELDS = Object.freeze([
  'leadgen',
  'messages',
  'messaging_postbacks',
  'messaging_optins',
  'messaging_referrals',
  'message_deliveries',
  'message_echoes',
  'message_reactions',
  'message_reads',
  'mention',
  'feed',
]);

// These Instagram-object webhook fields are configured once for the app in the
// Meta App Dashboard. They are intentionally separate from the per-Page OAuth
// activation below because /{page-id}/subscribed_apps rejects Instagram names.
const INSTAGRAM_APP_WEBHOOK_FIELDS = Object.freeze([
  'messages',
  'messaging_postbacks',
  'messaging_seen',
  'messaging_referral',
  'message_reactions',
  'comments',
  'live_comments',
  'mentions',
]);

// Per-tenant Instagram OAuth uses the linked Facebook Page subscription edge.
// Its readiness/repair contract therefore contains Page-valid field names only.
const INSTAGRAM_SUBSCRIBED_FIELDS = metaGraph.INSTAGRAM_PAGE_SUBSCRIBED_FIELDS;
const INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS = metaGraph.INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS;
const INSTAGRAM_BUSINESS_AUTH = 'instagram_business';

const HARD_MAX_BATCH = 10;
const HARD_MAX_LEASE_MS = 10 * 60 * 1000;
const HARD_MAX_CHECK_MS = 7 * 24 * 60 * 60 * 1000;
const RETRY_BASE_MS = 60 * 1000;
const RETRY_MAX_MS = 6 * 60 * 60 * 1000;
const INSTAGRAM_REFRESH_MIN_AGE_MS = 24 * 60 * 60 * 1000;
const INSTAGRAM_REFRESH_LEAD_MS = 14 * 24 * 60 * 60 * 1000;

function positiveInt(value, fallback, maximum = Number.MAX_SAFE_INTEGER) {
  const parsed = Number(value);
  return Math.min(
    Number.isInteger(parsed) && parsed > 0 ? parsed : fallback,
    maximum,
  );
}

function options(overrides = {}) {
  const source = { ...(config.metaSubscriptionRepair || {}) };
  for (const [key, value] of Object.entries(overrides)) {
    if (value !== undefined && value !== null) source[key] = value;
  }
  return {
    batchLimit: positiveInt(source.batchLimit, 5, HARD_MAX_BATCH),
    leaseMs: positiveInt(source.leaseMs, 120000, HARD_MAX_LEASE_MS),
    healthyCheckMs: positiveInt(
      source.healthyCheckMs, 6 * 60 * 60 * 1000, HARD_MAX_CHECK_MS,
    ),
  };
}

function requiredFields(platform, authVariant = 'facebook_page') {
  return platform === 'instagram'
    ? (authVariant === INSTAGRAM_BUSINESS_AUTH
        ? INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS
        : INSTAGRAM_SUBSCRIBED_FIELDS)
    : FACEBOOK_SUBSCRIBED_FIELDS;
}

function normalizedFields(fields) {
  return [...new Set((Array.isArray(fields) ? fields : [])
    .map(String)
    .map((field) => field.trim())
    .filter(Boolean))];
}

function missingFields(platform, fields, authVariant = 'facebook_page') {
  const found = new Set(normalizedFields(fields));
  return requiredFields(platform, authVariant).filter((field) => !found.has(field));
}

function retryBackoffMs(attempts) {
  const used = Math.max(1, Math.floor(Number(attempts) || 1));
  return Math.min(RETRY_MAX_MS, RETRY_BASE_MS * (2 ** Math.min(30, used - 1)));
}

function currentState(claim) {
  return claim && claim.state && typeof claim.state === 'object' && !Array.isArray(claim.state)
    ? claim.state
    : {};
}

function scheduledState(now = new Date()) {
  return {
    v: VERSION,
    status: 'scheduled',
    attempts: 0,
    lease_owner: null,
    lease_until: null,
    last_checked_at: null,
    next_attempt_at: now.toISOString(),
    last_error_code: null,
  };
}

function healthyState(claim, now, healthyCheckMs) {
  return {
    ...currentState(claim),
    v: VERSION,
    status: 'healthy',
    attempts: 0,
    lease_owner: null,
    lease_until: null,
    last_checked_at: now.toISOString(),
    next_attempt_at: new Date(now.getTime() + healthyCheckMs).toISOString(),
    last_error_code: null,
  };
}

function retryState(claim, now, code) {
  const attempts = (Number(currentState(claim).attempts) || 0) + 1;
  return {
    ...currentState(claim),
    v: VERSION,
    status: 'retry',
    attempts,
    lease_owner: null,
    lease_until: null,
    last_checked_at: now.toISOString(),
    next_attempt_at: new Date(now.getTime() + retryBackoffMs(attempts)).toISOString(),
    last_error_code: code,
  };
}

function blockedTokenState(claim, now) {
  return {
    ...currentState(claim),
    v: VERSION,
    status: 'blocked_token',
    lease_owner: null,
    lease_until: null,
    last_checked_at: now.toISOString(),
    next_attempt_at: null,
    last_error_code: 'token_expired',
  };
}

function publicStatus(state) {
  const value = state && typeof state === 'object' && !Array.isArray(state) ? state : {};
  if (!value.status) return null;
  const blockers = new Set([
    'permission_missing', 'provider_unavailable', 'subscriptions_incomplete', 'token_expired',
  ]);
  return {
    status: String(value.status),
    last_checked_at: value.last_checked_at || null,
    blocker: blockers.has(value.last_error_code) ? value.last_error_code : null,
  };
}

async function claimOne({
  tenantId = null,
  queryable = adminPool,
  now = new Date(),
  owner = `${process.pid}:${crypto.randomUUID()}`,
  leaseMs,
} = {}) {
  const cfg = options({ leaseMs });
  const leaseUntil = new Date(now.getTime() + cfg.leaseMs).toISOString();
  const params = [owner, now.toISOString(), leaseUntil];
  let tenantClause = '';
  if (tenantId) {
    params.push(tenantId);
    tenantClause = `AND c.tenant_id=$${params.length}`;
  }
  const { rows } = await queryable.query(
    `WITH candidate AS (
       SELECT c.id
         FROM anvatrix.channel_connections c
        WHERE c.platform IN ('facebook','instagram')
          AND c.status='active' AND c.page_token_enc IS NOT NULL
          AND COALESCE((c.capabilities#>>'{subscription_repair,next_attempt_at}')::timestamptz,
                       '-infinity'::timestamptz) <= $2::timestamptz
          AND COALESCE((c.capabilities#>>'{subscription_repair,lease_until}')::timestamptz,
                       '-infinity'::timestamptz) <= $2::timestamptz
          ${tenantClause}
        ORDER BY COALESCE((c.capabilities#>>'{subscription_repair,next_attempt_at}')::timestamptz,
                          c.created_at),c.id
        FOR UPDATE OF c SKIP LOCKED
        LIMIT 1
     )
     UPDATE anvatrix.channel_connections c
        SET capabilities=jsonb_set(
              COALESCE(c.capabilities,'{}'::jsonb),'{subscription_repair}',
              COALESCE(c.capabilities->'subscription_repair','{}'::jsonb)
                || jsonb_build_object(
                  'v',${VERSION},'status','running','lease_owner',$1::text,
                  'lease_until',$3::text,'next_attempt_at',NULL
                ),TRUE
            ),updated_at=now()
       FROM candidate
      WHERE c.id=candidate.id
      RETURNING c.id,c.tenant_id,c.platform,c.external_account_id,
                c.fb_page_id,
                c.capabilities->>'facebook_page_id' AS linked_facebook_page_id,
                c.capabilities->>'instagram_auth_variant' AS instagram_auth_variant,
                c.capabilities->'subscription_repair' AS subscription_repair`,
    params,
  );
  if (!rows[0]) return null;
  return {
    id: rows[0].id,
    tenantId: rows[0].tenant_id,
    platform: rows[0].platform,
    accountId: rows[0].external_account_id,
    authVariant: rows[0].platform === 'instagram'
      && rows[0].instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH
      ? INSTAGRAM_BUSINESS_AUTH
      : 'facebook_page',
    subscriptionAccountId: rows[0].platform === 'instagram'
      ? (rows[0].instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH
          ? rows[0].external_account_id
          : (rows[0].fb_page_id || rows[0].linked_facebook_page_id || null))
      : rows[0].external_account_id,
    owner,
    state: rows[0].subscription_repair || {},
  };
}

async function loadActiveContext(client, claim, {
  resolveConnection = channelConnections.resolveByAccount,
} = {}) {
  const selected = await client.query(
    `SELECT id,tenant_id,platform,external_account_id,fb_page_id,capabilities
       FROM anvatrix.channel_connections
      WHERE id=$1 AND tenant_id=$2 AND platform=$3 AND external_account_id=$4
        AND status='active' AND page_token_enc IS NOT NULL
        AND capabilities#>>'{subscription_repair,lease_owner}'=$5
      LIMIT 1`,
    [claim.id, claim.tenantId, claim.platform, claim.accountId, claim.owner],
  );
  const row = selected.rows[0];
  if (!row) return null;

  const resolved = await resolveConnection(claim.platform, claim.accountId, client, { fresh: true });
  if (!resolved || resolved.connectionId !== claim.id || resolved.tenantId !== claim.tenantId
      || resolved.status !== 'active' || !resolved.pageToken) return null;
  return {
    row,
    pageToken: resolved.pageToken,
    tokenGeneration: resolved.tokenGeneration,
  };
}

function clearableSubscriptionErrorSql() {
  return `(last_error IS NULL
    OR last_error LIKE 'facebook_subscription_%'
    OR last_error LIKE 'instagram_subscription_%'
    OR last_error IN ('subscribe_failed','instagram_subscribe_failed'))`;
}

async function persistHealthy(client, claim, fields, now, healthyCheckMs) {
  const state = healthyState(claim, now, healthyCheckMs);
  const result = await client.query(
    `UPDATE anvatrix.channel_connections
        SET subscribed_fields=$6::jsonb,
            capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
              '{subscription_repair}',$7::jsonb,TRUE),
            last_error=CASE WHEN ${clearableSubscriptionErrorSql()}
                            THEN NULL ELSE last_error END,
            last_synced_at=now(),updated_at=now()
      WHERE id=$1 AND tenant_id=$2 AND platform=$3 AND external_account_id=$4
        AND status='active'
        AND capabilities#>>'{subscription_repair,lease_owner}'=$5`,
    [claim.id, claim.tenantId, claim.platform, claim.accountId, claim.owner,
      JSON.stringify(normalizedFields(fields)), JSON.stringify(state)],
  );
  return result.rowCount > 0;
}

async function persistRetry(client, claim, {
  fields = null, code, publicError,
}, now) {
  const state = retryState(claim, now, code);
  const result = await client.query(
    `UPDATE anvatrix.channel_connections
        SET subscribed_fields=CASE WHEN $6::jsonb IS NULL THEN subscribed_fields ELSE $6::jsonb END,
            capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
              '{subscription_repair}',$7::jsonb,TRUE),
            last_error=$8,updated_at=now()
      WHERE id=$1 AND tenant_id=$2 AND platform=$3 AND external_account_id=$4
        AND status='active'
        AND capabilities#>>'{subscription_repair,lease_owner}'=$5`,
    [claim.id, claim.tenantId, claim.platform, claim.accountId, claim.owner,
      fields == null ? null : JSON.stringify(normalizedFields(fields)),
      JSON.stringify(state), publicError],
  );
  return result.rowCount > 0;
}

async function persistTokenExpired(client, claim, tokenGeneration, now, {
  markStatusByAccount = channelConnections.markStatusByAccount,
} = {}) {
  const state = blockedTokenState(claim, now);
  try {
    return await markStatusByAccount(
      claim.platform,
      claim.accountId,
      'token_expired',
      'subscription_repair_token_expired',
      {
        tenantId: claim.tenantId,
        connectionId: claim.id,
        tokenGeneration,
        // This hook runs under the same row lock and transaction as the exact-token status
        // update. Losing the repair lease aborts the whole transaction, so an obsolete worker
        // can never park a connection without also owning the blocked repair state.
        afterUpdate: async (lockedClient) => {
          const result = await lockedClient.query(
            `UPDATE anvatrix.channel_connections
                SET capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
                      '{subscription_repair}',$6::jsonb,TRUE),updated_at=now()
              WHERE id=$1 AND tenant_id=$2 AND platform=$3 AND external_account_id=$4
                AND status='token_expired'
                AND capabilities#>>'{subscription_repair,lease_owner}'=$5`,
            [claim.id, claim.tenantId, claim.platform, claim.accountId, claim.owner,
              JSON.stringify(state)],
          );
          if (!result.rowCount) {
            const error = new Error('subscription_repair_lease_lost');
            error.code = 'subscription_repair_lease_lost';
            throw error;
          }
        },
      },
      client,
    );
  } catch (error) {
    if (error && error.code === 'subscription_repair_lease_lost') {
      return { ok: false, stale: true };
    }
    throw error;
  }
}

function isPermissionError(error) {
  return error && (error.status === 403 || error.code === 10
    || (Number(error.code) >= 200 && Number(error.code) <= 299));
}

function subscriptionTargetId(claim, context) {
  if (!claim || claim.platform !== 'instagram') return claim && claim.accountId;
  if (claim.authVariant === INSTAGRAM_BUSINESS_AUTH) return String(claim.accountId);
  if (claim.subscriptionAccountId != null
      && String(claim.subscriptionAccountId).trim() !== '') {
    return String(claim.subscriptionAccountId);
  }
  const row = context && context.row && typeof context.row === 'object' ? context.row : {};
  const capabilities = row.capabilities && typeof row.capabilities === 'object'
    && !Array.isArray(row.capabilities)
    ? row.capabilities
    : {};
  const target = row.fb_page_id || capabilities.facebook_page_id;
  return target == null || String(target).trim() === '' ? null : String(target);
}

async function refreshInstagramTokenIfDue(
  claim,
  context,
  client,
  at,
  dependencies = {},
) {
  if (claim.platform !== 'instagram' || claim.authVariant !== INSTAGRAM_BUSINESS_AUTH) {
    return context.pageToken;
  }
  const capabilities = context.row && context.row.capabilities
    && typeof context.row.capabilities === 'object'
    ? context.row.capabilities
    : {};
  const expiresAt = Date.parse(capabilities.token_expires_at || '');
  const refreshedAt = Date.parse(capabilities.token_refreshed_at || '');
  if (!Number.isFinite(expiresAt) || !Number.isFinite(refreshedAt)) return context.pageToken;
  if (at.getTime() - refreshedAt < INSTAGRAM_REFRESH_MIN_AGE_MS
      || expiresAt - at.getTime() > INSTAGRAM_REFRESH_LEAD_MS) return context.pageToken;

  const refresh = dependencies.refreshInstagramLongLivedToken
    || metaGraph.refreshInstagramLongLivedToken;
  const rotated = await refresh(context.pageToken);
  const nextExpiresAt = rotated.expiresIn
    ? new Date(at.getTime() + Number(rotated.expiresIn) * 1000).toISOString()
    : capabilities.token_expires_at;
  const rotate = dependencies.rotateInstagramDirectToken
    || channelConnections.rotateInstagramDirectToken;
  await rotate(claim.tenantId, claim.accountId, {
    accessToken: rotated.accessToken,
    expiresAt: nextExpiresAt,
    refreshedAt: at.toISOString(),
    connectionId: claim.id,
  }, client);
  context.pageToken = rotated.accessToken;
  context.row.capabilities = {
    ...capabilities,
    token_expires_at: nextExpiresAt,
    token_refreshed_at: at.toISOString(),
  };
  return context.pageToken;
}

async function processClaim(claim, {
  sessionPool = metaSessionPool,
  now = () => new Date(),
  healthyCheckMs,
  dependencies = {},
} = {}) {
  const at = now();
  const cfg = options({ healthyCheckMs });
  const client = await sessionPool.connect();
  const accountKeys = [metaAdvisoryLocks.accountKey(claim.platform, claim.accountId)];
  const claimedSubscriptionTarget = subscriptionTargetId(claim, null);
  if (claim.platform === 'instagram' && claim.authVariant !== INSTAGRAM_BUSINESS_AUTH
      && claimedSubscriptionTarget) {
    accountKeys.push(metaAdvisoryLocks.accountKey('facebook', claimedSubscriptionTarget));
  }
  let releaseError = null;
  try {
    return await metaAdvisoryLocks.withSessionLocks(client, accountKeys, async () => {
      const context = await (dependencies.loadActiveContext || loadActiveContext)(
        client, claim, dependencies,
      );
      if (!context) return 'stale_generation';

      const fetchFields = dependencies.fetchSubscribedFields || metaGraph.fetchSubscribedFields;
      const directInstagram = claim.platform === 'instagram'
        && claim.authVariant === INSTAGRAM_BUSINESS_AUTH;
      const subscribe = claim.platform === 'instagram'
        ? (directInstagram
            ? (dependencies.subscribeInstagramBusinessFields
              || metaGraph.subscribeInstagramBusinessFields)
            : (dependencies.subscribeInstagramFields || metaGraph.subscribeInstagramFields))
        : (dependencies.subscribePageFields || metaGraph.subscribePageFields);
      const subscriptionTarget = subscriptionTargetId(claim, context);
      let fields = null;
      try {
        await refreshInstagramTokenIfDue(claim, context, client, at, dependencies);
        if (!subscriptionTarget) {
          throw new Error(directInstagram
            ? 'Instagram professional account id is missing'
            : 'linked Facebook Page id is missing');
        }
        const graphOptions = directInstagram
          ? {
            authVariant: INSTAGRAM_BUSINESS_AUTH,
            // graph.instagram.com exposes no per-app field readback; presence of
            // our own app row plus this required set is the verification contract.
            fallbackFields: requiredFields(claim.platform, claim.authVariant),
          }
          : undefined;
        fields = normalizedFields(await fetchFields(
          subscriptionTarget, context.pageToken, graphOptions,
        ));
        if (missingFields(claim.platform, fields, claim.authVariant).length) {
          const requestedFields = normalizedFields([
            ...fields,
            ...requiredFields(claim.platform, claim.authVariant),
          ]);
          await subscribe(subscriptionTarget, context.pageToken, requestedFields);
          fields = normalizedFields(await fetchFields(
            subscriptionTarget, context.pageToken, graphOptions,
          ));
        }
        const missing = missingFields(claim.platform, fields, claim.authVariant);
        if (missing.length) {
          const prefix = claim.platform === 'instagram' ? 'instagram' : 'facebook';
          const persisted = await persistRetry(client, claim, {
            fields,
            code: 'subscriptions_incomplete',
            publicError: `${prefix}_subscription_incomplete:${missing.join(',')}`,
          }, at);
          return persisted ? 'retry' : 'lease_lost';
        }
        const persisted = await persistHealthy(client, claim, fields, at, cfg.healthyCheckMs);
        return persisted ? 'healthy' : 'lease_lost';
      } catch (error) {
        const permission = isPermissionError(error);
        // Meta commonly labels permission errors as OAuthException too. Only
        // classify that broad type as token death after explicit permission
        // codes/status have been excluded.
        if (!permission && metaGraph.isTokenError(error)) {
          const expired = await persistTokenExpired(
            client,
            claim,
            context.tokenGeneration,
            at,
            dependencies,
          );
          if (expired.ok) return 'blocked_token';

          // OAuth reconnect/token rotation won the race. Do not park the replacement token;
          // retain (or, if the reconnect preserved our lease, write) a normal retry schedule.
          const retry = await persistRetry(client, claim, {
            fields,
            code: 'token_generation_changed',
            publicError: null,
          }, at);
          return retry ? 'retry' : 'lease_lost';
        }
        const prefix = claim.platform === 'instagram' ? 'instagram' : 'facebook';
        const persisted = await persistRetry(client, claim, {
          fields,
          code: permission ? 'permission_missing' : 'provider_unavailable',
          publicError: `${prefix}_subscription_${permission ? 'permission_missing' : 'repair_failed'}`,
        }, at);
        return persisted ? 'retry' : 'lease_lost';
      }
    });
  } catch (error) {
    releaseError = error;
    throw error;
  } finally {
    client.release(releaseError || undefined);
  }
}

async function processOne(opts = {}) {
  const at = typeof opts.now === 'function' ? opts.now() : new Date();
  // `pool` remains a backward-compatible alias for claim/read queries only.
  // Session-scoped locks always use the explicitly direct sessionPool default.
  const queryPool = opts.queryPool || opts.pool || adminPool;
  const claim = await claimOne({
    tenantId: opts.tenantId || null,
    queryable: queryPool,
    now: at,
    owner: opts.owner,
    leaseMs: opts.leaseMs,
  });
  if (!claim) return 'empty';
  return processClaim(claim, {
    ...opts,
    sessionPool: opts.sessionPool || metaSessionPool,
    now: () => at,
  });
}

module.exports = {
  REPAIR_KEY,
  VERSION,
  FACEBOOK_SUBSCRIBED_FIELDS,
  INSTAGRAM_APP_WEBHOOK_FIELDS,
  INSTAGRAM_SUBSCRIBED_FIELDS,
  INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
  requiredFields,
  missingFields,
  normalizedFields,
  retryBackoffMs,
  scheduledState,
  healthyState,
  retryState,
  blockedTokenState,
  publicStatus,
  claimOne,
  loadActiveContext,
  persistHealthy,
  persistRetry,
  persistTokenExpired,
  isPermissionError,
  subscriptionTargetId,
  refreshInstagramTokenIfDue,
  processClaim,
  processOne,
};
