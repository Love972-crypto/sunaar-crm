'use strict';

// Shared normalized Meta delivery ingestion. Both the inline HMAC route and the
// overflow worker use these exact tenant-resolution + durable dedupe writes.
// Keeping one implementation prevents the overflow path from drifting into a
// second routing or idempotency contract.
const { adminPool } = require('../db');

// Meta timestamps and Postgres timestamps are both server-clock values. Allow a
// few seconds for serialization/clock jitter, not minutes that could bridge an
// account transfer into a different tenant.
const CONNECTION_GENERATION_SKEW_MS = 15 * 1000;
const SHARED_META_SIGNATURE_CREDENTIAL = 'shared_meta';
const INSTAGRAM_BUSINESS_SIGNATURE_CREDENTIAL = 'instagram_business';
const FACEBOOK_PAGE_AUTH_DOMAIN = 'facebook_page';
const INSTAGRAM_BUSINESS_AUTH_DOMAIN = 'instagram_business';
const WEBHOOK_AUTH_DOMAIN_MISMATCH = 'webhook_auth_domain_mismatch';
const WEBHOOK_AUTH_DOMAIN_MISSING = 'webhook_auth_domain_missing';

function asCapabilities(value) {
  return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
}

function normalizeSignatureCredential(value, { defaultShared = false } = {}) {
  if (value == null && defaultShared) return SHARED_META_SIGNATURE_CREDENTIAL;
  if (value === SHARED_META_SIGNATURE_CREDENTIAL
      || value === INSTAGRAM_BUSINESS_SIGNATURE_CREDENTIAL) return value;
  return null;
}

function webhookAuthDomainForSignatureCredential(signatureCredential) {
  const normalized = normalizeSignatureCredential(signatureCredential);
  if (normalized === SHARED_META_SIGNATURE_CREDENTIAL) return FACEBOOK_PAGE_AUTH_DOMAIN;
  if (normalized === INSTAGRAM_BUSINESS_SIGNATURE_CREDENTIAL) {
    return INSTAGRAM_BUSINESS_AUTH_DOMAIN;
  }
  return null;
}

function webhookAuthDomainForConnection(platform, capabilities) {
  if (platform === 'facebook') return FACEBOOK_PAGE_AUTH_DOMAIN;
  if (platform !== 'instagram') return null;
  return asCapabilities(capabilities).instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH_DOMAIN
    ? INSTAGRAM_BUSINESS_AUTH_DOMAIN
    : FACEBOOK_PAGE_AUTH_DOMAIN;
}

function signatureCredentialFromOptions(opts = {}) {
  return normalizeSignatureCredential(opts.signatureCredential, {
    // Internal callers which pre-date the separate Instagram application are
    // part of the shared/Page auth domain. Public webhook routes and the spool
    // worker always pass an explicit, HMAC-derived credential.
    defaultShared: !Object.prototype.hasOwnProperty.call(opts, 'signatureCredential'),
  });
}

function webhookAuthDomainDisposition(platform, capabilities, signatureCredential) {
  const signedDomain = webhookAuthDomainForSignatureCredential(signatureCredential);
  if (!signedDomain) return WEBHOOK_AUTH_DOMAIN_MISSING;
  return signedDomain === webhookAuthDomainForConnection(platform, capabilities)
    ? 'current_webhook_auth_domain'
    : WEBHOOK_AUTH_DOMAIN_MISMATCH;
}

async function enqueueLeadgen(conn, lead, queryable = adminPool) {
  const result = await queryable.query(
    `INSERT INTO anvatrix.ai_inbound_jobs
       (tenant_id, connection_id, platform, kind, external_id, page_id, form_id, ad_id)
     VALUES ($1, $2, 'facebook', 'leadgen', $3, $4, $5, $6)
     ON CONFLICT (platform, external_id) DO NOTHING`,
    [conn.tenantId, conn.connectionId, lead.leadgenId, lead.pageId,
      lead.formId || null, lead.adId || null],
  );
  return result.rowCount > 0;
}

async function enqueueSocialEvent(conn, event, queryable = adminPool) {
  const result = await queryable.query(
    `INSERT INTO anvatrix.social_inbound_events
       (tenant_id, connection_id, platform, event_kind, external_event_id,
        account_external_id, actor_external_id, recipient_external_id,
        external_thread_key, occurred_at, payload)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11::jsonb)
     ON CONFLICT (tenant_id, platform, external_event_id) DO NOTHING`,
    [conn.tenantId, conn.connectionId, event.platform, event.kind, event.externalEventId,
      event.accountId, event.actorId || null, event.recipientId || null, event.threadKey,
      event.occurredAt, JSON.stringify(event)],
  );
  return result.rowCount > 0;
}

async function processLeadgen(lead, opts = {}) {
  if (!lead || !lead.pageId || !lead.leadgenId) return { status: 'ignored', enqueued: false };
  return processCurrentItem({ type: 'leadgen', payload: lead }, opts);
}

async function processSocialEvent(event, opts = {}) {
  if (!event || !event.platform || !event.accountId || !event.externalEventId) {
    return { status: 'ignored', enqueued: false };
  }
  return processCurrentItem({ type: 'social', payload: event }, opts);
}

function normalizeItems(leads = [], socialEvents = []) {
  return [
    ...leads.map((payload) => ({ type: 'leadgen', payload })),
    ...socialEvents.map((payload) => ({ type: 'social', payload })),
  ];
}

function accountForItem(item) {
  if (!item || typeof item !== 'object' || !item.payload) return null;
  if (item.type === 'leadgen' && item.payload.pageId) {
    return { platform: 'facebook', accountId: String(item.payload.pageId) };
  }
  if (item.type === 'social' && item.payload.platform && item.payload.accountId) {
    return {
      platform: String(item.payload.platform),
      accountId: String(item.payload.accountId),
    };
  }
  return null;
}

function providerOccurredAtMs(item) {
  if (!item || !item.payload) return null;
  if (item.type === 'leadgen') {
    const value = Number(item.payload.createdTime);
    if (!Number.isFinite(value) || value <= 0) return null;
    return value < 100000000000 ? value * 1000 : value;
  }
  if (item.type === 'social' && item.payload.occurredAt) {
    // Fail closed for legacy/alternate normalized items. occurredAt may be a
    // receipt-time fallback; only the parser's explicit provenance bit proves
    // that it came from Meta and is safe for connection-generation routing.
    if (item.payload.providerTimestampPresent !== true) return null;
    const value = Date.parse(item.payload.occurredAt);
    return Number.isFinite(value) ? value : null;
  }
  return null;
}

function connectionGenerationDisposition(item, connectionCreatedAt, skewMs = CONNECTION_GENERATION_SKEW_MS) {
  const connectionMs = new Date(connectionCreatedAt).getTime();
  if (!Number.isFinite(connectionMs)) return 'current_generation';
  const eventMs = providerOccurredAtMs(item);
  if (!Number.isFinite(eventMs)) return 'timestamp_missing';
  return eventMs + skewMs < connectionMs ? 'stale_generation' : 'current_generation';
}

function predatesConnectionGeneration(item, connectionCreatedAt, skewMs = CONNECTION_GENERATION_SKEW_MS) {
  return connectionGenerationDisposition(item, connectionCreatedAt, skewMs) === 'stale_generation';
}

function shapeConnection(row) {
  const capabilities = asCapabilities(row.capabilities);
  return {
    tenantId: row.tenant_id,
    connectionId: row.id,
    platform: row.platform,
    externalAccountId: row.external_account_id,
    status: row.status,
    createdAt: row.created_at,
    capabilities,
    authVariant: row.platform === 'instagram'
      ? webhookAuthDomainForConnection(row.platform, capabilities)
      : null,
  };
}

async function processCurrentItem(item, opts = {}) {
  const account = accountForItem(item);
  if (!account) return { status: 'ignored', enqueued: false };
  const pool = opts.pool || adminPool;
  const client = await pool.connect();
  let open = false;
  try {
    await client.query('BEGIN');
    open = true;
    const selected = await client.query(
      `SELECT cc.id,cc.tenant_id,cc.platform,cc.external_account_id,cc.status,cc.created_at,
              COALESCE(to_jsonb(cc)->'capabilities','{}'::jsonb) AS capabilities
         FROM anvatrix.channel_connections cc
        WHERE cc.platform=$1 AND cc.external_account_id=$2
          AND cc.status IN ('active','token_expired')
        ORDER BY (status='active') DESC,created_at DESC,id
        LIMIT 1
        FOR UPDATE`,
      [account.platform, account.accountId],
    );
    if (!selected.rows.length) {
      await client.query('COMMIT');
      open = false;
      return { status: 'unknown_account', enqueued: false };
    }
    const conn = shapeConnection(selected.rows[0]);
    const authDisposition = webhookAuthDomainDisposition(
      conn.platform,
      conn.capabilities,
      signatureCredentialFromOptions(opts),
    );
    if (authDisposition !== 'current_webhook_auth_domain') {
      await client.query('COMMIT');
      open = false;
      return { status: authDisposition, enqueued: false };
    }
    const generation = connectionGenerationDisposition(item, conn.createdAt);
    if (generation !== 'current_generation') {
      await client.query('COMMIT');
      open = false;
      return { status: generation, enqueued: false };
    }
    const enqueued = item.type === 'leadgen'
      ? await enqueueLeadgen(conn, item.payload, client)
      : await enqueueSocialEvent(conn, item.payload, client);
    await client.query('COMMIT');
    open = false;
    return { status: 'handled', enqueued, conn };
  } catch (error) {
    if (open) await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function validateFrozenRoute(item, queryable = adminPool, { lock = false } = {}) {
  if (!Object.prototype.hasOwnProperty.call(item, 'route')) return undefined;
  if (!item.route) return null;
  const account = accountForItem(item);
  if (!account
      || item.route.platform !== account.platform
      || String(item.route.externalAccountId) !== account.accountId) {
    throw new Error('Meta spool frozen route does not match its normalized item');
  }
  const result = await queryable.query(
    `SELECT cc.id,cc.tenant_id,cc.platform,cc.external_account_id,cc.status,cc.created_at,
            COALESCE(to_jsonb(cc)->'capabilities','{}'::jsonb) AS capabilities
       FROM anvatrix.channel_connections cc
      WHERE id=$1 AND tenant_id=$2 AND platform=$3 AND external_account_id=$4
        AND status IN ('active','token_expired')
      ${lock ? 'FOR UPDATE' : ''}`,
    [item.route.connectionId, item.route.tenantId, account.platform, account.accountId],
  );
  if (!result.rows.length) return null;
  return shapeConnection(result.rows[0]);
}

// The receipt-time owner check and downstream dedupe INSERT are one transaction
// under a channel_connections row lock. Disconnect/account transfer therefore
// happens entirely before this item (and it is dropped) or entirely after its
// frozen-owner enqueue; it can never split the two statements and cross-route a
// lead/event into the wrong tenant.
async function processFrozenItem(item, opts = {}) {
  if (!item.route) return { status: 'unknown_account', enqueued: false };
  const pool = opts.pool || adminPool;
  const client = await pool.connect();
  let open = false;
  try {
    await client.query('BEGIN');
    open = true;
    const frozen = await validateFrozenRoute(item, client, { lock: true });
    if (!frozen) {
      await client.query('COMMIT');
      open = false;
      return { status: 'unknown_account', enqueued: false };
    }
    const signatureCredential = signatureCredentialFromOptions(opts);
    const signedDomain = webhookAuthDomainForSignatureCredential(signatureCredential);
    const currentDomain = webhookAuthDomainForConnection(frozen.platform, frozen.capabilities);
    const frozenDomain = item.route.webhookAuthDomain || null;
    if (opts.requireFrozenAuthDomain === true && !frozenDomain) {
      throw new Error('Meta spool item is missing its frozen webhook auth domain');
    }
    if (!signedDomain) {
      await client.query('COMMIT');
      open = false;
      return { status: WEBHOOK_AUTH_DOMAIN_MISSING, enqueued: false };
    }
    // This comparison runs under the same connection-row lock as the enqueue.
    // A Page-linked/direct mode switch therefore wins wholly before the item
    // (which is quarantined) or wholly after the old-domain enqueue.
    if (signedDomain !== currentDomain
        || (frozenDomain && (frozenDomain !== signedDomain || frozenDomain !== currentDomain))) {
      await client.query('COMMIT');
      open = false;
      return { status: WEBHOOK_AUTH_DOMAIN_MISMATCH, enqueued: false };
    }
    const generation = connectionGenerationDisposition(item, frozen.createdAt);
    if (generation !== 'current_generation') {
      await client.query('COMMIT');
      open = false;
      return { status: generation, enqueued: false };
    }
    let enqueued;
    if (item.type === 'leadgen') {
      if (!item.payload || !item.payload.pageId || !item.payload.leadgenId) {
        await client.query('COMMIT');
        open = false;
        return { status: 'ignored', enqueued: false };
      }
      enqueued = await enqueueLeadgen(frozen, item.payload, client);
    } else if (item.type === 'social') {
      enqueued = await enqueueSocialEvent(frozen, item.payload, client);
    } else if (item.type === 'redacted') {
      await client.query('COMMIT');
      open = false;
      return { status: 'ignored', enqueued: false };
    } else {
      throw new Error('unknown Meta spool item type');
    }
    await client.query('COMMIT');
    open = false;
    return { status: 'handled', enqueued, conn: frozen };
  } catch (error) {
    if (open) await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function processItem(item, opts = {}) {
  if (!item || typeof item !== 'object') throw new Error('invalid Meta spool item');
  if (item.type === 'redacted') return { status: 'ignored', enqueued: false };
  if (Object.prototype.hasOwnProperty.call(item, 'route')) return processFrozenItem(item, opts);
  if (item.type === 'leadgen') return processLeadgen(item.payload, opts);
  if (item.type === 'social') return processSocialEvent(item.payload, opts);
  throw new Error('unknown Meta spool item type');
}

module.exports = {
  SHARED_META_SIGNATURE_CREDENTIAL,
  INSTAGRAM_BUSINESS_SIGNATURE_CREDENTIAL,
  FACEBOOK_PAGE_AUTH_DOMAIN,
  INSTAGRAM_BUSINESS_AUTH_DOMAIN,
  WEBHOOK_AUTH_DOMAIN_MISMATCH,
  WEBHOOK_AUTH_DOMAIN_MISSING,
  normalizeSignatureCredential,
  webhookAuthDomainForSignatureCredential,
  webhookAuthDomainForConnection,
  webhookAuthDomainDisposition,
  enqueueLeadgen,
  enqueueSocialEvent,
  processLeadgen,
  processSocialEvent,
  normalizeItems,
  accountForItem,
  providerOccurredAtMs,
  connectionGenerationDisposition,
  predatesConnectionGeneration,
  processCurrentItem,
  validateFrozenRoute,
  processFrozenItem,
  processItem,
};
