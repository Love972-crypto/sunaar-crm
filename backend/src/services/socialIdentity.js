'use strict';

// Social identity enrichment + explicit CRM linking. Provider calls are kept
// outside the inbox materialization transaction. Linking uses the same
// per-identity advisory key as the lead-creation worker, so a committed manual
// link is authoritative before any later inbound can auto-create a customer.
const { adminPool } = require('../db');
const channelConnections = require('./channelConnections');
const metaGraph = require('./metaGraph');
const logger = require('../logger');

const PROFILE_REFRESH_MS = 24 * 60 * 60 * 1000;
const PROFILE_FAILURE_COOLDOWN_MS = 10 * 60 * 1000;
const PROFILE_CACHE_MAX = 10000;
const profileFailureUntil = new Map();

function socialSource(platform) {
  return platform === 'instagram' ? 'instagram_dm' : 'facebook_message';
}

function identityExternalId(event, payload) {
  return payload.identityId || event.actor_external_id || event.recipient_external_id || null;
}

function fetchedRecently(metadata, nowMs) {
  const value = metadata && metadata.provider_profile_fetched_at;
  const fetchedAt = value ? Date.parse(String(value)) : Number.NaN;
  return Number.isFinite(fetchedAt) && fetchedAt > nowMs - PROFILE_REFRESH_MS;
}

function rememberProfileFailure(key, nowMs) {
  if (profileFailureUntil.size >= PROFILE_CACHE_MAX) profileFailureUntil.clear();
  profileFailureUntil.set(key, nowMs + PROFILE_FAILURE_COOLDOWN_MS);
}

async function enrichEventProfile(event, {
  queryable = adminPool,
  resolveConnection = channelConnections.resolveByAccount,
  fetchProfile = metaGraph.fetchSocialUserProfile,
  now = () => new Date(),
} = {}) {
  const payload = event && event.payload && typeof event.payload === 'object'
    ? event.payload
    : {};
  if (!event || !['facebook', 'instagram'].includes(event.platform)) return payload;
  if (payload.skipProfileEnrichment === true) return payload;
  // Meta grants Instagram profile consent from a messaging interaction, not a
  // public comment alone. Apply the same narrow rule to both platforms.
  if (payload.direction === 'outbound' || payload.messagingSurface !== true) return payload;
  if (!['message', 'postback', 'mention'].includes(event.event_kind)) return payload;
  const externalId = identityExternalId(event, payload);
  if (!externalId) return payload;

  const nowDate = now();
  const nowMs = nowDate.getTime();
  const key = `${event.tenant_id}:${event.platform}:${externalId}`;
  const failureUntil = profileFailureUntil.get(key) || 0;
  if (failureUntil > nowMs) return payload;
  if (failureUntil) profileFailureUntil.delete(key);

  const existing = await queryable.query(
    `SELECT metadata
       FROM anvatrix.social_identities
      WHERE tenant_id=$1 AND platform=$2 AND external_user_id=$3
      LIMIT 1`,
    [event.tenant_id, event.platform, String(externalId)],
  );
  if (existing.rows[0] && fetchedRecently(existing.rows[0].metadata, nowMs)) return payload;

  const connection = await resolveConnection(event.platform, event.account_external_id);
  if (!connection || connection.tenantId !== event.tenant_id
      || connection.externalAccountId !== event.account_external_id
      || connection.status !== 'active' || !connection.pageToken) {
    return payload;
  }

  try {
    const profile = await fetchProfile(
      event.platform,
      String(externalId),
      connection.pageToken,
      { authVariant: connection.authVariant },
    );
    return {
      ...payload,
      actorName: profile.displayName || payload.actorName || null,
      actorUsername: profile.username || payload.actorUsername || null,
      actorAvatarUrl: profile.avatarUrl || payload.actorAvatarUrl || null,
      profileMetadata: {
        provider_profile_fetched_at: nowDate.toISOString(),
        provider_profile_id: profile.id || String(externalId),
        provider_profile_verified: profile.isVerified === true,
      },
    };
  } catch (error) {
    rememberProfileFailure(key, nowMs);
    logger.warn(
      { err: error.message, tenantId: event.tenant_id, platform: event.platform },
      '[social-inbox] profile enrichment deferred',
    );
    return payload;
  }
}

async function persistEnrichedProfile(event, payload, { queryable = adminPool } = {}) {
  if (!event || !payload || !payload.profileMetadata) {
    return { identityUpdated: false, customerUpdated: false };
  }
  const externalId = identityExternalId(event, payload);
  if (!externalId) return { identityUpdated: false, customerUpdated: false };
  const source = socialSource(event.platform);
  const placeholder = `${event.platform === 'instagram' ? 'Instagram' : 'Facebook'} ${externalId}`;
  const { rows } = await queryable.query(
    `WITH identity_update AS (
       UPDATE anvatrix.social_identities
          SET display_name=$4,username=$5,avatar_url=$6,
              metadata=metadata || $7::jsonb,updated_at=now()
        WHERE tenant_id=$1 AND platform=$2 AND external_user_id=$3
        RETURNING customer_id
     ), customer_update AS (
       UPDATE anvatrix.customers c
          SET name=$4,updated_at=now()
        WHERE $4::text IS NOT NULL
          AND c.tenant_id=$1 AND c.name=$8
          AND c.id IN (SELECT customer_id FROM identity_update WHERE customer_id IS NOT NULL)
          AND EXISTS (
            SELECT 1 FROM anvatrix.customer_sources cs
             WHERE cs.tenant_id=c.tenant_id AND cs.customer_id=c.id
               AND cs.source=$9 AND cs.source_subtype=$3
               AND cs.metadata->>'linked_from' IS NULL
          )
        RETURNING c.id
     )
     SELECT EXISTS (SELECT 1 FROM identity_update) AS identity_updated,
            EXISTS (SELECT 1 FROM customer_update) AS customer_updated`,
    [event.tenant_id, event.platform, String(externalId), payload.actorName || null,
      payload.actorUsername || null, payload.actorAvatarUrl || null,
      JSON.stringify(payload.profileMetadata), placeholder, source],
  );
  return {
    identityUpdated: !!(rows[0] && rows[0].identity_updated),
    customerUpdated: !!(rows[0] && rows[0].customer_updated),
  };
}

class SocialIdentityLinkError extends Error {
  constructor(code, status = 409) {
    super(code);
    this.name = 'SocialIdentityLinkError';
    this.code = code;
    this.status = status;
  }
}

function customerScopeClause(scope, params, {
  assignedCol = 'c.assigned_agent_id', branchCol = 'c.branch_id',
} = {}) {
  if (!scope || scope.kind === 'all') return '';
  if (scope.kind === 'branch') {
    params.push(scope.branchId);
    return `${branchCol}=$${params.length}`;
  }
  params.push(scope.userId);
  return `${assignedCol}=$${params.length}`;
}

async function selectVisibleThread(client, { tenantId, threadId, scope, lock = false }) {
  const params = [tenantId, threadId];
  const customerScope = customerScopeClause(scope, params);
  const visibility = customerScope
    ? `(t.customer_id IS NULL OR (c.id IS NOT NULL AND ${customerScope}))`
    : 'TRUE';
  const { rows } = await client.query(
    `SELECT t.id,t.platform,t.identity_id,t.customer_id,t.context,
            i.external_user_id,i.customer_id AS identity_customer_id
       FROM anvatrix.social_threads t
       JOIN anvatrix.social_identities i
         ON i.tenant_id=t.tenant_id AND i.id=t.identity_id
       LEFT JOIN anvatrix.customers c
         ON c.tenant_id=t.tenant_id AND c.id=t.customer_id AND c.deleted_at IS NULL
      WHERE t.tenant_id=$1 AND t.id=$2 AND ${visibility}
      ${lock ? 'FOR UPDATE OF t,i' : ''}`,
    params,
  );
  return rows[0] || null;
}

async function linkThreadToCustomer({
  tenantId, userId, threadId, customerId, scope, pool = adminPool,
}) {
  const targetCustomerId = String(customerId).toLowerCase();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    // Read the external identity first, then acquire the worker's advisory key
    // before row locks. This matches the sweeper's lock order and avoids a
    // worker/link deadlock.
    let thread = await selectVisibleThread(client, { tenantId, threadId, scope });
    if (!thread) throw new SocialIdentityLinkError('thread_not_found', 404);
    await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', [
      `${tenantId}:${thread.platform}:lead:${thread.external_user_id}`,
    ]);
    thread = await selectVisibleThread(client, {
      tenantId, threadId, scope, lock: true,
    });
    if (!thread) throw new SocialIdentityLinkError('thread_not_found', 404);

    const customerParams = [tenantId, targetCustomerId];
    const targetScope = customerScopeClause(scope, customerParams);
    const target = await client.query(
      `SELECT c.id,c.name
         FROM anvatrix.customers c
        WHERE c.tenant_id=$1 AND c.id=$2 AND c.deleted_at IS NULL
          ${targetScope ? `AND ${targetScope}` : ''}
        FOR KEY SHARE OF c`,
      customerParams,
    );
    if (!target.rows.length) throw new SocialIdentityLinkError('customer_not_found', 404);

    if (thread.identity_customer_id && thread.identity_customer_id !== targetCustomerId) {
      throw new SocialIdentityLinkError('social_identity_already_linked');
    }
    if (thread.customer_id && thread.customer_id !== targetCustomerId) {
      throw new SocialIdentityLinkError('social_thread_already_linked');
    }
    const conflictingThread = await client.query(
      `SELECT id FROM anvatrix.social_threads
        WHERE tenant_id=$1 AND identity_id=$2 AND customer_id IS NOT NULL AND customer_id<>$3
        LIMIT 1 FOR UPDATE`,
      [tenantId, thread.identity_id, targetCustomerId],
    );
    if (conflictingThread.rows.length) {
      throw new SocialIdentityLinkError('social_identity_thread_conflict');
    }

    const source = socialSource(thread.platform);
    let sourceRows = await client.query(
      `SELECT id,customer_id FROM anvatrix.customer_sources
        WHERE tenant_id=$1 AND source=$2 AND source_subtype=$3
        FOR UPDATE`,
      [tenantId, source, thread.external_user_id],
    );
    if (sourceRows.rows.some((row) => row.customer_id !== targetCustomerId)) {
      throw new SocialIdentityLinkError('social_identity_source_conflict');
    }
    let sourceCreated = false;
    if (!sourceRows.rows.length) {
      await client.query(
        `UPDATE anvatrix.customer_sources SET is_last_touch=FALSE
          WHERE tenant_id=$1 AND customer_id=$2 AND is_last_touch=TRUE`,
        [tenantId, targetCustomerId],
      );
      const accountExternalId = thread.context && thread.context.account_external_id
        ? String(thread.context.account_external_id)
        : null;
      const inserted = await client.query(
        `INSERT INTO anvatrix.customer_sources
           (tenant_id,customer_id,source,source_subtype,is_first_touch,is_last_touch,
            captured_at,metadata)
         SELECT $1,$2,$3,$4,
                NOT EXISTS (SELECT 1 FROM anvatrix.customer_sources
                             WHERE tenant_id=$1 AND customer_id=$2),
                TRUE,now(),$5::jsonb
          WHERE NOT EXISTS (
            SELECT 1 FROM anvatrix.customer_sources
             WHERE tenant_id=$1 AND source=$3 AND source_subtype=$4
          )
         ON CONFLICT DO NOTHING`,
        [tenantId, targetCustomerId, source, thread.external_user_id, JSON.stringify({
          linked_from: 'social_inbox',
          linked_by_user_id: userId,
          thread_id: threadId,
          account_external_id: accountExternalId,
        })],
      );
      sourceCreated = inserted.rowCount > 0;
      sourceRows = await client.query(
        `SELECT id,customer_id FROM anvatrix.customer_sources
          WHERE tenant_id=$1 AND source=$2 AND source_subtype=$3
          FOR UPDATE`,
        [tenantId, source, thread.external_user_id],
      );
      if (!sourceRows.rows.length
          || sourceRows.rows.some((row) => row.customer_id !== targetCustomerId)) {
        throw new SocialIdentityLinkError('social_identity_source_conflict');
      }
    }

    const identity = await client.query(
      `UPDATE anvatrix.social_identities
          SET customer_id=$3,updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND (customer_id IS NULL OR customer_id=$3)
        RETURNING id`,
      [tenantId, thread.identity_id, targetCustomerId],
    );
    if (!identity.rowCount) throw new SocialIdentityLinkError('social_identity_already_linked');
    const linkedThreads = await client.query(
      `UPDATE anvatrix.social_threads
          SET customer_id=$3,updated_at=now()
        WHERE tenant_id=$1 AND identity_id=$2 AND (customer_id IS NULL OR customer_id=$3)
        RETURNING id`,
      [tenantId, thread.identity_id, targetCustomerId],
    );
    await client.query('COMMIT');
    return {
      linked: true,
      thread_id: threadId,
      identity_id: thread.identity_id,
      customer: target.rows[0],
      linked_threads: linkedThreads.rowCount,
      source_created: sourceCreated,
    };
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

module.exports = {
  PROFILE_REFRESH_MS,
  SocialIdentityLinkError,
  enrichEventProfile,
  persistEnrichedProfile,
  linkThreadToCustomer,
  socialSource,
};
