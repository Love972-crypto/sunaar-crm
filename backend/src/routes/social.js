'use strict';
// ============================================================================
// Social channel connections (Day 111 · Phase 3) — tenant-facing connect/read/disconnect for the
// shared Anvatrix Meta App. Admin-tier only. The Page access token is AES-256-GCM encrypted at
// rest; the GET never returns it (only whether one is set). Per docs/META-SHARED-APP-DECISION.md.
//
// adminPool + an explicit tenant filter (inside services/channelConnections) — the SAME pattern
// settings.js uses for tenant_comms_config; channel_connections is also read PRE-AUTH on the shared
// webhook, so it never relies on the RLS req.db pool here.
// ============================================================================
const express = require('express');
const crypto = require('node:crypto');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const { authRequired, requireRole } = require('../middleware/auth');
const { ipGate } = require('../middleware/ipGate');
const { applyScope } = require('../middleware/scope');
const { isConfigured } = require('../services/encrypt');
const { config } = require('../config');
const channelConnections = require('../services/channelConnections');
const oauthStore = require('../services/facebookOAuthStore');
const metaGraph = require('../services/metaGraph');
const logger = require('../logger');
const { adminPool, metaSessionPool } = require('../db');
const realtime = require('../services/realtime');
const socialEventSweeper = require('../jobs/socialEventSweeper');
const leadgenSweeper = require('../jobs/leadgenSweeper');
const socialOutbound = require('../services/socialOutbound');
const socialIdentity = require('../services/socialIdentity');
const metaCompliance = require('../services/metaCompliance');
const metaAdvisoryLocks = require('../services/metaAdvisoryLocks');
const metaHistoryBackfill = require('../services/metaHistoryBackfill');
const metaWebhookSpool = require('../services/metaWebhookSpool');
const metaSubscriptionRepair = require('../services/metaSubscriptionRepair');
const metaIngestHealth = require('../services/metaIngestHealth');
const {
  FACEBOOK_REQUIRED_PERMISSIONS,
  FACEBOOK_REQUIRED_PAGE_TASKS,
  INSTAGRAM_REQUIRED_PERMISSIONS,
  INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS,
  INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
  INSTAGRAM_REQUIRED_PAGE_TASKS,
  WITHHELD_FACEBOOK_COMMENT_SCOPES,
  WITHHELD_INSTAGRAM_COMMENT_SCOPES,
} = require('../services/metaPermissions');

const router = express.Router();

const FB_PAGE_ID_RE = /^\d{5,25}$/;
const metaRetrySchema = z.object({}).strict();
const OAUTH_TTL_MS = 10 * 60 * 1000;
const OAUTH_RESULT_TTL_MS = 30 * 60 * 1000;
const META_OAUTH_RESULT_DIGEST_KEY = '__meta_oauth_result_digest_v1';
const META_SESSION_LOCK_MAX_ATTEMPTS = 2;
const STANDARD_MESSAGING_WINDOW_MS = 24 * 60 * 60 * 1000;
const FACEBOOK_SUBSCRIBED_FIELDS = metaSubscriptionRepair.FACEBOOK_SUBSCRIBED_FIELDS;
const INSTAGRAM_SUBSCRIBED_FIELDS = metaSubscriptionRepair.INSTAGRAM_SUBSCRIBED_FIELDS;
const INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS = metaGraph.INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS;
const INSTAGRAM_AUTH_VARIANT_KEY = 'instagram_auth_variant';
const INSTAGRAM_BUSINESS_AUTH = 'instagram_business';
const INSTAGRAM_PAGE_AUTH = 'facebook_page';

function hasPageTask(tasks, required) {
  const normalized = Array.isArray(tasks) ? tasks.map(String) : [];
  return normalized.includes(required)
    || normalized.includes(`PROFILE_PLUS_${required}`)
    || normalized.includes('MANAGE');
}

function oauthRedirectUri() {
  return `${config.apiBaseUrl}/v1/social/facebook/oauth/callback`;
}

function instagramBusinessRedirectUri() {
  return `${config.apiBaseUrl}/v1/social/instagram/oauth/callback`;
}

const META_APP_RETURN_PATHS = Object.freeze({
  facebook: '/app/social/facebook-connect',
  instagram: '/app/social/instagram-connect',
});

function normalizeMetaTarget(value) {
  return value === 'instagram' ? 'instagram' : 'facebook';
}

function oauthStateTarget(state) {
  return String(state || '').startsWith('ig_') ? 'instagram' : 'facebook';
}

function oauthStateAuthVariant(state) {
  return String(state || '').startsWith('ig_business_')
    ? INSTAGRAM_BUSINESS_AUTH
    : INSTAGRAM_PAGE_AUTH;
}

function instagramAuthVariant(rowOrCapabilities) {
  if (!rowOrCapabilities || typeof rowOrCapabilities !== 'object') {
    return INSTAGRAM_PAGE_AUTH;
  }
  const capabilities = rowOrCapabilities.capabilities
    && typeof rowOrCapabilities.capabilities === 'object'
    ? rowOrCapabilities.capabilities
    : rowOrCapabilities;
  return capabilities[INSTAGRAM_AUTH_VARIANT_KEY] === INSTAGRAM_BUSINESS_AUTH
    ? INSTAGRAM_BUSINESS_AUTH
    : INSTAGRAM_PAGE_AUTH;
}

function instagramBusinessLoginConfigured(meta = config.meta || {}) {
  return !!(meta.instagramAppId && meta.instagramAppSecret && meta.verifyToken);
}

function metaLoginConfigId(meta, target) {
  const value = target === 'instagram'
    ? meta.instagramLoginConfigId
    : (meta.facebookLoginConfigId || meta.loginConfigId);
  const normalized = value == null ? '' : String(value).trim();
  return normalized || null;
}

function metaLoginConfigurationsDistinct(meta) {
  const facebookId = metaLoginConfigId(meta, 'facebook');
  const instagramId = metaLoginConfigId(meta, 'instagram');
  return !facebookId || !instagramId || facebookId !== instagramId;
}

function metaBusinessLoginConfigured(meta, target) {
  return !!metaLoginConfigId(meta, target) && metaLoginConfigurationsDistinct(meta);
}

function metaOauthScopes(meta, target) {
  return target === 'instagram'
    ? (meta.instagramOauthScopes || [])
    : (meta.facebookOauthScopes || meta.oauthScopes || []);
}

function buildMetaReturnUrl(target, params = {}) {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) {
    if (value != null && String(value).length > 0) query.set(key, String(value));
  }
  const encoded = query.toString();
  const base = String(config.appBaseUrl || '').replace(/\/+$/, '');
  const path = META_APP_RETURN_PATHS[normalizeMetaTarget(target)];
  const suffix = encoded ? `?${encoded}` : '';
  // The real path lets Android/iOS verified links open the native app. The same route in the
  // fragment lets Flutter web's default hash router land correctly instead of falling back to `/`.
  return `${base}${path}${suffix}#${path}${suffix}`;
}

function buildFacebookReturnUrl(params = {}) {
  return buildMetaReturnUrl('facebook', params);
}

function sanitizePages(pages) {
  return (pages || []).map((p) => ({
    id: p.id,
    name: p.name,
    tasks: Array.isArray(p.tasks) ? p.tasks : [],
    perms: Array.isArray(p.perms) ? p.perms : [],
    instagram: p.instagram && p.instagram.id ? {
      id: String(p.instagram.id),
      username: p.instagram.username || null,
      profile_picture_url: p.instagram.profilePictureUrl || p.instagram.profile_picture_url || null,
    } : null,
  }));
}

function selectPage(pages, pageId) {
  if (!Array.isArray(pages) || pages.length === 0) return null;
  if (pageId) return pages.find((p) => p.id === String(pageId)) || null;
  return pages.length === 1 ? pages[0] : null;
}

function metaOAuthResultDigest({ target, tenantId, userId, accountId, resultId }) {
  return crypto.createHash('sha256').update([
    'anvatrix-meta-oauth-result-v1',
    String(target || ''),
    String(tenantId || ''),
    String(userId || ''),
    String(accountId || ''),
    String(resultId || ''),
  ].join('\0'), 'utf8').digest('hex');
}

function timingSafeDigestEqual(left, right) {
  if (!/^[a-f0-9]{64}$/i.test(String(left || ''))
      || !/^[a-f0-9]{64}$/i.test(String(right || ''))) return false;
  return crypto.timingSafeEqual(
    Buffer.from(String(left), 'hex'),
    Buffer.from(String(right), 'hex'),
  );
}

function metaOAuthResultApplied(row, {
  target, tenantId, userId, resultId,
}) {
  if (!row) return false;
  const accountId = target === 'instagram'
    ? row.ig_business_id
    : row.fb_page_id;
  if (!accountId) return false;
  const capabilities = row.capabilities && typeof row.capabilities === 'object'
    ? row.capabilities
    : {};
  const expected = metaOAuthResultDigest({
    target, tenantId, userId, accountId, resultId,
  });
  return timingSafeDigestEqual(
    capabilities[META_OAUTH_RESULT_DIGEST_KEY],
    expected,
  );
}

function metaWorkerReadiness() {
  const enabled = {
    leadgen: config.leadgen && config.leadgen.sweeperEnabled !== false,
    social_inbox: config.socialInbox && config.socialInbox.sweeperEnabled !== false,
    webhook_spool: config.metaWebhookSpool && config.metaWebhookSpool.sweeperEnabled !== false,
    subscription_repair: config.metaSubscriptionRepair
      && config.metaSubscriptionRepair.sweeperEnabled !== false,
  };
  return {
    ...enabled,
    ready: Object.values(enabled).every(Boolean),
    missing: Object.entries(enabled).filter(([, value]) => !value).map(([key]) => key),
  };
}

function targetWorkerReadiness(workerReadiness, target) {
  const required = target === 'instagram'
    ? ['social_inbox', 'webhook_spool', 'subscription_repair']
    : ['leadgen', 'social_inbox', 'webhook_spool', 'subscription_repair'];
  const missing = required.filter((worker) => workerReadiness[worker] !== true);
  return {
    ...workerReadiness,
    ready: missing.length === 0,
    missing,
  };
}

function publicConnectionError(row) {
  return row && row.last_error ? 'connection_attention_required' : null;
}

// Revoked/deauthorized rows are retained internally as token-free tombstones so
// signed Meta compliance callbacks can be scoped to the exact connection
// generation. They are not a tenant-visible connection and must never leak the
// previous Page/account identity back into a fresh onboarding screen.
function publicMetaConnectionRow(row) {
  if (!row) return null;
  const status = String(row.status || '').trim().toLowerCase();
  return status === 'active' || status === 'token_expired' ? row : null;
}

// Masked view — NEVER returns the page token, only whether one is stored.
function shapeFacebook(row, {
  deploymentReady = true,
  ingestHealth = metaIngestHealth.emptyHealth(true),
  workerReadiness = targetWorkerReadiness(metaWorkerReadiness(), 'facebook'),
} = {}) {
  const publicRow = publicMetaConnectionRow(row);
  const connected = !!(publicRow && publicRow.status === 'active'
    && publicRow.fb_page_id && publicRow.page_token_enc);
  const scopes = publicRow && Array.isArray(publicRow.scopes) ? publicRow.scopes : [];
  const subscribedFields = publicRow && Array.isArray(publicRow.subscribed_fields)
    ? publicRow.subscribed_fields : [];
  const capabilities = publicRow && publicRow.capabilities
    && typeof publicRow.capabilities === 'object'
    ? publicRow.capabilities
    : {};
  const publicCapabilities = { ...capabilities };
  delete publicCapabilities[metaCompliance.META_USER_REF_KEY];
  delete publicCapabilities[metaHistoryBackfill.HISTORY_KEY];
  delete publicCapabilities[metaSubscriptionRepair.REPAIR_KEY];
  delete publicCapabilities[META_OAUTH_RESULT_DIGEST_KEY];
  const historyBackfill = metaHistoryBackfill.publicStatus(
    capabilities[metaHistoryBackfill.HISTORY_KEY],
  );
  const pageTasks = Array.isArray(capabilities.page_tasks) ? capabilities.page_tasks : [];
  const missingPermissions = FACEBOOK_REQUIRED_PERMISSIONS.filter((p) => !scopes.includes(p));
  const missingSubscriptions = FACEBOOK_SUBSCRIBED_FIELDS.filter((p) => !subscribedFields.includes(p));
  const missingPageTasks = FACEBOOK_REQUIRED_PAGE_TASKS.filter(
    (task) => !hasPageTask(pageTasks, task),
  );
  const metaAppConfigured = !!(config.meta && config.meta.appId
    && config.meta.appSecret && config.meta.verifyToken);
  const encryptionReady = isConfigured();
  const facebookWorkersReady = workerReadiness.ready === true;
  const meta = config.meta || {};
  const facebookBusinessLoginConfigured = metaBusinessLoginConfigured(meta, 'facebook');
  const operationsReady = connected && metaAppConfigured && encryptionReady && deploymentReady
    && facebookWorkersReady
    && missingPermissions.length === 0
    && missingSubscriptions.length === 0 && missingPageTasks.length === 0
    && !(publicRow && publicRow.last_error)
    && ingestHealth.needs_action !== true;
  const publicTrafficApproved = !!(config.meta && config.meta.publicTrafficApproved);
  return {
    connected,
    status: (publicRow && publicRow.status) || null,
    page_id: (publicRow && publicRow.fb_page_id) || null,
    page_name: (publicRow && publicRow.fb_page_name) || null,
    page_token_set: !!(publicRow && publicRow.page_token_enc),
    permissions: scopes,
    required_permissions: FACEBOOK_REQUIRED_PERMISSIONS,
    missing_permissions: missingPermissions,
    page_tasks: pageTasks,
    required_page_tasks: FACEBOOK_REQUIRED_PAGE_TASKS,
    missing_page_tasks: missingPageTasks,
    subscribed_fields: subscribedFields,
    required_subscribed_fields: FACEBOOK_SUBSCRIBED_FIELDS,
    missing_subscribed_fields: missingSubscriptions,
    capabilities: publicCapabilities,
    history_backfill: historyBackfill,
    subscription_health: metaSubscriptionRepair.publicStatus(
      capabilities[metaSubscriptionRepair.REPAIR_KEY],
    ),
    ingest_health: ingestHealth,
    last_error: publicConnectionError(publicRow),
    last_synced_at: (publicRow && publicRow.last_synced_at) || null,
    operations_ready: operationsReady,
    public_traffic_approved: publicTrafficApproved,
    business_login_configured: facebookBusinessLoginConfigured,
    // Development retains the explicit-scope fallback. External client
    // onboarding is production-ready only with the reviewed Business Login
    // configuration that owns the consent contract.
    production_ready: operationsReady && publicTrafficApproved
      && facebookBusinessLoginConfigured,
    deployment_ready: deploymentReady,
    workers_ready: facebookWorkersReady,
    missing_workers: workerReadiness.missing,
    encryption_ready: encryptionReady,
    // The shared-app webhook is platform-level (NO tenant id in the URL) — same for every tenant.
    webhook_url: `${config.apiBaseUrl}/v1/webhooks/meta`,
    // Whether the server has the shared Meta App secret + verify token set (owner env). The UI shows
    // an honest "connect available after Meta setup" hint when false.
    meta_app_configured: metaAppConfigured,
  };
}

// Instagram has its own response contract and never reads or nests Facebook state.
function shapeInstagram(row, {
  deploymentReady = true,
  ingestHealth = metaIngestHealth.emptyHealth(true),
  workerReadiness = targetWorkerReadiness(metaWorkerReadiness(), 'instagram'),
} = {}) {
  const publicRow = publicMetaConnectionRow(row);
  const connected = !!(publicRow && publicRow.status === 'active'
    && publicRow.ig_business_id && publicRow.page_token_enc);
  const scopes = publicRow && Array.isArray(publicRow.scopes) ? publicRow.scopes : [];
  const subscribedFields = publicRow && Array.isArray(publicRow.subscribed_fields)
    ? publicRow.subscribed_fields
    : [];
  const capabilities = publicRow && publicRow.capabilities
    && typeof publicRow.capabilities === 'object'
    ? publicRow.capabilities
    : {};
  const authVariant = publicRow ? instagramAuthVariant(capabilities) : null;
  const direct = authVariant === INSTAGRAM_BUSINESS_AUTH;
  const pageTasks = Array.isArray(capabilities.page_tasks) ? capabilities.page_tasks : [];
  const requiredPermissions = direct
    ? INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS
    : INSTAGRAM_REQUIRED_PERMISSIONS;
  const requiredPagePermissions = direct ? [] : INSTAGRAM_REQUIRED_PAGE_PERMISSIONS;
  const requiredPageTasks = direct ? [] : INSTAGRAM_REQUIRED_PAGE_TASKS;
  const requiredSubscriptions = direct
    ? INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS
    : INSTAGRAM_SUBSCRIBED_FIELDS;
  const missingPermissions = requiredPermissions.filter(
    (permission) => !scopes.includes(permission),
  );
  const missingPagePermissions = requiredPagePermissions.filter(
    (permission) => !scopes.includes(permission),
  );
  const missingPageTasks = requiredPageTasks.filter(
    (task) => !hasPageTask(pageTasks, task),
  );
  const missingSubscriptions = requiredSubscriptions.filter(
    (field) => !subscribedFields.includes(field),
  );
  const meta = config.meta || {};
  const sharedMetaAppConfigured = !!(meta.appId && meta.appSecret && meta.verifyToken);
  const facebookPageLoginConfigured = sharedMetaAppConfigured
    && metaBusinessLoginConfigured(meta, 'instagram');
  const directLoginConfigured = instagramBusinessLoginConfigured(meta);
  const metaAppConfigured = direct ? directLoginConfigured : sharedMetaAppConfigured;
  const encryptionReady = isConfigured();
  const businessLoginConfigured = directLoginConfigured || facebookPageLoginConfigured;
  const activeBusinessLoginConfigured = direct
    ? directLoginConfigured
    : facebookPageLoginConfigured;
  const operationsReady = connected && metaAppConfigured && encryptionReady
    && deploymentReady && workerReadiness.ready === true
    && missingPermissions.length === 0 && missingPagePermissions.length === 0
    && missingPageTasks.length === 0 && missingSubscriptions.length === 0
    && !(publicRow && publicRow.last_error) && ingestHealth.needs_action !== true;
  const publicTrafficApproved = direct
    ? meta.instagramPublicTrafficApproved === true
    : meta.publicTrafficApproved === true;
  return {
    connected,
    status: (publicRow && publicRow.status) || null,
    business_id: (publicRow && (publicRow.ig_business_id || publicRow.external_account_id)) || null,
    username: (publicRow && publicRow.ig_username) || null,
    connection_method: authVariant,
    requires_facebook_page: !!publicRow && !direct,
    instagram_business_login_configured: directLoginConfigured,
    facebook_page_login_configured: facebookPageLoginConfigured,
    page_token_set: !!(publicRow && publicRow.page_token_enc),
    permissions: scopes,
    required_permissions: requiredPermissions,
    missing_permissions: missingPermissions,
    required_page_permissions: requiredPagePermissions,
    missing_page_permissions: missingPagePermissions,
    page_tasks: pageTasks,
    required_page_tasks: requiredPageTasks,
    missing_page_tasks: missingPageTasks,
    subscribed_fields: subscribedFields,
    required_subscribed_fields: requiredSubscriptions,
    missing_subscribed_fields: missingSubscriptions,
    last_error: publicConnectionError(publicRow),
    last_synced_at: (publicRow && publicRow.last_synced_at) || null,
    operations_ready: operationsReady,
    public_traffic_approved: publicTrafficApproved,
    business_login_configured: businessLoginConfigured,
    production_ready: operationsReady && publicTrafficApproved
      && activeBusinessLoginConfigured,
    deployment_ready: deploymentReady,
    workers_ready: workerReadiness.ready === true,
    missing_workers: workerReadiness.missing,
    encryption_ready: encryptionReady,
    ingest_health: ingestHealth,
    history_backfill: metaHistoryBackfill.publicStatus(
      capabilities[metaHistoryBackfill.HISTORY_KEY],
    ),
    subscription_health: metaSubscriptionRepair.publicStatus(
      capabilities[metaSubscriptionRepair.REPAIR_KEY],
    ),
    webhook_url: `${config.apiBaseUrl}/v1/webhooks/meta`,
    meta_app_configured: metaAppConfigured,
  };
}

async function metaInfrastructureReadiness(target) {
  const [channelReady, oauthReady, inboxReady, leadgenReady, webhookSpoolReady] = await Promise.all([
    channelConnections.tableReady(),
    oauthStore.tableReady(),
    socialEventSweeper.tableReady(),
    target === 'instagram' ? Promise.resolve(true) : leadgenSweeper.tableReady(),
    metaWebhookSpool.tableReady(),
  ]);
  const missingMigrations = [];
  if (!channelReady) missingMigrations.push('migrate-channel-connections.sql');
  if (!oauthReady) missingMigrations.push('migrate-facebook-oauth-sessions.sql');
  if (!inboxReady) missingMigrations.push('migrate-social-inbox.sql');
  if (!leadgenReady) missingMigrations.push('migrate-ai-inbound-jobs.sql');
  if (!webhookSpoolReady) missingMigrations.push('migrate-meta-webhook-spool.sql');
  const workers = metaWorkerReadiness();
  return {
    channelReady,
    oauthReady,
    inboxReady,
    leadgenReady,
    webhookSpoolReady,
    ready: channelReady && oauthReady && inboxReady && leadgenReady && webhookSpoolReady,
    missingMigrations,
    workers,
  };
}

function targetInfrastructureReadiness(infrastructure, target) {
  const required = target === 'instagram'
    ? [
        ['channelReady', 'migrate-channel-connections.sql'],
        ['oauthReady', 'migrate-facebook-oauth-sessions.sql'],
        ['inboxReady', 'migrate-social-inbox.sql'],
        ['webhookSpoolReady', 'migrate-meta-webhook-spool.sql'],
      ]
    : [
        ['channelReady', 'migrate-channel-connections.sql'],
        ['oauthReady', 'migrate-facebook-oauth-sessions.sql'],
        ['inboxReady', 'migrate-social-inbox.sql'],
        ['leadgenReady', 'migrate-ai-inbound-jobs.sql'],
        ['webhookSpoolReady', 'migrate-meta-webhook-spool.sql'],
      ];
  const missingMigrations = required
    .filter(([key]) => infrastructure[key] !== true)
    .map(([, migration]) => migration);
  return {
    ready: missingMigrations.length === 0,
    missingMigrations,
    workers: targetWorkerReadiness(infrastructure.workers, target),
  };
}

// GET /v1/social/facebook — masked connection state.
async function getMetaConnection(req, res, next, target) {
  try {
    const infrastructure = await metaInfrastructureReadiness(target);
    const targetInfrastructure = targetInfrastructureReadiness(infrastructure, target);
    const queueHealthReady = infrastructure.channelReady && infrastructure.inboxReady
      && (target === 'instagram' || infrastructure.leadgenReady);
    if (!infrastructure.channelReady) {
      return res.json({
        [target]: target === 'instagram'
          ? shapeInstagram(null, {
              deploymentReady: false,
              ingestHealth: metaIngestHealth.emptyHealth(false),
              workerReadiness: targetInfrastructure.workers,
            })
          : shapeFacebook(null, {
              deploymentReady: false,
              ingestHealth: metaIngestHealth.emptyHealth(false),
              workerReadiness: targetInfrastructure.workers,
            }),
        not_migrated: true,
        missing_migrations: targetInfrastructure.missingMigrations,
      });
    }
    const [row, ingestHealth] = await Promise.all([
      channelConnections.getForTenant(req.auth.tenantId, target),
      queueHealthReady
        ? metaIngestHealth.getHealth(req.auth.tenantId, adminPool, { platform: target })
        : Promise.resolve(metaIngestHealth.emptyHealth(false)),
    ]);
    return res.json({
      [target]: target === 'instagram'
        ? shapeInstagram(row, {
            deploymentReady: targetInfrastructure.ready,
            ingestHealth,
            workerReadiness: targetInfrastructure.workers,
          })
        : shapeFacebook(row, {
            deploymentReady: targetInfrastructure.ready,
            ingestHealth,
            workerReadiness: targetInfrastructure.workers,
          }),
      not_migrated: !targetInfrastructure.ready,
      missing_migrations: targetInfrastructure.missingMigrations,
    });
  } catch (e) {
    return next(e);
  }
}

router.get('/facebook', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => getMetaConnection(req, res, next, 'facebook'));
router.get('/instagram', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => getMetaConnection(req, res, next, 'instagram'));

// Explicitly requeue only terminal rows attached to the tenant's current Meta
// connection generations. Ownership-changed and old-generation rows are never
// eligible, and the response contains counts only.
async function retryMetaFailed(req, res, next, target) {
  const parsed = metaRetrySchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  try {
    const infrastructure = await metaInfrastructureReadiness(target);
    const queueReady = infrastructure.channelReady && infrastructure.inboxReady
      && (target === 'instagram' || infrastructure.leadgenReady);
    if (!queueReady) {
      const queueMigrations = new Set([
        'migrate-channel-connections.sql',
        'migrate-social-inbox.sql',
        ...(target === 'facebook' ? ['migrate-ai-inbound-jobs.sql'] : []),
      ]);
      return res.status(503).json({
        error: 'not_migrated',
        missing_migrations: infrastructure.missingMigrations.filter((name) => queueMigrations.has(name)),
      });
    }
    const outcome = await metaIngestHealth.retryFailed(
      req.auth.tenantId, adminPool, { platform: target },
    );
    return res.json(outcome);
  } catch (error) {
    return next(error);
  }
}

router.post('/facebook/retry-failed', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => retryMetaFailed(req, res, next, 'facebook'));
router.post('/instagram/retry-failed', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => retryMetaFailed(req, res, next, 'instagram'));

// POST /v1/social/facebook/oauth/start — create a short-lived OAuth state and return the Meta
// login URL. The final callback is public, but this start step is admin-authenticated.
async function startMetaOAuth(req, res, next, target, forcedLoginMethod = null) {
  const parsed = fbOAuthStartSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const meta = config.meta || {};
  const loginMethod = target === 'instagram'
    ? (forcedLoginMethod || parsed.data.login_method || INSTAGRAM_PAGE_AUTH)
    : INSTAGRAM_PAGE_AUTH;
  const directInstagram = target === 'instagram' && loginMethod === INSTAGRAM_BUSINESS_AUTH;
  const loginConfigId = metaLoginConfigId(meta, target);
  if (directInstagram) {
    if (!instagramBusinessLoginConfigured(meta)) {
      return res.status(503).json({ error: 'instagram_business_login_not_configured' });
    }
  } else if (!meta.appId || !meta.appSecret || !meta.verifyToken) {
    return res.status(503).json({ error: 'meta_app_not_configured' });
  }
  if (!directInstagram && config.isProd && !loginConfigId) {
    return res.status(503).json({ error: 'meta_business_login_not_configured' });
  }
  if (!directInstagram && config.isProd && !metaLoginConfigurationsDistinct(meta)) {
    return res.status(503).json({ error: 'meta_business_login_configs_not_distinct' });
  }
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    const infrastructure = await metaInfrastructureReadiness(target);
    const targetInfrastructure = targetInfrastructureReadiness(infrastructure, target);
    if (!targetInfrastructure.ready) {
      return res.status(503).json({
        error: 'not_migrated',
        missing_migrations: targetInfrastructure.missingMigrations,
      });
    }
    if (!targetInfrastructure.workers.ready) {
      return res.status(503).json({
        error: 'meta_workers_disabled',
        missing_workers: targetInfrastructure.workers.missing,
      });
    }
    await oauthStore.pruneExpired();
    const statePrefix = directInstagram
      ? 'ig_business'
      : target === 'instagram' ? 'ig' : 'fb';
    const state = `${statePrefix}_${crypto.randomBytes(32).toString('base64url')}`;
    const desiredPageId = !directInstagram && parsed.data.page_id
      ? String(parsed.data.page_id)
      : null;
    await oauthStore.createStarted({
      id: state,
      tenantId: req.auth.tenantId,
      userId: req.auth.userId,
      desiredPageId,
      expiresAt: new Date(Date.now() + OAUTH_TTL_MS),
    });

    const redirectUri = directInstagram ? instagramBusinessRedirectUri() : oauthRedirectUri();
    const url = directInstagram
      ? new URL('https://www.instagram.com/oauth/authorize')
      : new URL(`https://www.facebook.com/${meta.graphApiVersion || 'v26.0'}/dialog/oauth`);
    url.searchParams.set('client_id', directInstagram ? meta.instagramAppId : meta.appId);
    url.searchParams.set('redirect_uri', redirectUri);
    url.searchParams.set('state', state);
    url.searchParams.set('response_type', 'code');
    if (directInstagram) {
      url.searchParams.set('scope', (meta.instagramBusinessOauthScopes || []).join(','));
      url.searchParams.set('enable_fb_login', 'false');
      url.searchParams.set('force_reauth', 'true');
    } else {
      url.searchParams.set('auth_type', 'rerequest');
      if (loginConfigId) {
        url.searchParams.set('config_id', loginConfigId);
        url.searchParams.set('override_default_response_type', 'true');
      } else {
        url.searchParams.set('scope', metaOauthScopes(meta, target).join(','));
      }
    }

    return res.json({
      auth_url: url.toString(),
      redirect_uri: redirectUri,
      expires_in: Math.floor(OAUTH_TTL_MS / 1000),
      platform: target,
      using_business_login: directInstagram || !!loginConfigId,
      login_method: directInstagram ? INSTAGRAM_BUSINESS_AUTH : INSTAGRAM_PAGE_AUTH,
    });
  } catch (e) {
    return next(e);
  }
}

router.post('/facebook/oauth/start', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => startMetaOAuth(req, res, next, 'facebook'));
router.post('/instagram/oauth/start', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => startMetaOAuth(req, res, next, 'instagram'));
router.post('/instagram/business-login/oauth/start', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => startMetaOAuth(req, res, next, 'instagram', INSTAGRAM_BUSINESS_AUTH));

// GET /v1/social/facebook/oauth/callback — Meta redirects here with ?code=...&state=...
// It exchanges the code server-side and stores encrypted Page choices in the DB, then redirects the
// browser back to the authenticated CRM page to finalize the selected Page.
const facebookCallbackLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 30,
  standardHeaders: true,
  legacyHeaders: false,
});
router.get('/facebook/oauth/callback', facebookCallbackLimiter, async (req, res) => {
  res.set({
    'Cache-Control': 'no-store',
    Pragma: 'no-cache',
  });
  const stateKey = req.query.state ? String(req.query.state) : '';
  const target = oauthStateTarget(stateKey);
  const queryPrefix = target === 'instagram' ? 'ig' : 'fb';
  const fail = (code, message) => {
    res.redirect(302, buildMetaReturnUrl(target, {
      [`${queryPrefix}_oauth_error`]: code,
      [`${queryPrefix}_oauth_message`]: message ? String(message).slice(0, 180) : null,
    }));
  };

  try {
    await oauthStore.pruneExpired();
    if (oauthStateAuthVariant(stateKey) === INSTAGRAM_BUSINESS_AUTH) {
      return fail('invalid_oauth_target', 'This Instagram login result belongs to the Instagram callback.');
    }
    if (req.query.error) {
      return fail(
        'oauth_denied',
        `Meta did not authorize the ${target === 'instagram' ? 'Instagram' : 'Facebook'} connection.`,
      );
    }
    const code = req.query.code ? String(req.query.code) : '';
    const state = await oauthStore.getStarted(stateKey);
    if (!state || state.expiresAt <= Date.now()) return fail('oauth_state_expired', 'The Facebook login window expired. Start again from the CRM.');
    if (!code) return fail('missing_code', 'Facebook did not return an authorization code.');

    const shortToken = await metaGraph.exchangeCodeForUserToken({ code, redirectUri: oauthRedirectUri() });
    const longToken = await metaGraph.exchangeLongLivedUserToken(shortToken.accessToken);
    const userToken = longToken.accessToken;
    const [pages, permissions, identity] = await Promise.all([
      metaGraph.fetchManagedPages(userToken, {
        includeInstagram: target === 'instagram',
      }),
      metaGraph.fetchUserPermissions(userToken),
      metaGraph.fetchUserIdentity(userToken),
    ]);
    for (const page of pages) page.perms = permissions.granted;
    const metaUserRef = metaCompliance.metaUserRef(identity.id);
    const ready = await oauthStore.markReady({
      id: stateKey,
      pages,
      metaUserRef,
      expiresAt: new Date(Date.now() + OAUTH_RESULT_TTL_MS),
    });
    if (!ready) return fail('oauth_state_expired', 'The Facebook login window expired. Start again from the CRM.');
    return res.redirect(302, buildMetaReturnUrl(target, {
      [`${queryPrefix}_oauth`]: stateKey,
    }));
  } catch (e) {
    logger.warn({ err: e.message }, '[social] facebook oauth callback failed');
    return fail(
      'oauth_callback_failed',
      `Meta could not finish the ${target === 'instagram' ? 'Instagram' : 'Facebook'} login. Please try again.`,
    );
  }
});

// Instagram API with Instagram Login callback. This deliberately does not
// share Facebook's code exchange or `/me/accounts` discovery: the returned
// Instagram user token belongs directly to one professional account.
router.get('/instagram/oauth/callback', facebookCallbackLimiter, async (req, res) => {
  res.set({ 'Cache-Control': 'no-store', Pragma: 'no-cache' });
  const stateKey = req.query.state ? String(req.query.state) : '';
  let callbackStage = 'validate_callback';
  const fail = (code, message) => res.redirect(302, buildMetaReturnUrl('instagram', {
    ig_oauth_error: code,
    ig_oauth_message: message ? String(message).slice(0, 180) : null,
  }));
  try {
    await oauthStore.pruneExpired();
    if (oauthStateTarget(stateKey) !== 'instagram'
        || oauthStateAuthVariant(stateKey) !== INSTAGRAM_BUSINESS_AUTH) {
      return fail('invalid_oauth_target', 'This Instagram login result is not valid for this flow.');
    }
    if (req.query.error) {
      return fail(
        'oauth_denied',
        req.query.error_description || 'Instagram did not authorize the connection.',
      );
    }
    const code = req.query.code ? String(req.query.code).replace(/#_$/, '') : '';
    const state = await oauthStore.getStarted(stateKey);
    if (!state || state.expiresAt <= Date.now()) {
      return fail('oauth_state_expired', 'The Instagram login window expired. Start again from the CRM.');
    }
    if (!code) return fail('missing_code', 'Instagram did not return an authorization code.');

    callbackStage = 'exchange_short_token';
    const shortToken = await metaGraph.exchangeInstagramBusinessCode({
      code,
      redirectUri: instagramBusinessRedirectUri(),
    });
    callbackStage = 'exchange_long_token';
    const longToken = await metaGraph.exchangeInstagramLongLivedToken(shortToken.accessToken);
    callbackStage = 'fetch_professional_identity';
    const identity = await metaGraph.fetchInstagramBusinessIdentity(longToken.accessToken);
    const now = Date.now();
    const metaUserRef = metaCompliance.instagramBusinessUserRef(identity.id);
    const page = {
      id: identity.userId,
      name: identity.name || identity.username || 'Instagram professional account',
      accessToken: longToken.accessToken,
      tasks: [],
      perms: shortToken.permissions,
      authVariant: INSTAGRAM_BUSINESS_AUTH,
      instagramProfileId: identity.id,
      instagramOauthSubject: shortToken.userId || identity.id,
      tokenRefreshedAt: new Date(now).toISOString(),
      tokenExpiresAt: longToken.expiresIn
        ? new Date(now + longToken.expiresIn * 1000).toISOString()
        : null,
      instagram: {
        id: identity.userId,
        username: identity.username,
        profilePictureUrl: identity.profilePictureUrl,
        accountType: identity.accountType,
      },
    };
    callbackStage = 'persist_oauth_result';
    const ready = await oauthStore.markReady({
      id: stateKey,
      pages: [page],
      metaUserRef,
      expiresAt: new Date(now + OAUTH_RESULT_TTL_MS),
    });
    if (!ready) {
      return fail('oauth_state_expired', 'The Instagram login window expired. Start again from the CRM.');
    }
    return res.redirect(302, buildMetaReturnUrl('instagram', { ig_oauth: stateKey }));
  } catch (error) {
    logger.warn({
      err: error.message,
      stage: callbackStage,
      graphStatus: Number.isFinite(error.status) ? error.status : null,
      graphCode: Number.isFinite(error.code) ? error.code : null,
      graphSubcode: Number.isFinite(error.subcode) ? error.subcode : null,
      graphType: typeof error.fbType === 'string' ? error.fbType.slice(0, 80) : null,
    }, '[social] Instagram business login callback failed');
    return fail('oauth_callback_failed', 'Instagram could not finish the login. Please try again.');
  }
});

async function appliedMetaOAuthResponse({
  target, tenantId, userId, resultId, connectionClient, candidateRow = null,
}) {
  const row = candidateRow || await channelConnections.getForTenant(
    tenantId, target, connectionClient,
  );
  if (!metaOAuthResultApplied(row, {
    target, tenantId, userId, resultId,
  })) return null;

  // The digest is written in the same durable upsert as the encrypted token,
  // after this attempt passed the infrastructure gate. Recovery must not touch
  // the now-consumed OAuth table (or any ancillary readiness table): those
  // probes can be unavailable after the save and would recreate the false final
  // error this path exists to prevent. Return the honest current row with the
  // readiness snapshot proven at apply time; the client performs a fresh,
  // selected-channel status read immediately afterwards.
  const workerReadiness = targetWorkerReadiness(metaWorkerReadiness(), target);
  return {
    [target]: target === 'instagram'
      ? shapeInstagram(row, {
          deploymentReady: true,
          ingestHealth: metaIngestHealth.emptyHealth(false),
          workerReadiness,
        })
      : shapeFacebook(row, {
          deploymentReady: true,
          ingestHealth: metaIngestHealth.emptyHealth(false),
          workerReadiness,
        }),
    not_migrated: false,
    missing_migrations: [],
  };
}

function lockedAppliedMetaOAuthResponse({
  target, tenantId, userId, resultId,
}) {
  return withMetaConnectionLockRetry(
    tenantId,
    (connectionClient) => appliedMetaOAuthResponse({
      target,
      tenantId,
      userId,
      resultId,
      connectionClient,
    }),
  );
}

// POST /v1/social/facebook/oauth/complete — authenticated CRM finalization after the callback.
async function completeMetaOAuth(req, res, next, target) {
  const parsed = fbOAuthCompleteSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    const stateTarget = oauthStateTarget(parsed.data.result_id);
    if (stateTarget !== target) {
      return res.status(400).json({ error: 'invalid_oauth_target' });
    }
    // The first response can be lost after the connection upsert and after the
    // short-lived OAuth row was deleted. Check the domain-bound digest under the
    // tenant lock before touching the OAuth store. A lock-authoritative check is
    // required even when no marker is visible yet: a concurrent completion may
    // be between its provider work and durable save.
    const applied = await lockedAppliedMetaOAuthResponse({
      target,
      tenantId: req.auth.tenantId,
      userId: req.auth.userId,
      resultId: parsed.data.result_id,
    });
    if (applied) return res.json(applied);
    await oauthStore.pruneExpired();
    const preview = await oauthStore.getReady(parsed.data.result_id);
    if (!preview) {
      const state = await oauthStore.getResultState(parsed.data.result_id);
      if (state && (state.tenantId !== req.auth.tenantId || state.userId !== req.auth.userId)) {
        return res.status(403).json({ error: 'oauth_result_forbidden' });
      }
      // A concurrent request can save and delete the handoff after the first
      // negative check but before getReady/getResultState. Recheck under the
      // same tenant lock before emitting a terminal/in-progress response.
      const concurrentlyApplied = await lockedAppliedMetaOAuthResponse({
        target,
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        resultId: parsed.data.result_id,
      });
      if (concurrentlyApplied) return res.json(concurrentlyApplied);
      if (state && state.status === 'processing'
        && new Date(state.expiresAt).getTime() > Date.now()) {
        return res.status(409).json({ error: 'oauth_result_in_progress' });
      }
      return res.status(410).json({ error: 'oauth_result_expired' });
    }
    if (preview.tenantId !== req.auth.tenantId || preview.userId !== req.auth.userId) {
      return res.status(403).json({ error: 'oauth_result_forbidden' });
    }

    const previewPages = Array.isArray(preview.pages) ? preview.pages : [];
    const eligiblePages = target === 'instagram'
      ? previewPages.filter((page) => page && page.instagram && page.instagram.id)
      : previewPages;
    const safePages = sanitizePages(eligiblePages);
    const requestedPageId = parsed.data.page_id
      || preview.desiredPageId
      || (safePages.length === 1 ? safePages[0].id : null);
    if (!requestedPageId) {
      if (safePages.length > 0) return res.json({ needs_page_selection: true, pages: safePages });
      return res.status(400).json({
        error: target === 'instagram' ? 'no_instagram_accounts' : 'no_pages',
      });
    }
    const selected = selectPage(eligiblePages, requestedPageId);
    if (!selected) {
      if (safePages.length > 1) return res.json({ needs_page_selection: true, pages: safePages });
      return res.status(400).json({
        error: safePages.length
          ? 'page_not_found'
          : target === 'instagram' ? 'no_instagram_accounts' : 'no_pages',
      });
    }

    const meta = config.meta || {};
    const selectedAuthVariant = target === 'instagram' && selected.authVariant === INSTAGRAM_BUSINESS_AUTH
      ? INSTAGRAM_BUSINESS_AUTH
      : INSTAGRAM_PAGE_AUTH;
    const directInstagram = target === 'instagram'
      && selectedAuthVariant === INSTAGRAM_BUSINESS_AUTH;
    if (directInstagram) {
      if (!instagramBusinessLoginConfigured(meta)) {
        return res.status(503).json({ error: 'instagram_business_login_not_configured' });
      }
    } else if (!meta.appId || !meta.appSecret || !meta.verifyToken) {
      return res.status(503).json({ error: 'meta_app_not_configured' });
    }
    if (!directInstagram && config.isProd && !metaLoginConfigId(meta, target)) {
      return res.status(503).json({ error: 'meta_business_login_not_configured' });
    }
    if (!directInstagram && config.isProd && !metaLoginConfigurationsDistinct(meta)) {
      return res.status(503).json({ error: 'meta_business_login_configs_not_distinct' });
    }
    const infrastructure = await metaInfrastructureReadiness(target);
    const targetInfrastructure = targetInfrastructureReadiness(infrastructure, target);
    if (!targetInfrastructure.ready) {
      return res.status(503).json({
        error: 'not_migrated',
        missing_migrations: targetInfrastructure.missingMigrations,
      });
    }
    if (!targetInfrastructure.workers.ready) {
      return res.status(503).json({
        error: 'meta_workers_disabled',
        missing_workers: targetInfrastructure.workers.missing,
      });
    }
    return await withMetaConnectionLockRetry(req.auth.tenantId, async (connectionClient) => {
      const existingRow = await channelConnections.getForTenant(
        req.auth.tenantId, target, connectionClient,
      );
      const concurrentlyApplied = await appliedMetaOAuthResponse({
        target,
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        resultId: parsed.data.result_id,
        connectionClient,
        candidateRow: existingRow,
      });
      if (concurrentlyApplied) return res.json(concurrentlyApplied);
      const lockContext = metaMutationLockContext({
        page: selected,
        metaUserRef: preview.metaUserRef,
        existingRows: [existingRow],
      });

      return withMetaMutationLocks(connectionClient, lockContext, async () => {
        // Claim only after every lock that might make this request wait. Once
        // claimed, this handoff is never reclaimed: an interrupted completion
        // has ambiguous provider/database effects and must not be replayed.
        const claimed = await oauthStore.claimReady({
          id: parsed.data.result_id,
          tenantId: req.auth.tenantId,
          userId: req.auth.userId,
        }, connectionClient);
        if (!claimed) {
          // The ready preview can expire, be deleted, or finish elsewhere while
          // this request waits for the user/account locks. Classify from the
          // lock-authoritative current row/session; 409 is reserved for a live
          // ambiguous processing claim, never used as a generic claim failure.
          const claimApplied = await appliedMetaOAuthResponse({
            target,
            tenantId: req.auth.tenantId,
            userId: req.auth.userId,
            resultId: parsed.data.result_id,
            connectionClient,
          });
          if (claimApplied) return res.json(claimApplied);
          const claimState = await oauthStore.getResultState(
            parsed.data.result_id, connectionClient,
          );
          if (claimState && (claimState.tenantId !== req.auth.tenantId
              || claimState.userId !== req.auth.userId)) {
            return res.status(403).json({ error: 'oauth_result_forbidden' });
          }
          if (claimState && claimState.status === 'processing'
              && new Date(claimState.expiresAt).getTime() > Date.now()) {
            return res.status(409).json({ error: 'oauth_result_in_progress' });
          }
          return res.status(410).json({ error: 'oauth_result_expired' });
        }

        let connectionSaved = false;
        try {
          const claimedPage = selectPage(claimed.pages, requestedPageId);
          if (!claimedPage) {
            await oauthStore.releaseClaim(
              parsed.data.result_id, req.auth.tenantId, req.auth.userId, connectionClient,
            );
            return res.status(400).json({ error: 'page_not_found' });
          }
          const save = target === 'instagram'
            ? saveInstagramPageLocked
            : saveFacebookPageLocked;
          const out = await save({
            tenantId: req.auth.tenantId,
            userId: req.auth.userId,
            oauthResultId: parsed.data.result_id,
            page: claimedPage,
            metaUserRef: claimed.metaUserRef,
          }, connectionClient, infrastructure);
          connectionSaved = true;
          const deleted = await oauthStore.deleteClaimedSession(
            parsed.data.result_id, req.auth.tenantId, req.auth.userId, connectionClient,
          ).catch((cleanupError) => {
            logger.warn(
              { err: cleanupError.message, resultId: parsed.data.result_id },
              '[social] completed OAuth cleanup deferred',
            );
            return null;
          });
          if (deleted === false) {
            logger.warn(
              { resultId: parsed.data.result_id, tenantId: req.auth.tenantId },
              '[social] completed OAuth claim was already absent',
            );
          }
          return res.json(out);
        } catch (error) {
          if (!connectionSaved) {
            await oauthStore.releaseClaim(
              parsed.data.result_id, req.auth.tenantId, req.auth.userId, connectionClient,
            ).catch((releaseError) => {
              logger.warn(
                { err: releaseError.message, resultId: parsed.data.result_id },
                '[social] failed to release OAuth result claim',
              );
            });
          }
          throw error;
        }
      });
    });
  } catch (e) {
    if (e.status) return res.status(e.status).json({ error: e.message });
    return next(e);
  }
}

router.post('/facebook/oauth/complete', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => completeMetaOAuth(req, res, next, 'facebook'));
router.post('/instagram/oauth/complete', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => completeMetaOAuth(req, res, next, 'instagram'));

const fbOAuthStartSchema = z
  .object({
    page_id: z.string().trim().regex(FB_PAGE_ID_RE).optional().or(z.literal('')),
    login_method: z.enum([INSTAGRAM_BUSINESS_AUTH, INSTAGRAM_PAGE_AUTH]).optional(),
  })
  .strict();

const fbOAuthCompleteSchema = z
  .object({
    result_id: z.string().trim().min(16).max(128),
    page_id: z.string().trim().regex(FB_PAGE_ID_RE).optional(),
  })
  .strict();

async function withMetaConnectionLock(tenantId, work, sessionPool = metaSessionPool) {
  const client = await sessionPool.connect();
  const lockKey = metaAdvisoryLocks.tenantKey(tenantId);
  let releaseError = null;
  try {
    return await metaAdvisoryLocks.withSessionLocks(
      client,
      [lockKey],
      () => work(client),
    );
  } catch (error) {
    // Any failed provider/DB workflow gets a fresh direct session on retry. In
    // particular, an unlock failure must never return the potentially
    // lock-owning client to this local pool or report an unprotected save.
    releaseError = error;
    if (error && error.code === 'meta_advisory_unlock_not_owned') {
      logger.error(
        { err: error.message, tenantId },
        '[social] Meta connection advisory lock ownership was lost',
      );
    }
    throw error;
  } finally {
    client.release(releaseError || undefined);
  }
}

function metaSessionLockRetryDelay(attempt) {
  const baseMs = 25 * attempt;
  return new Promise((resolve) => {
    setTimeout(resolve, baseMs + Math.floor(Math.random() * 25));
  });
}

async function withMetaConnectionLockRetry(
  tenantId,
  work,
  sessionPool = metaSessionPool,
  {
    maxAttempts = META_SESSION_LOCK_MAX_ATTEMPTS,
    retryDelay = metaSessionLockRetryDelay,
  } = {},
) {
  const attempts = Math.max(1, Number(maxAttempts) || 1);
  for (let attempt = 1; attempt <= attempts; attempt += 1) {
    try {
      // eslint-disable-next-line no-await-in-loop
      return await withMetaConnectionLock(tenantId, work, sessionPool);
    } catch (error) {
      const retryable = metaAdvisoryLocks.isSessionLockAcquisitionRetryable(error);
      if (!retryable || attempt >= attempts) throw error;
      logger.warn({
        err: error.message,
        code: error.code,
        detail: error.detail,
        where: error.where,
        tenantId,
        attempt,
      }, '[social] retrying Meta session-lock acquisition after contention');
      // The failed attempt has already unwound tenant, user, and account
      // session locks. Provider/save work has not started, so this retry cannot
      // replay an ambiguous Meta or database mutation.
      // eslint-disable-next-line no-await-in-loop
      await retryDelay(attempt);
    }
  }
  throw new Error('unreachable_meta_lock_retry_state');
}

function metaMutationLockContext({ page = null, metaUserRef = null, existingRows = [] }) {
  const userRefs = [metaUserRef];
  const accounts = [];
  for (const row of existingRows) {
    if (!row) continue;
    const capabilities = row.capabilities && typeof row.capabilities === 'object'
      ? row.capabilities
      : {};
    userRefs.push(capabilities[metaCompliance.META_USER_REF_KEY]);
    if (row.external_account_id) {
      accounts.push({
        platform: row.platform || (row.fb_page_id ? 'facebook' : 'instagram'),
        accountId: row.external_account_id,
      });
    }
    const subscriptionPage = metaSubscriptionPageId(row);
    if (row.platform === 'instagram' && subscriptionPage) {
      accounts.push({ platform: 'facebook', accountId: subscriptionPage });
    }
  }
  if (page && page.id && page.authVariant !== INSTAGRAM_BUSINESS_AUTH) {
    accounts.push({ platform: 'facebook', accountId: page.id });
  }
  if (page && page.instagram && page.instagram.id) {
    accounts.push({ platform: 'instagram', accountId: page.instagram.id });
  }
  return { userRefs, accounts };
}

function oppositeMetaPlatform(platform) {
  return platform === 'facebook' ? 'instagram' : 'facebook';
}

function metaSubscriptionPageId(row) {
  if (!row || typeof row !== 'object') return null;
  const capabilities = row.capabilities && typeof row.capabilities === 'object'
    && !Array.isArray(row.capabilities)
    ? row.capabilities
    : {};
  if (row.platform === 'instagram'
      && instagramAuthVariant(capabilities) === INSTAGRAM_BUSINESS_AUTH) return null;
  const value = row.platform === 'instagram'
    ? (row.fb_page_id || capabilities.facebook_page_id)
    : (row.fb_page_id || row.external_account_id);
  return value == null || String(value).trim() === '' ? null : String(value);
}

function metaConnectionStillOwned(row) {
  return !!(row && (row.status === 'active' || row.status === 'token_expired'));
}

function metaSiblingUsesPage(row, pageId) {
  return !!(pageId && metaConnectionStillOwned(row)
    && metaSubscriptionPageId(row) === String(pageId));
}

async function withMetaMutationLocks(client, { userRefs = [], accounts = [] }, work) {
  const userKeys = userRefs.map(metaAdvisoryLocks.userKey);
  const accountKeys = accounts.map(({ platform, accountId }) => (
    metaAdvisoryLocks.accountKey(platform, accountId)
  ));
  return metaAdvisoryLocks.withSessionLocks(client, userKeys, () => (
    metaAdvisoryLocks.withSessionLocks(client, accountKeys, work)
  ));
}

async function replacedConnection(
  tenantId, platform, nextAccountId = null, nextSubscriptionPageId = null,
  queryable = adminPool, nextAuthVariant = INSTAGRAM_PAGE_AUTH,
) {
  const old = await channelConnections.getForTenant(tenantId, platform, queryable);
  const oldAuthVariant = platform === 'instagram'
    ? instagramAuthVariant(old)
    : INSTAGRAM_PAGE_AUTH;
  const oldSubscriptionPageId = oldAuthVariant === INSTAGRAM_BUSINESS_AUTH
    ? old && old.external_account_id
    : metaSubscriptionPageId(old);
  const nextSubscriptionTargetId = platform === 'instagram'
    && nextAuthVariant === INSTAGRAM_BUSINESS_AUTH
    ? nextAccountId
    : nextSubscriptionPageId;
  if (!old || !old.external_account_id
      || (old.external_account_id === nextAccountId
        && oldAuthVariant === nextAuthVariant
        && String(oldSubscriptionPageId || '') === String(nextSubscriptionTargetId || ''))) return null;
  const conn = await channelConnections.resolveByAccount(
    platform, old.external_account_id, queryable,
  );
  return conn && conn.pageToken
    ? {
        accountId: old.external_account_id,
        subscriptionPageId: oldSubscriptionPageId,
        pageToken: conn.pageToken,
        authVariant: oldAuthVariant,
        platform,
        tenantId,
      }
    : null;
}

async function unsubscribeCaptured(old, { nextSubscriptionPageId = null, sibling = null } = {}) {
  if (!old || !old.subscriptionPageId
      || old.subscriptionPageId === String(nextSubscriptionPageId || '')
      || (old.authVariant !== INSTAGRAM_BUSINESS_AUTH
        && metaSiblingUsesPage(sibling, old.subscriptionPageId))) return;
  await metaGraph.unsubscribeAccount(old.subscriptionPageId, old.pageToken, {
    authVariant: old.authVariant || INSTAGRAM_PAGE_AUTH,
  }).catch((error) => {
    logger.warn({ err: error.message, platform: old.platform, tenantId: old.tenantId }, '[social] replaced-account unsubscribe failed (soft)');
  });
}

async function saveFacebookPageLocked(
  {
    tenantId, userId, oauthResultId, page, metaUserRef = null,
  }, connectionClient, infrastructure,
) {
  if (!page || !page.id) {
    const e = new Error('page_not_found');
    e.status = 400;
    throw e;
  }
  if (!page.accessToken) {
    const e = new Error('page_token_missing');
    e.status = 400;
    throw e;
  }
  const scopes = [...new Set(page.perms || [])].filter((scope) => (
    FACEBOOK_REQUIRED_PERMISSIONS.includes(scope)
  ));
  const missingPermissions = FACEBOOK_REQUIRED_PERMISSIONS.filter((p) => !scopes.includes(p));
  const initialCapabilities = {
    ...(metaUserRef ? { [metaCompliance.META_USER_REF_KEY]: metaUserRef } : {}),
    ...(oauthResultId ? {
      [META_OAUTH_RESULT_DIGEST_KEY]: metaOAuthResultDigest({
        target: 'facebook',
        tenantId,
        userId,
        accountId: page.id,
        resultId: oauthResultId,
      }),
    } : {}),
    [metaSubscriptionRepair.REPAIR_KEY]: metaSubscriptionRepair.scheduledState(),
    page_tasks: Array.isArray(page.tasks) ? page.tasks : [],
    permission_ready: missingPermissions.length === 0,
    page_task_ready: FACEBOOK_REQUIRED_PAGE_TASKS.every(
      (task) => hasPageTask(page.tasks, task),
    ),
  };
  const replacedFacebook = await replacedConnection(
    tenantId, 'facebook', page.id, page.id, connectionClient,
  );
  const result = await channelConnections.upsertFacebook(tenantId, {
    pageId: page.id,
    pageName: page.name || null,
    pageToken: page.accessToken,
    connectedBy: userId,
    scopes,
    capabilities: initialCapabilities,
  }, connectionClient);
  if (!result.ok) {
    const e = new Error('page_claimed');
    e.status = 409;
    throw e;
  }
  if (replacedFacebook) {
    await unsubscribeCaptured(replacedFacebook, {
      nextSubscriptionPageId: page.id,
      sibling: await channelConnections.getForTenant(tenantId, 'instagram', connectionClient),
    });
  }

  let subscribed = false;
  let facebookFields = [];
  let subscribeError = null;
  try {
    facebookFields = await metaGraph.fetchSubscribedFields(page.id, page.accessToken);
    await metaGraph.subscribePageFields(
      page.id,
      page.accessToken,
      metaSubscriptionRepair.normalizedFields([
        ...facebookFields,
        ...FACEBOOK_SUBSCRIBED_FIELDS,
      ]),
    );
    facebookFields = await metaGraph.fetchSubscribedFields(page.id, page.accessToken);
    const missing = FACEBOOK_SUBSCRIBED_FIELDS.filter(
      (field) => !facebookFields.includes(field),
    );
    subscribed = missing.length === 0;
    if (missing.length) {
      subscribeError = `facebook_subscription_incomplete:${missing.join(',')}`;
    }
  } catch (e) {
    subscribeError = 'facebook_subscription_repair_failed';
    logger.warn({ err: e.message, pageId: page.id, tenantId }, '[social] oauth leadgen subscribe failed');
  }

  const readinessCapabilities = {
    permission_ready: missingPermissions.length === 0,
    page_task_ready: FACEBOOK_REQUIRED_PAGE_TASKS.every(
      (task) => hasPageTask(page.tasks, task),
    ),
    leads: scopes.includes('leads_retrieval'),
    messages: scopes.includes('pages_messaging'),
    comments: scopes.includes('pages_manage_engagement') && scopes.includes('pages_read_user_content'),
    reactions: scopes.includes('pages_read_engagement'),
  };
  await channelConnections.updateFacebookReadiness(tenantId, page.id, {
    subscribedFields: facebookFields,
    capabilities: readinessCapabilities,
    lastError: subscribeError,
  }, connectionClient).catch((error) => {
    logger.warn(
      { err: error.message, pageId: page.id, tenantId },
      '[social] facebook readiness persistence deferred',
    );
  });

  // Only durable scheduling happens on the OAuth request. Provider history is
  // fetched later, one bounded GET per social-inbox tick, so connection success
  // never waits for an inbox import.
  try {
    await metaHistoryBackfill.scheduleConnection({
      tenantId,
      platform: 'facebook',
      accountId: page.id,
      facebookPageId: page.id,
      ready: facebookFields.includes('messages')
        && ['pages_manage_metadata', 'pages_read_engagement', 'pages_messaging']
          .every((scope) => scopes.includes(scope))
        && FACEBOOK_REQUIRED_PAGE_TASKS.every((task) => hasPageTask(page.tasks, task)),
      queryable: connectionClient,
    });
  } catch (historyError) {
    logger.warn(
      { err: historyError.message, tenantId },
      '[social] history backfill scheduling deferred',
    );
  }

  return metaConnectionResponse({
    tenantId,
    target: 'facebook',
    connectionClient,
    infrastructure,
    fallbackRow: {
      platform: 'facebook',
      external_account_id: String(page.id),
      fb_page_id: String(page.id),
      fb_page_name: page.name || null,
      page_token_enc: true,
      status: 'active',
      scopes,
      subscribed_fields: facebookFields,
      capabilities: { ...initialCapabilities, ...readinessCapabilities },
      last_error: subscribeError,
      last_synced_at: null,
    },
    extra: {
      subscribed,
      subscribe_error: subscribeError,
      missing_permissions: missingPermissions,
    },
  });
}

async function saveInstagramPageLocked(
  {
    tenantId, userId, oauthResultId, page, metaUserRef = null,
  }, connectionClient, infrastructure,
) {
  if (page && page.authVariant === INSTAGRAM_BUSINESS_AUTH) {
    return saveInstagramBusinessAccountLocked({
      tenantId, userId, oauthResultId, page, metaUserRef,
    }, connectionClient, infrastructure);
  }
  if (!page || !page.id) {
    const error = new Error('page_not_found');
    error.status = 400;
    throw error;
  }
  if (!page.accessToken) {
    const error = new Error('page_token_missing');
    error.status = 400;
    throw error;
  }
  const instagram = page.instagram && page.instagram.id ? page.instagram : null;
  if (!instagram) {
    const error = new Error('no_instagram_accounts');
    error.status = 400;
    throw error;
  }

  const allScopes = [...new Set(page.perms || [])];
  const scopes = allScopes.filter((scope) => (
    INSTAGRAM_REQUIRED_PERMISSIONS.includes(scope)
      || INSTAGRAM_REQUIRED_PAGE_PERMISSIONS.includes(scope)
  ));
  const missingPermissions = INSTAGRAM_REQUIRED_PERMISSIONS.filter(
    (permission) => !scopes.includes(permission),
  );
  const missingPagePermissions = INSTAGRAM_REQUIRED_PAGE_PERMISSIONS.filter(
    (permission) => !scopes.includes(permission),
  );
  const initialCapabilities = {
    ...(metaUserRef ? { [metaCompliance.META_USER_REF_KEY]: metaUserRef } : {}),
    ...(oauthResultId ? {
      [META_OAUTH_RESULT_DIGEST_KEY]: metaOAuthResultDigest({
        target: 'instagram',
        tenantId,
        userId,
        accountId: instagram.id,
        resultId: oauthResultId,
      }),
    } : {}),
    [metaSubscriptionRepair.REPAIR_KEY]: metaSubscriptionRepair.scheduledState(),
    [INSTAGRAM_AUTH_VARIANT_KEY]: INSTAGRAM_PAGE_AUTH,
    token_expires_at: null,
    token_refreshed_at: null,
    page_tasks: Array.isArray(page.tasks) ? page.tasks : [],
    facebook_page_id: String(page.id),
    facebook_page_name: page.name || null,
    permission_ready: missingPermissions.length === 0
      && missingPagePermissions.length === 0,
    page_task_ready: INSTAGRAM_REQUIRED_PAGE_TASKS.every(
      (task) => hasPageTask(page.tasks, task),
    ),
  };
  const replacedInstagram = await replacedConnection(
    tenantId, 'instagram', instagram.id, page.id, connectionClient,
  );
  const result = await channelConnections.upsertInstagram(tenantId, {
    businessId: instagram.id,
    username: instagram.username || null,
    pageToken: page.accessToken,
    connectedBy: userId,
    scopes,
    subscribedFields: [],
    capabilities: initialCapabilities,
    lastError: null,
  }, connectionClient);
  if (!result.ok) {
    const error = new Error('instagram_account_claimed');
    error.status = 409;
    throw error;
  }
  if (replacedInstagram) {
    await unsubscribeCaptured(replacedInstagram, {
      nextSubscriptionPageId: page.id,
      sibling: await channelConnections.getForTenant(tenantId, 'facebook', connectionClient),
    });
  }

  let subscribed = false;
  let subscribedFields = [];
  let subscribeError = null;
  try {
    subscribedFields = await metaGraph.fetchSubscribedFields(
      page.id, page.accessToken,
    );
    await metaGraph.subscribeInstagramFields(
      page.id,
      page.accessToken,
      metaSubscriptionRepair.normalizedFields([
        ...subscribedFields,
        ...INSTAGRAM_SUBSCRIBED_FIELDS,
      ]),
    );
    subscribedFields = await metaGraph.fetchSubscribedFields(
      page.id, page.accessToken,
    );
    const missing = INSTAGRAM_SUBSCRIBED_FIELDS.filter(
      (field) => !subscribedFields.includes(field),
    );
    subscribed = missing.length === 0;
    if (missing.length) {
      subscribeError = `instagram_subscription_incomplete:${missing.join(',')}`;
    }
  } catch (error) {
    subscribeError = 'instagram_subscription_repair_failed';
    logger.warn(
      { err: error.message, igBusinessId: instagram.id, tenantId },
      '[social] instagram subscribe failed',
    );
  }

  await channelConnections.updateInstagramReadiness(tenantId, instagram.id, {
    subscribedFields,
    lastError: subscribeError,
  }, connectionClient).catch((error) => {
    logger.warn(
      { err: error.message, igBusinessId: instagram.id, tenantId },
      '[social] instagram readiness persistence deferred',
    );
  });

  try {
    await metaHistoryBackfill.scheduleConnection({
      tenantId,
      platform: 'instagram',
      accountId: instagram.id,
      facebookPageId: page.id,
      ready: subscribedFields.includes('messages')
        && missingPermissions.length === 0
        && missingPagePermissions.length === 0
        && INSTAGRAM_REQUIRED_PAGE_TASKS.every((task) => hasPageTask(page.tasks, task)),
      queryable: connectionClient,
    });
  } catch (historyError) {
    logger.warn(
      { err: historyError.message, tenantId },
      '[social] instagram history backfill scheduling deferred',
    );
  }

  return metaConnectionResponse({
    tenantId,
    target: 'instagram',
    connectionClient,
    infrastructure,
    fallbackRow: {
      platform: 'instagram',
      external_account_id: String(instagram.id),
      ig_business_id: String(instagram.id),
      ig_username: instagram.username || null,
      page_token_enc: true,
      status: 'active',
      scopes,
      subscribed_fields: subscribedFields,
      capabilities: initialCapabilities,
      last_error: subscribeError,
      last_synced_at: null,
    },
    extra: {
      subscribed,
      subscribe_error: subscribeError,
      missing_permissions: [...missingPermissions, ...missingPagePermissions],
    },
  });
}

async function saveInstagramBusinessAccountLocked(
  {
    tenantId, userId, oauthResultId, page, metaUserRef = null,
  }, connectionClient, infrastructure,
) {
  const instagram = page && page.instagram && page.instagram.id ? page.instagram : null;
  if (!page || !page.id || !instagram) {
    const error = new Error('no_instagram_accounts');
    error.status = 400;
    throw error;
  }
  if (!page.accessToken) {
    const error = new Error('instagram_token_missing');
    error.status = 400;
    throw error;
  }

  const scopes = [...new Set(page.perms || [])].filter((scope) => (
    INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS.includes(scope)
  ));
  const missingPermissions = INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS.filter(
    (permission) => !scopes.includes(permission),
  );
  const initialCapabilities = {
    ...(metaUserRef ? { [metaCompliance.META_USER_REF_KEY]: metaUserRef } : {}),
    ...(oauthResultId ? {
      [META_OAUTH_RESULT_DIGEST_KEY]: metaOAuthResultDigest({
        target: 'instagram',
        tenantId,
        userId,
        accountId: instagram.id,
        resultId: oauthResultId,
      }),
    } : {}),
    [INSTAGRAM_AUTH_VARIANT_KEY]: INSTAGRAM_BUSINESS_AUTH,
    [metaSubscriptionRepair.REPAIR_KEY]: metaSubscriptionRepair.scheduledState(),
    token_expires_at: page.tokenExpiresAt || null,
    token_refreshed_at: page.tokenRefreshedAt || new Date().toISOString(),
    page_tasks: [],
    facebook_page_id: null,
    facebook_page_name: null,
    permission_ready: missingPermissions.length === 0,
    page_task_ready: true,
  };
  const replacedInstagram = await replacedConnection(
    tenantId,
    'instagram',
    String(instagram.id),
    String(instagram.id),
    connectionClient,
    INSTAGRAM_BUSINESS_AUTH,
  );
  const result = await channelConnections.upsertInstagram(tenantId, {
    businessId: String(instagram.id),
    username: instagram.username || null,
    pageToken: page.accessToken,
    connectedBy: userId,
    scopes,
    subscribedFields: [],
    capabilities: initialCapabilities,
    lastError: null,
  }, connectionClient);
  if (!result.ok) {
    const error = new Error('instagram_account_claimed');
    error.status = 409;
    throw error;
  }
  if (replacedInstagram) {
    await unsubscribeCaptured(replacedInstagram, {
      nextSubscriptionPageId: String(instagram.id),
      sibling: await channelConnections.getForTenant(
        tenantId, 'facebook', connectionClient,
      ),
    });
  }

  let subscribedFields = [];
  let subscribeError = null;
  try {
    subscribedFields = await metaGraph.fetchSubscribedFields(
      instagram.id,
      page.accessToken,
      {
        authVariant: INSTAGRAM_BUSINESS_AUTH,
        fallbackFields: INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
      },
    );
    await metaGraph.subscribeInstagramBusinessFields(
      instagram.id,
      page.accessToken,
      metaSubscriptionRepair.normalizedFields([
        ...subscribedFields,
        ...INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
      ]),
    );
    subscribedFields = await metaGraph.fetchSubscribedFields(
      instagram.id,
      page.accessToken,
      {
        authVariant: INSTAGRAM_BUSINESS_AUTH,
        fallbackFields: INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
      },
    );
    const missing = INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS.filter(
      (field) => !subscribedFields.includes(field),
    );
    if (missing.length) {
      subscribeError = `instagram_subscription_incomplete:${missing.join(',')}`;
    }
  } catch (error) {
    subscribeError = 'instagram_subscription_repair_failed';
    logger.warn(
      { err: error.message, igBusinessId: instagram.id, tenantId },
      '[social] Instagram business subscription failed',
    );
  }

  await channelConnections.updateInstagramReadiness(tenantId, instagram.id, {
    subscribedFields,
    lastError: subscribeError,
  }, connectionClient).catch((error) => {
    logger.warn(
      { err: error.message, igBusinessId: instagram.id, tenantId },
      '[social] Instagram business readiness persistence deferred',
    );
  });

  try {
    await metaHistoryBackfill.scheduleConnection({
      tenantId,
      platform: 'instagram',
      accountId: String(instagram.id),
      facebookPageId: null,
      authVariant: INSTAGRAM_BUSINESS_AUTH,
      ready: subscribedFields.includes('messages') && missingPermissions.length === 0,
      queryable: connectionClient,
    });
  } catch (historyError) {
    logger.warn(
      { err: historyError.message, tenantId },
      '[social] Instagram business history backfill scheduling deferred',
    );
  }

  return metaConnectionResponse({
    tenantId,
    target: 'instagram',
    connectionClient,
    infrastructure,
    fallbackRow: {
      platform: 'instagram',
      external_account_id: String(instagram.id),
      ig_business_id: String(instagram.id),
      ig_username: instagram.username || null,
      page_token_enc: true,
      status: 'active',
      scopes,
      subscribed_fields: subscribedFields,
      capabilities: initialCapabilities,
      last_error: subscribeError,
      last_synced_at: null,
    },
    extra: {
      subscribed: !subscribeError,
      subscribe_error: subscribeError,
      missing_permissions: missingPermissions,
    },
  });
}

async function metaConnectionResponse({
  tenantId,
  target,
  connectionClient,
  infrastructure,
  fallbackRow = null,
  extra = {},
}) {
  const targetInfrastructure = targetInfrastructureReadiness(infrastructure, target);
  let row = fallbackRow;
  try {
    const stored = await channelConnections.getForTenant(
      tenantId, target, connectionClient,
    );
    if (stored) row = stored;
  } catch (error) {
    logger.warn(
      { err: error.message, tenantId, platform: target },
      '[social] post-connect status read deferred',
    );
  }

  let ingestHealth = metaIngestHealth.emptyHealth(false);
  const queueHealthReady = infrastructure.channelReady && infrastructure.inboxReady
    && (target === 'instagram' || infrastructure.leadgenReady);
  if (queueHealthReady) {
    try {
      ingestHealth = await metaIngestHealth.getHealth(
        tenantId, connectionClient, { platform: target },
      );
    } catch (error) {
      logger.warn(
        { err: error.message, tenantId, platform: target },
        '[social] post-connect ingest health read deferred',
      );
    }
  }

  return {
    [target]: target === 'instagram'
      ? shapeInstagram(row, {
          deploymentReady: targetInfrastructure.ready,
          ingestHealth,
          workerReadiness: targetInfrastructure.workers,
        })
      : shapeFacebook(row, {
          deploymentReady: targetInfrastructure.ready,
          ingestHealth,
          workerReadiness: targetInfrastructure.workers,
        }),
    not_migrated: !targetInfrastructure.ready,
    missing_migrations: targetInfrastructure.missingMigrations,
    ...extra,
  };
}

// DELETE /v1/social/facebook — unsubscribe, clear credentials, and tombstone the routing key.
// The real Page/IG ids become claimable by another tenant while the token-free row remains available
// for an exact signed compliance callback and connection-scoped history cleanup.
async function disconnectMetaTarget(req, res, next, target) {
  try {
    const infrastructure = await metaInfrastructureReadiness(target);
    const targetInfrastructure = targetInfrastructureReadiness(infrastructure, target);
    return await withMetaConnectionLockRetry(req.auth.tenantId, async (connectionClient) => {
      if (!infrastructure.channelReady) {
        return res.json({
          [target]: target === 'instagram'
            ? shapeInstagram(null, {
                deploymentReady: false,
                ingestHealth: metaIngestHealth.emptyHealth(false),
                workerReadiness: targetInfrastructure.workers,
              })
            : shapeFacebook(null, {
                deploymentReady: false,
                ingestHealth: metaIngestHealth.emptyHealth(false),
                workerReadiness: targetInfrastructure.workers,
              }),
          not_migrated: true,
          missing_migrations: targetInfrastructure.missingMigrations,
        });
      }
      const discoveredRow = await channelConnections.getForTenant(
        req.auth.tenantId, target, connectionClient,
      );
      const siblingPlatform = oppositeMetaPlatform(target);
      return withMetaMutationLocks(connectionClient, metaMutationLockContext({
        existingRows: [discoveredRow],
      }), async () => {
        // Re-read after account/user locks in case a compliance callback completed
        // while this request was waiting to acquire them.
        const row = await channelConnections.getForTenant(
          req.auth.tenantId, target, connectionClient,
        );
        const sibling = await channelConnections.getForTenant(
          req.auth.tenantId, siblingPlatform, connectionClient,
        );
        if (row && row.external_account_id) {
          const conn = await channelConnections.resolveByAccount(
            target, row.external_account_id, connectionClient,
          );
          const authVariant = target === 'instagram'
            ? instagramAuthVariant(row)
            : INSTAGRAM_PAGE_AUTH;
          const subscriptionPage = authVariant === INSTAGRAM_BUSINESS_AUTH
            ? row.external_account_id
            : metaSubscriptionPageId(row);
          if (conn && conn.pageToken && subscriptionPage
              && (authVariant === INSTAGRAM_BUSINESS_AUTH
                || !metaSiblingUsesPage(sibling, subscriptionPage))) {
            await metaGraph.unsubscribeAccount(subscriptionPage, conn.pageToken, {
              authVariant,
            }).catch((error) => {
              logger.warn({ err: error.message, platform: target, tenantId: req.auth.tenantId }, '[social] Meta unsubscribe failed (soft)');
            });
          }
        }
        await channelConnections.disconnect(req.auth.tenantId, target, connectionClient);
        return res.json(await metaConnectionResponse({
          tenantId: req.auth.tenantId,
          target,
          connectionClient,
          infrastructure,
          fallbackRow: null,
        }));
      });
    });
  } catch (e) {
    return next(e);
  }
}

router.delete('/facebook', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => disconnectMetaTarget(req, res, next, 'facebook'));

router.delete('/instagram', authRequired, ipGate, requireRole('super_admin', 'admin'), (
  req, res, next,
) => disconnectMetaTarget(req, res, next, 'instagram'));

const socialInboxQuery = z.object({
  page: z.coerce.number().int().min(1).max(100000).default(1),
  limit: z.coerce.number().int().min(1).max(50).default(50),
  cursor: z.string().uuid().optional(),
  platform: z.enum(['facebook', 'instagram']).optional(),
  kind: z.enum([
    'dm', 'comment', 'mention', 'story_reply', 'reaction', 'postback', 'media',
  ]).optional(),
  status: z.enum(['open', 'closed']).optional(),
  unread: z.enum(['true', 'false']).optional(),
  q: z.string().trim().max(100).optional(),
});
const socialReplySchema = z.object({
  text: z.string().trim().min(1).max(2000),
  target_message_id: z.string().uuid().optional(),
}).strict();
const socialLikeSchema = z.object({
  target_message_id: z.string().uuid().optional(),
}).strict();
const socialReadSchema = z.object({
  through_message_id: z.string().uuid(),
  read_version: z.string().regex(/^\d{1,20}$/),
}).strict();
const socialCustomerLinkSchema = z.object({
  customer_id: z.string().uuid(),
}).strict();

function socialThreadCapabilities(thread, connectionStatus, nowMs = Date.now()) {
  const context = thread && thread.context && typeof thread.context === 'object'
    ? thread.context
    : {};
  const messagingSurface = thread.channel_kind === 'dm' || context.messaging_surface === true;
  const scopes = Array.isArray(thread.connection_scopes) ? thread.connection_scopes.map(String) : [];
  const subscribedFields = Array.isArray(thread.connection_subscribed_fields)
    ? thread.connection_subscribed_fields.map(String)
    : [];
  const connectionCapabilities = thread.connection_capabilities
    && typeof thread.connection_capabilities === 'object'
    ? thread.connection_capabilities
    : {};
  const directInstagram = thread.platform === 'instagram'
    && instagramAuthVariant(connectionCapabilities) === INSTAGRAM_BUSINESS_AUTH;
  const instagramPageActivationReady = (directInstagram
    ? INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS
    : INSTAGRAM_SUBSCRIBED_FIELDS).every(
    (field) => subscribedFields.includes(field),
  );
  const pageTasks = Array.isArray(connectionCapabilities.page_tasks)
    ? connectionCapabilities.page_tasks.map(String)
    : [];
  // Every production query supplies connection_token_set. Keep an omitted value compatible with
  // pure helper tests/legacy callers, but an explicit false is always blocked.
  const connectionReady = connectionStatus === 'active'
    && thread.connection_token_set !== false
    && !thread.connection_last_error;
  const lastInboundMs = new Date(thread.last_inbound_at || '').getTime();
  const messagingWindowOpen = messagingSurface
    && Number.isFinite(lastInboundMs)
    && nowMs >= lastInboundMs
    && nowMs - lastInboundMs <= STANDARD_MESSAGING_WINDOW_MS;
  const hasCommentTarget = thread.has_comment_target !== false;
  const hasMessageTarget = thread.has_message_target !== false;
  const commentReplySurface = thread.channel_kind === 'comment'
    || (thread.platform === 'facebook'
      && thread.channel_kind === 'mention' && context.reply_supported === true);
  let replyPermissionReady = false;
  let reactionPermissionReady = false;
  if (thread.platform === 'facebook') {
    if (messagingSurface) {
      replyPermissionReady = scopes.includes('pages_messaging')
        && subscribedFields.includes('messages')
        && hasPageTask(pageTasks, 'MESSAGING');
    } else {
      const subscription = thread.channel_kind === 'mention' ? 'mention' : 'feed';
      const moderationReady = scopes.includes('pages_manage_engagement')
        && scopes.includes('pages_read_user_content')
        && subscribedFields.includes(subscription)
        && hasPageTask(pageTasks, 'MODERATE');
      replyPermissionReady = moderationReady;
      reactionPermissionReady = moderationReady && scopes.includes('pages_read_engagement');
    }
  } else if (thread.platform === 'instagram') {
    if (messagingSurface) {
      const messagesReady = directInstagram
        ? scopes.includes('instagram_business_basic')
          && scopes.includes('instagram_business_manage_messages')
          && subscribedFields.includes('messages')
        : scopes.includes('instagram_basic')
          && scopes.includes('instagram_manage_messages')
          && scopes.includes('pages_manage_metadata')
          && instagramPageActivationReady
          && hasPageTask(pageTasks, 'MESSAGING');
      replyPermissionReady = messagesReady;
      // Instagram-object webhook fields (including message_reactions) are
      // configured globally in the Meta App Dashboard, not returned by the
      // linked Page subscribed_apps edge. A live thread plus the proven Page
      // activation and granted messaging permission is the actionable contract.
      reactionPermissionReady = messagesReady;
    } else {
      replyPermissionReady = directInstagram
        ? scopes.includes('instagram_business_basic')
          && scopes.includes('instagram_business_manage_comments')
          && subscribedFields.includes('comments')
        : scopes.includes('instagram_basic')
          && scopes.includes('instagram_manage_comments')
          && scopes.includes('pages_read_engagement')
          && scopes.includes('pages_show_list')
          && instagramPageActivationReady;
    }
  }
  const replySurfaceSupported = messagingSurface || commentReplySurface;
  const replyTargetReady = messagingSurface || hasCommentTarget;
  const replyWindowReady = !messagingSurface || messagingWindowOpen;
  const reactionSurfaceSupported = (thread.platform === 'instagram' && messagingSurface)
    || (thread.platform === 'facebook' && commentReplySurface);
  const reactionTargetReady = thread.platform === 'instagram'
    ? hasMessageTarget
    : hasCommentTarget;
  const reactionWindowReady = !(thread.platform === 'instagram' && messagingSurface)
    || messagingWindowOpen;
  const replySupported = replySurfaceSupported && replyTargetReady && replyWindowReady;
  const reactionSupported = reactionSurfaceSupported && reactionTargetReady && reactionWindowReady;
  const canReply = connectionReady && replyPermissionReady && replySupported;
  const canReact = connectionReady && reactionPermissionReady && reactionSupported;
  return {
    messagingSurface,
    messagingWindowOpen,
    connectionReady,
    replyPermissionReady,
    reactionPermissionReady,
    replySupported,
    reactionSupported,
    canReply,
    canReact,
    replyBlocker: canReply
      ? null
      : !connectionReady
      ? 'connection_not_ready'
      : !replyPermissionReady
      ? 'permission_not_ready'
      : messagingSurface && !messagingWindowOpen
      ? 'messaging_window_closed'
      : !replyTargetReady
      ? 'reply_target_missing'
      : 'reply_not_supported',
    reactionBlocker: canReact
      ? null
      : !connectionReady
      ? 'connection_not_ready'
      : !reactionPermissionReady
      ? 'permission_not_ready'
      : thread.platform === 'instagram' && messagingSurface && !messagingWindowOpen
      ? 'messaging_window_closed'
      : !reactionTargetReady
      ? 'reaction_target_missing'
      : 'reaction_not_supported',
  };
}

async function requireSocialInbox(res) {
  if (await socialEventSweeper.tableReady()) return true;
  res.status(503).json({ error: 'social_inbox_not_migrated' });
  return false;
}

async function requireSocialOperator(req, res, next) {
  if (req.auth.role === 'super_admin') return next();
  try {
    const { rows } = await adminPool.query(
      `SELECT 1 FROM anvatrix.users
        WHERE tenant_id=$1 AND id=$2 AND is_active=TRUE AND is_crm_user=TRUE`,
      [req.auth.tenantId, req.auth.userId],
    );
    if (!rows.length) return res.status(403).json({ error: 'crm_access_required' });
    return next();
  } catch (error) { return next(error); }
}

// A conversation belongs to whoever it is assigned to. An admin ('all' scope) sees every thread;
// everyone else sees THEIR chats plus the unassigned pool they are allowed to pick up. The linked
// customer no longer decides this — a chat and a lead are owned separately on purpose (owner's
// rule, 23-Aug-2026: "jisko chat assign wo bas usko hi dikhe, and all nhi").
function threadOwnerClause(req, params, threadAlias = 't') {
  if (!req.scope || req.scope.kind === 'all') return '';
  params.push(req.auth.userId);
  return `(${threadAlias}.assigned_user_id IS NULL OR ${threadAlias}.assigned_user_id = $${params.length})`;
}

function threadScopeClause(req, params, { threadAlias = 't' } = {}) {
  return threadOwnerClause(req, params, threadAlias);
}

function threadExistsScopeClause(req, params, threadAlias = 't') {
  return threadOwnerClause(req, params, threadAlias);
}

// Unified, tenant-safe Facebook + Instagram inbox. All CRM roles may read/reply; connecting or
// disconnecting accounts remains admin-only above.
router.get('/inbox', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  const parsed = socialInboxQuery.safeParse(req.query || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const query = parsed.data;
    const params = [req.auth.tenantId];
    const where = ['t.tenant_id=$1'];
    const add = (value) => { params.push(value); return `$${params.length}`; };
    if (query.platform) where.push(`t.platform=${add(query.platform)}`);
    if (query.kind) {
      if (['dm', 'comment', 'mention'].includes(query.kind)) {
        where.push(`t.channel_kind=${add(query.kind)}`);
      } else if (query.kind === 'story_reply') {
        const kind = add(query.kind);
        where.push(`(t.channel_kind=${kind} OR last_activity.message_type=${kind})`);
      } else {
        where.push(`last_activity.message_type=${add(query.kind)}`);
      }
    }
    if (query.status) where.push(`t.status=${add(query.status)}`);
    if (query.unread === 'true') where.push('t.unread_count>0');
    if (query.unread === 'false') where.push('t.unread_count=0');
    if (query.q) {
      const q = add(`%${query.q}%`);
      where.push(`(COALESCE(i.display_name,'') ILIKE ${q} OR COALESCE(i.username,'') ILIKE ${q}
        OR COALESCE(c.name,'') ILIKE ${q} OR COALESCE(t.last_message_preview,'') ILIKE ${q})`);
    }
    const scopeClause = threadScopeClause(req, params);
    if (scopeClause) where.push(scopeClause);
    const countParams = [...params];
    const listWhere = [...where];
    // Keyset continuation: OFFSET over a live activity-ordered list duplicates
    // or skips threads whenever new activity reorders rows between two page
    // fetches, so pages after the first anchor on the last loaded thread.
    if (query.cursor) {
      const cursorParam = add(query.cursor);
      listWhere.push(`(t.last_message_at,t.id) < (
            SELECT a.last_message_at,a.id FROM anvatrix.social_threads a
             WHERE a.tenant_id=$1 AND a.id=${cursorParam}::uuid)`);
    }
    const limitParam = add(query.limit);
    const offsetClause = query.cursor
      ? ''
      : ` OFFSET ${add((query.page - 1) * query.limit)}`;
    const [countResult, listResult] = await Promise.all([
      adminPool.query(
        `SELECT COUNT(*)::int AS total
           FROM anvatrix.social_threads t
           LEFT JOIN anvatrix.social_identities i
             ON i.id=t.identity_id AND i.tenant_id=t.tenant_id
           LEFT JOIN anvatrix.customers c
             ON c.id=t.customer_id AND c.tenant_id=t.tenant_id
           LEFT JOIN LATERAL (
             SELECT sm.message_type
               FROM anvatrix.social_messages sm
              WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
              ORDER BY sm.occurred_at DESC,sm.id DESC LIMIT 1
           ) last_activity ON TRUE
          WHERE ${where.join(' AND ')}`,
        countParams,
      ),
      adminPool.query(
        `SELECT t.id,t.platform,t.channel_kind,t.status,t.unread_count,t.last_message_preview,
              t.last_message_at,t.context,t.customer_id,
              t.assigned_user_id,t.assigned_at,
              assignee.name AS assigned_user_name,
              i.external_user_id,i.display_name,i.username,i.avatar_url,
              c.name AS customer_name,
              last_activity.message_type AS last_activity_type,
              inbound_activity.last_inbound_at,
              cc.status AS connection_status,
              cc.scopes AS connection_scopes,
              cc.subscribed_fields AS connection_subscribed_fields,
              cc.capabilities AS connection_capabilities,
              cc.last_error AS connection_last_error,
              (cc.page_token_enc IS NOT NULL) AS connection_token_set,
              action_targets.has_comment_target,
              action_targets.has_message_target
         FROM anvatrix.social_threads t
         LEFT JOIN anvatrix.social_identities i ON i.id=t.identity_id AND i.tenant_id=t.tenant_id
         LEFT JOIN anvatrix.customers c ON c.id=t.customer_id AND c.tenant_id=t.tenant_id
         LEFT JOIN anvatrix.users assignee
           ON assignee.id=t.assigned_user_id AND assignee.tenant_id=t.tenant_id
         LEFT JOIN LATERAL (
           SELECT sm.message_type
             FROM anvatrix.social_messages sm
            WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
            ORDER BY sm.occurred_at DESC,sm.id DESC LIMIT 1
         ) last_activity ON TRUE
         LEFT JOIN LATERAL (
           SELECT MAX(sm.occurred_at) AS last_inbound_at
             FROM anvatrix.social_messages sm
            WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
              AND sm.direction='inbound'
         ) inbound_activity ON TRUE
         LEFT JOIN LATERAL (
           SELECT
             EXISTS (
               SELECT 1 FROM anvatrix.social_messages sm
                WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
                  AND sm.direction='inbound'
                  AND sm.message_type IN ('comment','mention')
                  AND COALESCE(sm.external_message_id,sm.parent_external_id) IS NOT NULL
                  AND COALESCE(sm.raw_payload->>'is_deleted','false') <> 'true'
             ) AS has_comment_target,
             EXISTS (
               SELECT 1 FROM anvatrix.social_messages sm
                WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
                  AND sm.direction='inbound'
                  AND sm.message_type IN ('text','media','postback','story_reply','mention')
                  AND COALESCE(sm.external_message_id,sm.parent_external_id) IS NOT NULL
                  AND COALESCE(sm.raw_payload->>'is_deleted','false') <> 'true'
             ) AS has_message_target
         ) action_targets ON TRUE
         LEFT JOIN anvatrix.channel_connections cc
           ON cc.tenant_id=t.tenant_id AND cc.platform=t.platform
          AND cc.external_account_id=t.context->>'account_external_id'
        WHERE ${listWhere.join(' AND ')}
        ORDER BY t.last_message_at DESC,t.id DESC
        LIMIT ${limitParam}${offsetClause}`,
        params,
      ),
    ]);
    const rows = listResult.rows;
    const total = countResult.rows[0] ? countResult.rows[0].total : 0;
    return res.json({
      threads: rows.map(({
        connection_status: connectionStatus,
        connection_scopes: connectionScopes,
        connection_subscribed_fields: connectionSubscribedFields,
        connection_capabilities: connectionCapabilities,
        connection_last_error: connectionLastError,
        connection_token_set: connectionTokenSet,
        has_comment_target: hasCommentTarget,
        has_message_target: hasMessageTarget,
        ...row
      }) => {
        const capabilities = socialThreadCapabilities({
          ...row,
          connection_scopes: connectionScopes,
          connection_subscribed_fields: connectionSubscribedFields,
          connection_capabilities: connectionCapabilities,
          connection_last_error: connectionLastError,
          connection_token_set: connectionTokenSet,
          has_comment_target: hasCommentTarget,
          has_message_target: hasMessageTarget,
        }, connectionStatus);
        return {
          ...row,
          messaging_surface: capabilities.messagingSurface,
          can_reply: capabilities.canReply,
          can_react: capabilities.canReact,
          reply_blocker: capabilities.replyBlocker,
          reaction_blocker: capabilities.reactionBlocker,
        };
      }),
      page: query.page, limit: query.limit, total,
      total_pages: Math.max(1, Math.ceil(total / query.limit)),
    });
  } catch (error) { return next(error); }
});

router.get('/inbox/:threadId/messages', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  if (!z.string().uuid().safeParse(req.params.threadId).success) {
    return res.status(400).json({ error: 'invalid_thread_id' });
  }
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const limit = Math.min(Math.max(Number(req.query.limit) || 50, 1), 50);
    const before = req.query.before == null ? null : String(req.query.before);
    if (before && !z.string().uuid().safeParse(before).success) {
      return res.status(400).json({ error: 'invalid_cursor' });
    }
    const thread = await socialThreadForReply(req, req.params.threadId);
    if (!thread) return res.status(404).json({ error: 'thread_not_found' });
    const params = [req.auth.tenantId, req.params.threadId, limit + 1, before];
    const scopeClause = threadScopeClause(req, params);
    const { rows } = await adminPool.query(
      `SELECT m.id,m.platform,m.external_message_id,m.direction,m.message_type,m.body,
              m.raw_payload->>'sent_by' AS sent_by,
              m.raw_payload->'ai'->>'source' AS ai_source,
              m.sender_external_id,m.recipient_external_id,m.parent_external_id,m.media,
              m.delivery_status,m.occurred_at,
              (m.raw_payload->>'is_deleted'='true') AS is_deleted,
              (m.raw_payload->>'is_edited'='true') AS is_edited
         FROM anvatrix.social_messages m
         JOIN anvatrix.social_threads t
           ON t.tenant_id=m.tenant_id AND t.id=m.thread_id
         LEFT JOIN anvatrix.customers c
           ON c.tenant_id=t.tenant_id AND c.id=t.customer_id
        WHERE m.tenant_id=$1 AND m.thread_id=$2
          ${scopeClause ? `AND ${scopeClause}` : ''}
          AND ($4::uuid IS NULL OR (m.occurred_at,m.id) < (
            SELECT a.occurred_at,a.id FROM anvatrix.social_messages a
             WHERE a.tenant_id=$1 AND a.thread_id=$2 AND a.id=$4::uuid
          ))
        ORDER BY m.occurred_at DESC,m.id DESC LIMIT $3`,
      params,
    );
    const hasMore = rows.length > limit;
    const pageRows = rows.slice(0, limit);
    const capabilities = socialThreadCapabilities(thread, thread.connection_status);
    return res.json({
      messages: [...pageRows].reverse(),
      next_before: hasMore && pageRows.length ? pageRows[pageRows.length - 1].id : null,
      read_snapshot: before == null && pageRows.length ? {
        through_message_id: pageRows[0].id,
        read_version: thread.read_version,
      } : null,
      capabilities: {
        can_reply: capabilities.canReply,
        can_react: capabilities.canReact,
        reply_blocker: capabilities.replyBlocker,
        reaction_blocker: capabilities.reactionBlocker,
      },
    });
  } catch (error) { return next(error); }
});

router.post('/inbox/:threadId/read', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  const parsed = socialReadSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_read_snapshot' });
  if (!z.string().uuid().safeParse(req.params.threadId).success) {
    return res.status(400).json({ error: 'invalid_thread_id' });
  }
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const params = [
      req.auth.tenantId,
      req.params.threadId,
      parsed.data.through_message_id,
      parsed.data.read_version,
    ];
    const scopeClause = threadExistsScopeClause(req, params);
    const result = await adminPool.query(
      `UPDATE anvatrix.social_threads t SET unread_count=0,updated_at=now()
        WHERE t.tenant_id=$1 AND t.id=$2
          AND t.xmin::text=$4
           AND EXISTS (
             SELECT 1 FROM anvatrix.social_messages m
              WHERE m.tenant_id=t.tenant_id AND m.thread_id=t.id AND m.id=$3
                AND NOT EXISTS (
                  SELECT 1 FROM anvatrix.social_messages newer
                   WHERE newer.tenant_id=m.tenant_id AND newer.thread_id=m.thread_id
                     AND (newer.occurred_at,newer.id) > (m.occurred_at,m.id)
                )
           )
          ${scopeClause ? `AND ${scopeClause}` : ''}
        RETURNING t.id`,
      params,
    );
    if (!result.rowCount) {
      const { rows } = await adminPool.query(
        `SELECT
           EXISTS (
             SELECT 1 FROM anvatrix.social_threads t
              WHERE t.tenant_id=$1 AND t.id=$2
                ${scopeClause ? `AND ${scopeClause}` : ''}
           ) AS thread_exists,
           EXISTS (
             SELECT 1 FROM anvatrix.social_messages m
             JOIN anvatrix.social_threads t
               ON t.tenant_id=m.tenant_id AND t.id=m.thread_id
              WHERE t.tenant_id=$1 AND t.id=$2 AND m.id=$3
                ${scopeClause ? `AND ${scopeClause}` : ''}
           ) AS watermark_exists`,
        params,
      );
      if (!rows[0] || !rows[0].thread_exists) {
        return res.status(404).json({ error: 'thread_not_found' });
      }
      if (!rows[0].watermark_exists) {
        return res.status(400).json({ error: 'read_watermark_not_found' });
      }
      return res.status(409).json({ error: 'read_snapshot_stale' });
    }
    realtime.emit(req.auth.tenantId, 'social_inbox');
    return res.json({ read: true });
  } catch (error) { return next(error); }
});

// Attach every thread for one provider-scoped identity to an existing CRM
// customer. Both the thread and target customer must be visible under the
// caller's normal own/branch/all scope; the service also writes the source key
// the inbound worker probes to keep future messages from this person linked.
// Owner rule 22-Aug-2026: this manual link (plus Lead Ads) is the ONLY way a
// social person reaches the CRM — DMs/comments never auto-create a lead.
router.post('/inbox/:threadId/link-customer', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  const parsed = socialCustomerLinkSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_customer_link' });
  if (!z.string().uuid().safeParse(req.params.threadId).success) {
    return res.status(400).json({ error: 'invalid_thread_id' });
  }
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const result = await socialIdentity.linkThreadToCustomer({
      tenantId: req.auth.tenantId,
      userId: req.auth.userId,
      threadId: req.params.threadId,
      customerId: parsed.data.customer_id,
      scope: req.scope,
    });
    realtime.emit(req.auth.tenantId, 'social_inbox');
    realtime.emit(req.auth.tenantId, 'customers');
    return res.json(result);
  } catch (error) {
    if (error instanceof socialIdentity.SocialIdentityLinkError) {
      return res.status(error.status).json({ error: error.code });
    }
    return next(error);
  }
});

async function socialThreadForReply(req, threadId) {
  const params = [req.auth.tenantId, threadId];
  const scopeClause = threadScopeClause(req, params);
  const { rows } = await adminPool.query(
    `SELECT t.id,t.platform,t.channel_kind,t.external_thread_key,t.context,
            t.xmin::text AS read_version,t.unread_count,
            i.external_user_id,inbound_activity.last_inbound_at,
            COALESCE(cc.external_account_id,t.context->>'account_external_id') AS external_account_id,
            cc.status AS connection_status,
            cc.scopes AS connection_scopes,
            cc.subscribed_fields AS connection_subscribed_fields,
            cc.capabilities AS connection_capabilities,
            cc.last_error AS connection_last_error,
            (cc.page_token_enc IS NOT NULL) AS connection_token_set,
            action_targets.has_comment_target,
            action_targets.has_message_target
       FROM anvatrix.social_threads t
       JOIN anvatrix.social_identities i ON i.id=t.identity_id AND i.tenant_id=t.tenant_id
       LEFT JOIN anvatrix.customers c ON c.id=t.customer_id AND c.tenant_id=t.tenant_id
       LEFT JOIN anvatrix.channel_connections cc
         ON cc.tenant_id=t.tenant_id AND cc.platform=t.platform
        AND cc.external_account_id=t.context->>'account_external_id'
       LEFT JOIN LATERAL (
         SELECT MAX(sm.occurred_at) AS last_inbound_at
           FROM anvatrix.social_messages sm
          WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
            AND sm.direction='inbound'
       ) inbound_activity ON TRUE
       LEFT JOIN LATERAL (
         SELECT
           EXISTS (
             SELECT 1 FROM anvatrix.social_messages sm
              WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
                 AND sm.direction='inbound'
                 AND sm.message_type IN ('comment','mention')
                 AND COALESCE(sm.external_message_id,sm.parent_external_id) IS NOT NULL
                 AND COALESCE(sm.raw_payload->>'is_deleted','false') <> 'true'
           ) AS has_comment_target,
           EXISTS (
             SELECT 1 FROM anvatrix.social_messages sm
              WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id
                 AND sm.direction='inbound'
                 AND sm.message_type IN ('text','media','postback','story_reply','mention')
                 AND COALESCE(sm.external_message_id,sm.parent_external_id) IS NOT NULL
                 AND COALESCE(sm.raw_payload->>'is_deleted','false') <> 'true'
           ) AS has_message_target
       ) action_targets ON TRUE
      WHERE t.tenant_id=$1 AND t.id=$2
        ${scopeClause ? `AND ${scopeClause}` : ''}`,
    params,
  );
  return rows[0] || null;
}

function providerTarget(row) {
  if (!row) return null;
  return row.external_message_id || row.parent_external_id || null;
}

async function latestInboundTargets(tenantId, threadId, messageTypes) {
  const { rows } = await adminPool.query(
    `SELECT external_message_id,parent_external_id,id FROM anvatrix.social_messages
      WHERE tenant_id=$1 AND thread_id=$2 AND direction='inbound'
        AND message_type=ANY($3::text[])
        AND COALESCE(external_message_id,parent_external_id) IS NOT NULL
        AND COALESCE(raw_payload->>'is_deleted','false') <> 'true'
      ORDER BY occurred_at DESC,id DESC LIMIT 2`,
    [tenantId, threadId, messageTypes],
  );
  return rows;
}

async function selectedInboundTarget(tenantId, threadId, messageTypes, messageId) {
  const { rows } = await adminPool.query(
    `SELECT external_message_id,parent_external_id,id FROM anvatrix.social_messages
      WHERE tenant_id=$1 AND thread_id=$2 AND id=$4 AND direction='inbound'
        AND message_type=ANY($3::text[])
        AND COALESCE(external_message_id,parent_external_id) IS NOT NULL
        AND COALESCE(raw_payload->>'is_deleted','false') <> 'true'
      LIMIT 1`,
    [tenantId, threadId, messageTypes, messageId],
  );
  return rows[0] || null;
}

async function resolveInboundTarget({
  tenantId,
  threadId,
  messageTypes,
  targetMessageId = null,
  requireExplicitOnMultiple = false,
  missingError,
  requiredError,
}) {
  if (targetMessageId) {
    const selected = await selectedInboundTarget(
      tenantId, threadId, messageTypes, targetMessageId,
    );
    return selected
      ? { row: selected, externalId: providerTarget(selected) }
      : { error: missingError };
  }
  const candidates = await latestInboundTargets(tenantId, threadId, messageTypes);
  if (!candidates.length) return { error: missingError };
  if (requireExplicitOnMultiple && candidates.length > 1) return { error: requiredError };
  return { row: candidates[0], externalId: providerTarget(candidates[0]) };
}

function mutationHash(req, body) {
  return socialOutbound.requestHash({
    method: req.method,
    endpoint: `${req.baseUrl || ''}${req.path || ''}`,
    body,
    actorUserId: req.auth.userId,
  });
}

function sendOperationOutcome(res, outcome) {
  if (!outcome || outcome.kind === 'execute') return false;
  if (outcome.kind === 'conflict') {
    res.status(422).json({ error: 'idempotency_key_reused_with_different_body' });
    return true;
  }
  if (outcome.kind === 'in_progress') {
    res.set('Retry-After', '2');
    res.status(409).json({ error: 'request_in_progress' });
    return true;
  }
  if (outcome.kind === 'terminal') {
    if (outcome.replayed) res.set('Idempotent-Replayed', 'true');
    res.status(outcome.statusCode).json(outcome.body);
    return true;
  }
  return false;
}

async function finishProviderFailure({ error, operation, thread, connection }) {
  const tokenError = metaGraph.isTokenError(error);
  let tokenStatusResult = null;
  let tokenStatusWriteError = null;
  if (tokenError && thread.external_account_id) {
    try {
      tokenStatusResult = await channelConnections.markStatusByAccount(
        thread.platform, thread.external_account_id, 'token_expired', error.message,
        {
          tenantId: operation.tenant_id,
          connectionId: connection && connection.connectionId,
          tokenGeneration: connection && connection.tokenGeneration,
        },
      );
    } catch (statusError) {
      tokenStatusWriteError = statusError;
    }
  }

  const graphRejected = error instanceof metaGraph.GraphError && !error.outcomeUnknown;
  if (graphRejected) {
    logger.warn(
      {
        tenantId: operation.tenant_id,
        operationId: operation.id,
        threadId: thread.id,
        platform: thread.platform,
        status: error.status,
        code: error.code,
        subcode: error.subcode,
        fbtraceId: error.fbtraceId,
        err: error.message,
      },
      '[social] Meta rejected outbound social operation',
    );
    const exactTokenGenerationExpired = tokenStatusResult && tokenStatusResult.ok === true
      && tokenStatusResult.stale !== true;
    if (tokenError && !exactTokenGenerationExpired) {
      // Meta definitively rejected the old credential, so no mutation happened.
      // If the row has since refreshed/transferred (or its status write failed),
      // retain the idempotency key but make its ledger claim safely reclaimable.
      if (tokenStatusWriteError) {
        logger.warn(
          {
            err: tokenStatusWriteError.message,
            operationId: operation.id,
            tenantId: operation.tenant_id,
          },
          '[social] token rejection status write failed; outbound operation remains retryable',
        );
      }
      await socialOutbound.markRetryableTokenFailure({
        tenantId: operation.tenant_id,
        operationId: operation.id,
      });
      return {
        responseCode: 409,
        responseBody: socialOutbound.RETRYABLE_TOKEN_BODY,
        retryable: true,
      };
    }

    // Meta throttling arrives as HTTP 400 with classic codes (4/17/32/613) or
    // is_transient, not only HTTP 429, and permission loss is code 10/200 —
    // except two documented code-10 subcodes that are account state, not app
    // permission: 2018278 = outside the 24h standard messaging window,
    // 2534022 = the account's "Allow access to messages" toggle is off.
    const rateLimited = error.status === 429 || error.isTransient === true
      || [1, 2, 4, 17, 32, 613].includes(error.code);
    const windowClosed = error.code === 10 && error.subcode === 2018278;
    // 2534022 is an Instagram-messaging subcode ("Allow access to messages"
    // off); never route a Facebook rejection to the Instagram-specific copy.
    const messageAccessDisabled = thread.platform === 'instagram'
      && error.code === 10 && error.subcode === 2534022;
    const permissionMissing = [10, 200].includes(error.code);
    // Only a real Graph HTTP response carries operator-actionable provider
    // detail; a locally-thrown GraphError (input validation, status null)
    // must not surface its internal message as "Meta rejected ...".
    const detailsPart = error.status == null ? {} : {
      details: {
        provider_code: error.code == null ? null : error.code,
        provider_subcode: error.subcode == null ? null : error.subcode,
        fbtrace_id: error.fbtraceId || null,
        provider_message: String(error.message || '').slice(0, 200),
      },
    };
    const responseCode = tokenError ? 409 : (rateLimited ? 429 : 409);
    let responseBody;
    if (tokenError) responseBody = { error: 'social_token_expired' };
    else if (rateLimited) responseBody = { error: 'social_provider_rate_limited', ...detailsPart };
    else if (windowClosed) responseBody = { error: 'messaging_window_closed', ...detailsPart };
    else if (messageAccessDisabled) responseBody = { error: 'social_message_access_disabled', ...detailsPart };
    else if (permissionMissing) responseBody = { error: 'social_permission_missing', ...detailsPart };
    else responseBody = { error: 'social_provider_rejected', ...detailsPart };
    await socialOutbound.markRejected({
      tenantId: operation.tenant_id,
      operationId: operation.id,
      responseCode,
      responseBody,
      lastError: `${error.message} [code=${error.code == null ? '-' : error.code}`
        + ` subcode=${error.subcode == null ? '-' : error.subcode}`
        + ` fbtrace=${error.fbtraceId || '-'}]`,
    });
    return { responseCode, responseBody };
  }

  const responseCode = 409;
  const responseBody = { error: 'social_send_outcome_uncertain' };
  await socialOutbound.markUncertain({
    tenantId: operation.tenant_id,
    operationId: operation.id,
    responseCode,
    responseBody,
    lastError: error.message || 'provider_outcome_unknown',
  });
  return { responseCode, responseBody };
}

router.post('/inbox/:threadId/reply', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  const parsed = socialReplySchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_message' });
  if (!z.string().uuid().safeParse(req.params.threadId).success) {
    return res.status(400).json({ error: 'invalid_thread_id' });
  }
  const key = socialOutbound.parseKey(req.get('Idempotency-Key'));
  if (!key.ok) return res.status(400).json({ error: key.error });
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const requestBody = {
      text: parsed.data.text,
      ...(parsed.data.target_message_id
        ? { target_message_id: parsed.data.target_message_id }
        : {}),
    };
    const requestHash = mutationHash(req, requestBody);
    const thread = await socialThreadForReply(req, req.params.threadId);
    if (!thread) return res.status(404).json({ error: 'thread_not_found' });
    const existing = await socialOutbound.inspect({
      tenantId: req.auth.tenantId,
      idempotencyKey: key.key,
      requestHash,
    });
    if (existing && sendOperationOutcome(res, existing)) return undefined;

    const conn = await channelConnections.resolveByAccount(thread.platform, thread.external_account_id);
    if (!conn || conn.tenantId !== req.auth.tenantId || !conn.connectionId
        || !conn.pageToken || conn.status !== 'active') {
      return res.status(409).json({ error: 'social_connection_not_ready' });
    }

    const capabilities = socialThreadCapabilities(thread, conn.status);
    if (!capabilities.canReply) {
      return res.status(409).json({ error: capabilities.replyBlocker });
    }
    const direct = capabilities.messagingSurface;
    let target = null;
    if (!direct || parsed.data.target_message_id) {
      target = await resolveInboundTarget({
        tenantId: req.auth.tenantId,
        threadId: thread.id,
        messageTypes: direct
          ? ['text', 'media', 'postback', 'story_reply', 'mention']
          : thread.platform === 'instagram' ? ['comment'] : ['comment', 'mention'],
        targetMessageId: parsed.data.target_message_id || null,
        requireExplicitOnMultiple: !direct,
        missingError: 'reply_target_missing',
        requiredError: 'reply_target_required',
      });
      if (target.error) return res.status(409).json({ error: target.error });
    }
    const parentExternalId = direct ? null : target.externalId;
    const claimed = await socialOutbound.claim({
      tenantId: req.auth.tenantId,
      threadId: thread.id,
      idempotencyKey: key.key,
      requestHash,
      actionKind: 'reply',
      sentByUserId: req.auth.userId,
      requestPayload: {
        connection_id: conn.connectionId,
        platform: thread.platform,
        channel_kind: thread.channel_kind,
        messaging_surface: capabilities.messagingSurface,
        message_type: direct ? 'text' : 'comment',
        body: parsed.data.text,
        sender_external_id: thread.external_account_id,
        recipient_external_id: thread.external_user_id,
        parent_external_id: parentExternalId,
        target_external_id: direct ? thread.external_user_id : parentExternalId,
        target_message_id: target && target.row ? target.row.id || null : null,
      },
    });
    if (!claimed) throw new Error('social_outbound_claim_missing');
    if (sendOperationOutcome(res, claimed)) return undefined;
    if (claimed.kind !== 'execute') throw new Error('social_outbound_claim_not_owned');

    const operation = claimed.operation;
    const payload = operation.request_payload;
    let result;
    try {
      if (payload.messaging_surface === true || payload.channel_kind === 'dm') {
        result = payload.platform === 'facebook'
          ? await metaGraph.sendFacebookMessage(
            payload.sender_external_id, payload.recipient_external_id, payload.body, conn.pageToken,
          )
          : await metaGraph.sendInstagramMessage(
            payload.sender_external_id, payload.recipient_external_id, payload.body, conn.pageToken,
            {
              authVariant: conn.authVariant,
              facebookPageId: (conn.capabilities && conn.capabilities.facebook_page_id) || null,
            },
          );
      } else {
        result = payload.platform === 'facebook'
          ? await metaGraph.replyFacebookComment(
            payload.target_external_id, payload.body, conn.pageToken,
          )
          : await metaGraph.replyInstagramComment(
            payload.target_external_id, payload.body, conn.pageToken,
            { authVariant: conn.authVariant },
          );
      }
    } catch (error) {
      const failure = await finishProviderFailure({
        error, operation, thread, connection: conn,
      });
      if (failure.retryable) res.set('Retry-After', '1');
      return res.status(failure.responseCode).json(failure.responseBody);
    }

    const providerId = result && (result.message_id || result.id);
    if (!providerId) {
      const responseBody = { error: 'social_send_outcome_uncertain' };
      await socialOutbound.markUncertain({
        tenantId: req.auth.tenantId,
        operationId: operation.id,
        responseCode: 409,
        responseBody,
        providerResponse: result || {},
        lastError: 'provider_message_id_missing',
      });
      return res.status(409).json(responseBody);
    }

    const externalId = String(providerId);
    const responseBody = { id: externalId, sent: true };
    const pendingResponseBody = { ...responseBody, sync_pending: true };
    await socialOutbound.markSent({
      tenantId: req.auth.tenantId,
      operationId: operation.id,
      responseCode: 201,
      responseBody: pendingResponseBody,
      providerResponse: result,
      externalMessageId: externalId,
    });
    let syncPending = false;
    const materialized = await socialOutbound.materializeReply(operation.id).catch((error) => {
      syncPending = true;
      logger.warn(
        { err: error.message, operationId: operation.id, tenantId: req.auth.tenantId },
        '[social] provider send confirmed; local message reconciliation deferred',
      );
      return null;
    });
    if (materialized && materialized.inserted) {
      realtime.emit(req.auth.tenantId, 'social_inbox');
    }
    return res.status(201).json(syncPending ? pendingResponseBody : responseBody);
  } catch (error) {
    return next(error);
  }
});

router.post('/inbox/:threadId/like', authRequired, ipGate, requireSocialOperator, applyScope, async (req, res, next) => {
  const parsed = socialLikeSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  if (!z.string().uuid().safeParse(req.params.threadId).success) {
    return res.status(400).json({ error: 'invalid_thread_id' });
  }
  const key = socialOutbound.parseKey(req.get('Idempotency-Key'));
  if (!key.ok) return res.status(400).json({ error: key.error });
  try {
    if (!(await requireSocialInbox(res))) return undefined;
    const requestBody = parsed.data.target_message_id
      ? { target_message_id: parsed.data.target_message_id }
      : {};
    const requestHash = mutationHash(req, requestBody);
    const thread = await socialThreadForReply(req, req.params.threadId);
    if (!thread) return res.status(404).json({ error: 'thread_not_found' });
    const existing = await socialOutbound.inspect({
      tenantId: req.auth.tenantId,
      idempotencyKey: key.key,
      requestHash,
    });
    if (existing && sendOperationOutcome(res, existing)) return undefined;

    const conn = await channelConnections.resolveByAccount(thread.platform, thread.external_account_id);
    if (!conn || conn.tenantId !== req.auth.tenantId || !conn.connectionId
        || !conn.pageToken || conn.status !== 'active') {
      return res.status(409).json({ error: 'social_connection_not_ready' });
    }

    let reaction;
    const capabilities = socialThreadCapabilities(thread, conn.status);
    if (!capabilities.canReact) {
      return res.status(409).json({ error: capabilities.reactionBlocker });
    }
    const target = await resolveInboundTarget({
      tenantId: req.auth.tenantId,
      threadId: thread.id,
      messageTypes: thread.platform === 'facebook'
        ? ['comment', 'mention']
        : ['text', 'media', 'postback', 'story_reply', 'mention'],
      targetMessageId: parsed.data.target_message_id || null,
      requireExplicitOnMultiple: true,
      missingError: 'reaction_target_missing',
      requiredError: 'reaction_target_required',
    });
    if (target.error) return res.status(409).json({ error: target.error });
    reaction = thread.platform === 'facebook' ? 'like' : 'love';

    const claimed = await socialOutbound.claim({
      tenantId: req.auth.tenantId,
      threadId: thread.id,
      idempotencyKey: key.key,
      requestHash,
      actionKind: 'like',
      sentByUserId: req.auth.userId,
      requestPayload: {
        connection_id: conn.connectionId,
        platform: thread.platform,
        channel_kind: thread.channel_kind,
        messaging_surface: capabilities.messagingSurface,
        sender_external_id: thread.external_account_id,
        recipient_external_id: thread.external_user_id,
        target_external_id: target.externalId,
        target_message_id: target.row.id || null,
        reaction,
      },
    });
    if (!claimed) throw new Error('social_outbound_claim_missing');
    if (sendOperationOutcome(res, claimed)) return undefined;
    if (claimed.kind !== 'execute') throw new Error('social_outbound_claim_not_owned');

    const operation = claimed.operation;
    const payload = operation.request_payload;
    let result;
    try {
      result = payload.platform === 'facebook'
        ? await metaGraph.likeFacebookObject(payload.target_external_id, conn.pageToken)
        : await metaGraph.reactInstagramMessage(
          payload.sender_external_id,
          payload.recipient_external_id,
          payload.target_external_id,
          conn.pageToken,
          {
            authVariant: conn.authVariant,
            facebookPageId: (conn.capabilities && conn.capabilities.facebook_page_id) || null,
          },
        );
    } catch (error) {
      const failure = await finishProviderFailure({
        error, operation, thread, connection: conn,
      });
      if (failure.retryable) res.set('Retry-After', '1');
      return res.status(failure.responseCode).json(failure.responseBody);
    }

    const responseBody = { reacted: true, reaction: payload.reaction };
    await socialOutbound.markSent({
      tenantId: req.auth.tenantId,
      operationId: operation.id,
      responseCode: 200,
      responseBody,
      providerResponse: result || {},
      materialized: true,
    });
    return res.json(responseBody);
  } catch (error) {
    return next(error);
  }
});

module.exports = router;
module.exports.shapeFacebook = shapeFacebook; // exported for unit tests
module.exports.socialThreadCapabilities = socialThreadCapabilities; // shared with services/aiSocialReply.js
module.exports.requireSocialOperator = requireSocialOperator; // shared with routes/aiAgents.js (thread AI state)
module.exports.threadExistsScopeClause = threadExistsScopeClause;
module.exports.requireSocialOperator = requireSocialOperator; // shared with routes/aiAgents.js (thread AI state)
module.exports.threadExistsScopeClause = threadExistsScopeClause;
module.exports.shapeInstagram = shapeInstagram; // exported for unit tests
module.exports.FACEBOOK_REQUIRED_PERMISSIONS = FACEBOOK_REQUIRED_PERMISSIONS;
module.exports.FACEBOOK_REQUIRED_PAGE_TASKS = FACEBOOK_REQUIRED_PAGE_TASKS;
module.exports.FACEBOOK_SUBSCRIBED_FIELDS = FACEBOOK_SUBSCRIBED_FIELDS;
module.exports.INSTAGRAM_REQUIRED_PERMISSIONS = INSTAGRAM_REQUIRED_PERMISSIONS;
module.exports.INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS = INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS;
module.exports.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS = INSTAGRAM_REQUIRED_PAGE_PERMISSIONS;
module.exports.INSTAGRAM_REQUIRED_PAGE_TASKS = INSTAGRAM_REQUIRED_PAGE_TASKS;
// Exposed so the evidence gates can prove the withheld comment scopes restore
// the reply/react actions unchanged once App Review approves them.
module.exports.FACEBOOK_WITHHELD_COMMENT_SCOPES = WITHHELD_FACEBOOK_COMMENT_SCOPES;
module.exports.INSTAGRAM_WITHHELD_COMMENT_SCOPES = WITHHELD_INSTAGRAM_COMMENT_SCOPES;
module.exports.INSTAGRAM_SUBSCRIBED_FIELDS = INSTAGRAM_SUBSCRIBED_FIELDS;
module.exports.INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS = INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS;
module.exports.buildFacebookReturnUrl = buildFacebookReturnUrl;
module.exports.socialThreadCapabilities = socialThreadCapabilities;
module.exports.withMetaConnectionLock = withMetaConnectionLock;
module.exports.withMetaConnectionLockRetry = withMetaConnectionLockRetry;
module.exports.metaMutationLockContext = metaMutationLockContext;
module.exports.metaSubscriptionPageId = metaSubscriptionPageId;
module.exports.metaSiblingUsesPage = metaSiblingUsesPage;
module.exports.STANDARD_MESSAGING_WINDOW_MS = STANDARD_MESSAGING_WINDOW_MS;
