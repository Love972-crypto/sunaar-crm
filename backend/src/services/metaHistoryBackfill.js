'use strict';

// Bounded first-connect Messenger/Instagram history import. Scheduling, leases,
// cursors and retry state live inside channel_connections.capabilities so the
// feature is additive on existing installs. Individual provider messages enter
// the same social_inbound_events queue as webhooks, preserving one dedupe and
// materialization path.
const crypto = require('node:crypto');
const { adminPool, metaSessionPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const channelConnections = require('./channelConnections');
const metaAdvisoryLocks = require('./metaAdvisoryLocks');
const metaGraph = require('./metaGraph');

const HISTORY_KEY = 'history_backfill';
const VERSION = 1;
const HARD_MAX_CONVERSATIONS = 50;
const HARD_MAX_MESSAGES_PER_CONVERSATION = 20;
const HARD_MAX_MESSAGES = 1000;
const HARD_MAX_ATTEMPTS = 8;
const MAX_LEASE_MS = 2 * 60 * 1000;
const MAX_CUTOFF_DAYS = 30;
const INSTAGRAM_BUSINESS_AUTH = 'instagram_business';

function boundedInt(value, fallback, min, max) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.max(min, Math.min(Math.floor(number), max));
}

function cfg() {
  const inbox = config.socialInbox || {};
  return {
    cutoffDays: boundedInt(
      inbox.historyCutoffDays, MAX_CUTOFF_DAYS, 1, MAX_CUTOFF_DAYS,
    ),
    maxConversations: boundedInt(
      inbox.historyMaxConversations, HARD_MAX_CONVERSATIONS, 1, HARD_MAX_CONVERSATIONS,
    ),
    maxMessagesPerConversation: boundedInt(
      inbox.historyMaxMessagesPerConversation,
      HARD_MAX_MESSAGES_PER_CONVERSATION,
      1,
      HARD_MAX_MESSAGES_PER_CONVERSATION,
    ),
    maxMessages: boundedInt(
      inbox.historyMaxMessages, HARD_MAX_MESSAGES, 1, HARD_MAX_MESSAGES,
    ),
    maxAttempts: boundedInt(
      inbox.historyMaxAttempts, HARD_MAX_ATTEMPTS, 1, HARD_MAX_ATTEMPTS,
    ),
    leaseMs: boundedInt(inbox.historyLeaseMs, MAX_LEASE_MS, 30 * 1000, MAX_LEASE_MS),
  };
}

function asObject(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return value;
}

function asArray(value) {
  return Array.isArray(value) ? value : [];
}

function iso(value, fallback = null) {
  const time = value instanceof Date ? value.getTime() : Date.parse(String(value || ''));
  return Number.isFinite(time) ? new Date(time).toISOString() : fallback;
}

function initialState({
  platform, accountId, facebookPageId, authVariant = 'facebook_page', now = new Date(),
}) {
  const options = cfg();
  const cutoff = new Date(now.getTime() - options.cutoffDays * 24 * 60 * 60 * 1000);
  return {
    v: VERSION,
    status: 'scheduled',
    phase: 'conversation',
    platform,
    account_external_id: String(accountId),
    facebook_page_id: String(facebookPageId),
    ...(authVariant === INSTAGRAM_BUSINESS_AUTH
      ? { instagram_auth_variant: INSTAGRAM_BUSINESS_AUTH }
      : {}),
    cutoff_at: cutoff.toISOString(),
    conversation_after: null,
    current_conversation_id: null,
    current_conversation_updated_at: null,
    next_conversation_after: null,
    current_has_next: false,
    participants: [],
    pending_messages: [],
    pending_index: 0,
    conversations_seen: 0,
    messages_seen: 0,
    messages_enqueued: 0,
    messages_skipped: 0,
    requests: 0,
    attempts: 0,
    next_attempt_at: now.toISOString(),
    lease_owner: null,
    lease_until: null,
    started_at: null,
    completed_at: null,
    completion_reason: null,
    last_error_code: null,
  };
}

function stateForSchedule(existing, values) {
  const current = asObject(existing);
  const sameAccount = current.v === VERSION
    && String(current.account_external_id || '') === String(values.accountId)
    && String(current.facebook_page_id || '') === String(values.facebookPageId)
    && String(current.instagram_auth_variant || '')
      === String(values.authVariant === INSTAGRAM_BUSINESS_AUTH
        ? INSTAGRAM_BUSINESS_AUTH
        : '');
  if (sameAccount && ['scheduled', 'running', 'retry', 'complete'].includes(current.status)) {
    return current;
  }
  return initialState(values);
}

function historyStateMatchesConnection(row, stateValue) {
  const state = asObject(stateValue);
  const capabilities = asObject(row && row.capabilities);
  const platform = String(row && row.platform || state.platform || '');
  const accountId = String(row && row.external_account_id || state.account_external_id || '');
  if (!['facebook', 'instagram'].includes(platform) || !accountId
      || Number(state.v) !== VERSION
      || String(state.platform || '') !== platform
      || String(state.account_external_id || '') !== accountId) return false;

  const directInstagram = platform === 'instagram'
    && capabilities.instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH;
  if (directInstagram) {
    return state.instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH
      && String(state.facebook_page_id || '') === accountId;
  }
  const expectedOwnerId = platform === 'facebook'
    ? String(row.fb_page_id || accountId)
    : String(capabilities.facebook_page_id || '');
  return (state.instagram_auth_variant == null || state.instagram_auth_variant === '')
    && !!expectedOwnerId
    && String(state.facebook_page_id || '') === expectedOwnerId;
}

async function scheduleConnection({
  tenantId, platform, accountId, facebookPageId, authVariant = 'facebook_page',
  ready, queryable = adminPool, now = new Date(),
}) {
  if (!ready || !tenantId || !['facebook', 'instagram'].includes(platform)
      || !accountId || (!facebookPageId && authVariant !== INSTAGRAM_BUSINESS_AUTH)) {
    return { scheduled: false };
  }
  const historyOwnerId = authVariant === INSTAGRAM_BUSINESS_AUTH
    ? String(accountId)
    : String(facebookPageId);
  const { rows } = await queryable.query(
    `SELECT id,capabilities
       FROM anvatrix.channel_connections
      WHERE tenant_id=$1 AND platform=$2 AND external_account_id=$3
        AND status='active' AND page_token_enc IS NOT NULL
      LIMIT 1`,
    [tenantId, platform, String(accountId)],
  );
  const row = rows[0];
  if (!row) return { scheduled: false };
  const capabilities = asObject(row.capabilities);
  const next = stateForSchedule(capabilities[HISTORY_KEY], {
    platform,
    accountId: String(accountId),
    facebookPageId: historyOwnerId,
    authVariant,
    now,
  });
  if (next === capabilities[HISTORY_KEY]) return { scheduled: false, preserved: true };
  await queryable.query(
    `UPDATE anvatrix.channel_connections
        SET capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
              '{history_backfill}',$2::jsonb,TRUE),updated_at=now()
      WHERE id=$1 AND status='active'`,
    [row.id, JSON.stringify(next)],
  );
  return { scheduled: true };
}

// OAuth scheduling is intentionally a lightweight best-effort write after the
// connection itself is committed. Repair a transient miss from active,
// messaging-ready rows so one DB blip cannot require a client reconnect. The
// scan also repairs a stale state left by an auth-mode/account generation
// switch. That is a security boundary: cursors minted by graph.facebook.com
// must never be replayed against graph.instagram.com (or the reverse). The
// provider-free scan is bounded and its compare-and-set UPDATE is safe across
// replicas. Instagram uses the linked Page id stored on its own connection; it
// never depends on a separately connected Facebook row.
async function repairMissingSchedule({
  tenantId = null, queryable = adminPool, now = new Date(), limit = 25,
} = {}) {
  const params = [Math.max(1, Math.min(Number(limit) || 25, 25))];
  let tenantClause = '';
  if (tenantId) {
    params.push(tenantId);
    tenantClause = `AND c.tenant_id=$${params.length}`;
  }
  const { rows } = await queryable.query(
    `SELECT c.id,c.tenant_id,c.platform,c.external_account_id,c.scopes,
            c.subscribed_fields,c.capabilities,c.fb_page_id,c.ig_business_id
      FROM anvatrix.channel_connections c
      WHERE c.platform IN ('facebook','instagram')
        AND c.status='active' AND c.page_token_enc IS NOT NULL
        AND (
          NOT (COALESCE(c.capabilities,'{}'::jsonb) ? 'history_backfill')
          OR c.capabilities#>>'{history_backfill,v}' IS DISTINCT FROM '${VERSION}'
          OR c.capabilities#>>'{history_backfill,platform}' IS DISTINCT FROM c.platform
          OR c.capabilities#>>'{history_backfill,account_external_id}'
               IS DISTINCT FROM c.external_account_id
          OR c.capabilities#>>'{history_backfill,status}' IS NULL
          OR c.capabilities#>>'{history_backfill,status}'
               NOT IN (
                 'scheduled','running','retry','complete',
                 'failed','blocked_token','blocked_permission'
               )
          OR (
            c.platform='instagram'
            AND c.capabilities->>'instagram_auth_variant'='instagram_business'
            AND (
              c.capabilities#>>'{history_backfill,instagram_auth_variant}'
                   IS DISTINCT FROM 'instagram_business'
              OR c.capabilities#>>'{history_backfill,facebook_page_id}'
                   IS DISTINCT FROM c.external_account_id
            )
          )
          OR (
            NOT (
              c.platform='instagram'
              AND c.capabilities->>'instagram_auth_variant'='instagram_business'
            )
            AND (
              COALESCE(c.capabilities#>>'{history_backfill,instagram_auth_variant}','') <> ''
              OR c.capabilities#>>'{history_backfill,facebook_page_id}' IS DISTINCT FROM
                   CASE
                     WHEN c.platform='facebook'
                       THEN COALESCE(c.fb_page_id,c.external_account_id)
                     ELSE c.capabilities->>'facebook_page_id'
                   END
            )
          )
        )
        ${tenantClause}
      ORDER BY c.created_at,c.id
      LIMIT $1`,
    params,
  );
  for (const row of rows) {
    const capabilities = asObject(row.capabilities);
    const authVariant = row.platform === 'instagram'
      && capabilities.instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH
      ? INSTAGRAM_BUSINESS_AUTH
      : 'facebook_page';
    const facebookPageId = row.platform === 'facebook'
      ? (row.fb_page_id || row.external_account_id)
      : authVariant === INSTAGRAM_BUSINESS_AUTH
        ? row.external_account_id
        : capabilities.facebook_page_id;
    if (!facebookPageId) continue;
    const existingState = capabilities[HISTORY_KEY];
    const state = stateForSchedule(existingState, {
      platform: row.platform,
      accountId: row.external_account_id,
      facebookPageId,
      authVariant,
      now,
    });
    const syntheticClaim = {
      platform: row.platform,
      accountId: row.external_account_id,
      state,
    };
    if (!connectionReady(row, syntheticClaim)) continue;
    // eslint-disable-next-line no-await-in-loop
    const repaired = await queryable.query(
      `UPDATE anvatrix.channel_connections
          SET capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
                '{history_backfill}',$2::jsonb,TRUE),updated_at=now()
        WHERE id=$1 AND status='active' AND page_token_enc IS NOT NULL
          AND COALESCE(capabilities->'history_backfill','null'::jsonb)=$3::jsonb`,
      [
        row.id,
        JSON.stringify(state),
        JSON.stringify(existingState === undefined ? null : existingState),
      ],
    );
    if (repaired.rowCount) return { repaired: true, connectionId: row.id };
  }
  return { repaired: false };
}

function publicStatus(state) {
  const value = asObject(state);
  if (!value.status) return null;
  const safeCodes = new Set([
    'connection_inactive',
    'cursor_stalled',
    'permission_missing',
    'provider_permanent',
    'provider_transient',
    'retry_exhausted',
    'token_expired',
  ]);
  return {
    status: String(value.status),
    messages_enqueued: Number(value.messages_enqueued) || 0,
    messages_skipped: Number(value.messages_skipped) || 0,
    completed_at: iso(value.completed_at),
    blocker: value.status !== 'complete' && safeCodes.has(value.last_error_code)
      ? value.last_error_code
      : null,
  };
}

async function claimOne({
  tenantId = null, queryable = adminPool, now = new Date(),
  owner = `${process.pid}:${crypto.randomUUID()}`,
} = {}) {
  const options = cfg();
  const nowIso = now.toISOString();
  const leaseUntil = new Date(now.getTime() + options.leaseMs).toISOString();
  // Keep the timestamp comparison and JSON text value on separate placeholders.
  // PostgreSQL otherwise infers $2 as timestamptz in the candidate predicates,
  // which cannot be COALESCEd with the text returned by JSONB #>> below.
  const params = [owner, nowIso, leaseUntil, nowIso];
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
           AND c.capabilities ? 'history_backfill'
           AND c.capabilities#>>'{history_backfill,v}'='${VERSION}'
           AND c.capabilities#>>'{history_backfill,platform}'=c.platform
           AND c.capabilities#>>'{history_backfill,account_external_id}'=c.external_account_id
           AND (
             (
               c.platform='instagram'
               AND c.capabilities->>'instagram_auth_variant'='instagram_business'
               AND c.capabilities#>>'{history_backfill,instagram_auth_variant}'
                     ='instagram_business'
               AND c.capabilities#>>'{history_backfill,facebook_page_id}'
                     =c.external_account_id
             )
             OR (
               NOT (
                 c.platform='instagram'
                 AND c.capabilities->>'instagram_auth_variant'='instagram_business'
               )
               AND COALESCE(c.capabilities#>>'{history_backfill,instagram_auth_variant}','')=''
               AND c.capabilities#>>'{history_backfill,facebook_page_id}'=
                     CASE
                       WHEN c.platform='facebook'
                         THEN COALESCE(c.fb_page_id,c.external_account_id)
                       ELSE c.capabilities->>'facebook_page_id'
                     END
             )
           )
           AND c.capabilities#>>'{history_backfill,status}' IN ('scheduled','running','retry')
          AND COALESCE((c.capabilities#>>'{history_backfill,next_attempt_at}')::timestamptz,
                       '-infinity'::timestamptz) <= $2::timestamptz
          AND COALESCE((c.capabilities#>>'{history_backfill,lease_until}')::timestamptz,
                       '-infinity'::timestamptz) <= $2::timestamptz
          ${tenantClause}
        ORDER BY COALESCE((c.capabilities#>>'{history_backfill,next_attempt_at}')::timestamptz,
                          c.created_at),c.id
        FOR UPDATE SKIP LOCKED
        LIMIT 1
     )
     UPDATE anvatrix.channel_connections c
        SET capabilities=jsonb_set(
              c.capabilities,'{history_backfill}',
              (c.capabilities->'history_backfill') || jsonb_build_object(
                'status','running','lease_owner',$1,'lease_until',$3,
                'started_at',COALESCE(
                  c.capabilities#>>'{history_backfill,started_at}',$4::text
                ),
                'next_attempt_at',NULL
              ),TRUE
            ),updated_at=now()
       FROM candidate
      WHERE c.id=candidate.id
      RETURNING c.id,c.tenant_id,c.platform,c.external_account_id,
                c.capabilities->'history_backfill' AS history_backfill`,
    params,
  );
  if (!rows[0]) return null;
  return {
    id: rows[0].id,
    tenantId: rows[0].tenant_id,
    platform: rows[0].platform,
    accountId: rows[0].external_account_id,
    owner,
    state: asObject(rows[0].history_backfill),
  };
}

function hasTask(tasks, task) {
  const values = asArray(tasks).map(String);
  return values.includes(task) || values.includes(`PROFILE_PLUS_${task}`) || values.includes('MANAGE');
}

function connectionReady(row, claim) {
  const scopes = asArray(row.scopes).map(String);
  const fields = asArray(row.subscribed_fields).map(String);
  const capabilities = asObject(row.capabilities);
  const tasks = asArray(capabilities.page_tasks);
  if (!historyStateMatchesConnection({
    ...row,
    platform: claim.platform,
    external_account_id: claim.accountId,
  }, claim.state)) return false;
  if (!fields.includes('messages')) return false;
  if (claim.platform === 'facebook') {
    return ['pages_manage_metadata', 'pages_read_engagement', 'pages_messaging']
      .every((scope) => scopes.includes(scope))
      && ['MESSAGING', 'MODERATE'].every((task) => hasTask(tasks, task));
  }
  if (capabilities.instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH) {
    return ['instagram_business_basic', 'instagram_business_manage_messages']
      .every((scope) => scopes.includes(scope));
  }
  return ['instagram_basic', 'instagram_manage_messages', 'pages_manage_metadata', 'pages_read_engagement']
    .every((scope) => scopes.includes(scope))
    && hasTask(tasks, 'MESSAGING')
    && String(capabilities.facebook_page_id || '')
      === String(claim.state.facebook_page_id || '');
}

async function loadActiveContext(client, claim) {
  const { rows } = await client.query(
    `SELECT c.id,c.tenant_id,c.platform,c.external_account_id,c.status,c.scopes,
            c.subscribed_fields,c.capabilities,c.fb_page_id,c.ig_business_id
       FROM anvatrix.channel_connections c
      WHERE c.id=$1 AND c.status='active' AND c.page_token_enc IS NOT NULL
      LIMIT 1`,
    [claim.id],
  );
  const row = rows[0];
  if (!row || row.tenant_id !== claim.tenantId || row.platform !== claim.platform
      || row.external_account_id !== claim.accountId) return null;
  const capabilities = asObject(row.capabilities);
  const currentState = asObject(capabilities[HISTORY_KEY]);
  // Repair is deliberately bounded and cannot be the safety boundary. Recheck
  // the durable state after the account lock so a second stale row, or a mode
  // switch between claim and execution, can never carry a cursor to the other
  // Graph host.
  if (currentState.lease_owner !== claim.owner
      || !historyStateMatchesConnection(row, currentState)) return null;
  const resolved = await channelConnections.resolveByAccount(
    claim.platform, claim.accountId, client,
  );
  if (!resolved || resolved.connectionId !== claim.id || resolved.status !== 'active'
      || !resolved.pageToken) return null;
  const authVariant = row.platform === 'instagram'
    && capabilities.instagram_auth_variant === INSTAGRAM_BUSINESS_AUTH
    ? INSTAGRAM_BUSINESS_AUTH
    : 'facebook_page';
  return {
    ...row,
    pageToken: resolved.pageToken,
    tokenGeneration: resolved.tokenGeneration,
    authVariant,
    pageId: claim.platform === 'facebook'
      ? (row.fb_page_id || claim.accountId)
      : authVariant === INSTAGRAM_BUSINESS_AUTH
        ? claim.accountId
        : capabilities.facebook_page_id,
  };
}

function releaseState(state, now = new Date()) {
  return {
    ...state,
    lease_owner: null,
    lease_until: null,
    next_attempt_at: state.status === 'running' ? now.toISOString() : state.next_attempt_at,
  };
}

function completeState(state, reason, now = new Date()) {
  return releaseState({
    ...state,
    status: 'complete',
    phase: 'complete',
    conversation_after: null,
    current_conversation_id: null,
    current_conversation_updated_at: null,
    next_conversation_after: null,
    current_has_next: false,
    participants: [],
    pending_messages: [],
    pending_index: 0,
    attempts: 0,
    next_attempt_at: null,
    completed_at: now.toISOString(),
    completion_reason: reason,
    last_error_code: null,
  }, now);
}

function boundsReached(state, options) {
  return (Number(state.conversations_seen) || 0) >= options.maxConversations
    || (Number(state.messages_seen) || 0) >= options.maxMessages;
}

function stepBoundsReached(state, options) {
  return (Number(state.messages_seen) || 0) >= options.maxMessages
    || (state.phase === 'conversation'
      && (Number(state.conversations_seen) || 0) >= options.maxConversations);
}

function finishConversation(state, options, now = new Date()) {
  if (boundsReached(state, options)) return completeState(state, 'bounded_cap', now);
  if (!state.current_has_next) return completeState(state, 'edge_exhausted', now);
  const next = state.next_conversation_after;
  if (!next || String(next) === String(state.conversation_after || '')) {
    return releaseState({
      ...state,
      status: 'failed',
      phase: 'failed',
      next_attempt_at: null,
      last_error_code: 'cursor_stalled',
    }, now);
  }
  return releaseState({
    ...state,
    status: 'running',
    phase: 'conversation',
    conversation_after: String(next),
    current_conversation_id: null,
    current_conversation_updated_at: null,
    next_conversation_after: null,
    current_has_next: false,
    participants: [],
    pending_messages: [],
    pending_index: 0,
    attempts: 0,
    last_error_code: null,
  }, now);
}

function usageDelayMs(usage) {
  let maximum = 0;
  let regain = 0;
  function visit(value, key = '') {
    if (Array.isArray(value)) {
      value.forEach((item) => visit(item, key));
      return;
    }
    if (value && typeof value === 'object') {
      Object.entries(value).forEach(([childKey, child]) => visit(child, childKey));
      return;
    }
    const number = Number(value);
    if (!Number.isFinite(number)) return;
    if (key === 'estimated_time_to_regain_access') regain = Math.max(regain, number);
    if (['call_count', 'call_volume', 'total_cputime', 'total_time'].includes(key)) {
      maximum = Math.max(maximum, number);
    }
  }
  visit(asObject(usage));
  if (regain > 0) return Math.min(6 * 60 * 60 * 1000, regain * 60 * 1000);
  return maximum >= 80 ? 15 * 60 * 1000 : 0;
}

function afterSuccessfulCall(state, usage, now = new Date()) {
  if (['complete', 'failed', 'blocked_token', 'blocked_permission'].includes(state.status)) {
    return releaseState(state, now);
  }
  const pause = usageDelayMs(usage);
  return releaseState({
    ...state,
    status: pause > 0 ? 'retry' : state.status,
    attempts: 0,
    next_attempt_at: pause > 0 ? new Date(now.getTime() + pause).toISOString() : null,
    last_error_code: null,
  }, now);
}

async function writeState(client, claim, state) {
  const result = await client.query(
    `UPDATE anvatrix.channel_connections
        SET capabilities=jsonb_set(COALESCE(capabilities,'{}'::jsonb),
              '{history_backfill}',$3::jsonb,TRUE),updated_at=now()
      WHERE id=$1 AND capabilities#>>'{history_backfill,lease_owner}'=$2`,
    [claim.id, claim.owner, JSON.stringify(state)],
  );
  if (!result.rowCount) throw new Error('history backfill lease lost');
}

function people(value) {
  if (Array.isArray(value)) return value;
  if (value && Array.isArray(value.data)) return value.data;
  return [];
}

function attachmentUrl(item) {
  const value = asObject(item);
  const payload = asObject(value.payload);
  const image = asObject(value.image_data);
  const video = asObject(value.video_data);
  return payload.url || value.file_url || image.url || video.url || null;
}

function normalizeAttachments(value) {
  return people(value).slice(0, 30).map((item) => ({
    type: item && item.type ? String(item.type) : 'unknown',
    url: attachmentUrl(item) ? String(attachmentUrl(item)) : null,
    title: item && (item.title || item.name) ? String(item.title || item.name) : null,
  }));
}

function participantFor(participants, identityId) {
  return people(participants).find((item) => item && String(item.id) === String(identityId)) || null;
}

function mapHistoricalMessage({ claim, context, message, participants = [], conversationId }) {
  const raw = asObject(message);
  if (!raw.id) return null;
  const accountId = claim.platform === 'facebook'
    ? String(context.pageId)
    : String(claim.accountId);
  const from = asObject(raw.from);
  const fromId = from.id == null ? null : String(from.id);
  const recipients = people(raw.to).filter((item) => item && item.id != null);
  const participantRows = people(participants).filter((item) => item && item.id != null);
  let direction = null;
  let identityId = null;
  if (fromId && fromId === accountId) {
    direction = 'outbound';
    const recipient = recipients.find((item) => String(item.id) !== accountId)
      || participantRows.find((item) => String(item.id) !== accountId);
    identityId = recipient && String(recipient.id);
  } else if (fromId) {
    direction = 'inbound';
    identityId = fromId;
  } else {
    const other = participantRows.filter((item) => String(item.id) !== accountId);
    if (other.length === 1) identityId = String(other[0].id);
  }
  if (!direction && identityId) return null;
  if (!identityId || identityId === accountId) return null;

  const identity = direction === 'inbound'
    ? from
    : (recipients.find((item) => String(item.id) === identityId)
      || participantFor(participantRows, identityId) || {});
  const media = normalizeAttachments(raw.attachments);
  const replyTo = asObject(raw.reply_to);
  const story = asObject(replyTo.story);
  const body = raw.message == null ? null : String(raw.message);
  let messageType = body ? 'text' : (media.length ? 'media' : 'system');
  if (story.id || story.url) messageType = 'story_reply';
  const occurredAt = iso(raw.created_time);
  if (!occurredAt) return null;
  return {
    platform: claim.platform,
    accountId: String(claim.accountId),
    kind: 'message',
    messageType,
    channelKind: 'dm',
    direction,
    externalEventId: String(raw.id),
    threadKey: `dm:${identityId}`,
    actorId: fromId,
    recipientId: direction === 'inbound' ? accountId : identityId,
    identityId,
    actorName: identity.name ? String(identity.name) : null,
    actorUsername: identity.username ? String(identity.username) : null,
    body,
    parentExternalId: replyTo.mid ? String(replyTo.mid) : null,
    media,
    occurredAt,
    messagingSurface: true,
    historyBackfill: true,
    createLead: false,
    incrementUnread: false,
    skipProfileEnrichment: true,
    context: {
      conversation_id: String(conversationId),
      history_backfill: true,
      story_id: story.id ? String(story.id) : null,
    },
    raw: {
      ...raw,
      ingested_via: 'history_backfill',
      conversation_id: String(conversationId),
    },
  };
}

function advancePending(state, options, { inserted = false, skipped = false } = {}, now = new Date()) {
  const index = (Number(state.pending_index) || 0) + 1;
  const next = {
    ...state,
    pending_index: index,
    messages_seen: (Number(state.messages_seen) || 0) + 1,
    messages_enqueued: (Number(state.messages_enqueued) || 0) + (inserted ? 1 : 0),
    messages_skipped: (Number(state.messages_skipped) || 0) + (skipped ? 1 : 0),
    status: 'running',
    attempts: 0,
    last_error_code: null,
  };
  if (index >= asArray(state.pending_messages).length) return finishConversation(next, options, now);
  return releaseState(next, now);
}

async function insertEvent(client, claim, event) {
  if (!event) return 0;
  const result = await client.query(
    `INSERT INTO anvatrix.social_inbound_events
       (tenant_id,connection_id,platform,event_kind,external_event_id,
        account_external_id,actor_external_id,recipient_external_id,
        external_thread_key,occurred_at,payload)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11::jsonb)
     ON CONFLICT (tenant_id,platform,external_event_id) DO NOTHING`,
    [claim.tenantId, claim.id, event.platform, event.kind, event.externalEventId,
      event.accountId, event.actorId || null, event.recipientId || null,
      event.threadKey, event.occurredAt, JSON.stringify(event)],
  );
  return result.rowCount;
}

async function persistDetail(client, claim, state, event, usage, options, now) {
  await client.query('BEGIN');
  try {
    const inserted = await insertEvent(client, claim, event);
    let next = advancePending(state, options, {
      inserted: inserted > 0,
      skipped: !event,
    }, now);
    next = afterSuccessfulCall(next, usage, now);
    await writeState(client, claim, next);
    await client.query('COMMIT');
    return next;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  }
}

function sanitizedParticipants(values) {
  return people(values).slice(0, 10).map((item) => ({
    id: item && item.id != null ? String(item.id) : null,
    name: item && item.name ? String(item.name) : null,
    username: item && item.username ? String(item.username) : null,
  })).filter((item) => item.id);
}

function sanitizedMessageStubs(values, limit) {
  return asArray(values).slice(0, limit).map((item) => ({
    id: item && item.id != null ? String(item.id) : null,
    created_time: iso(item && item.created_time),
    is_unsupported: !!(item && item.is_unsupported),
  })).filter((item) => item.id).sort((a, b) => (
    Date.parse(a.created_time || 0) - Date.parse(b.created_time || 0)
  ));
}

async function persistState(client, claim, state) {
  await client.query('BEGIN');
  try {
    await writeState(client, claim, state);
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  }
}

async function runStep(client, claim, context, dependencies, now = new Date()) {
  const options = cfg();
  const state = claim.state;
  if (stepBoundsReached(state, options)) {
    await persistState(client, claim, completeState(state, 'bounded_cap', now));
    return 'handled';
  }

  if (state.phase === 'conversation') {
    const result = await dependencies.fetchConversationPage({
      pageId: context.pageId,
      platform: claim.platform,
      pageToken: context.pageToken,
      after: state.conversation_after || null,
      limit: 1,
      authVariant: context.authVariant,
    });
    const requests = (Number(state.requests) || 0) + 1;
    const conversation = asArray(result.conversations)[0];
    if (!conversation || !conversation.id) {
      await persistState(
        client, claim, afterSuccessfulCall(completeState({ ...state, requests }, 'edge_exhausted', now), result.usage, now),
      );
      return 'handled';
    }
    if (result.hasNext && (!result.after
        || String(result.after) === String(state.conversation_after || ''))) {
      await persistState(client, claim, releaseState({
        ...state,
        requests,
        status: 'failed',
        phase: 'failed',
        next_attempt_at: null,
        last_error_code: 'cursor_stalled',
      }, now));
      return 'error';
    }
    let next = {
      ...state,
      requests,
      conversations_seen: (Number(state.conversations_seen) || 0) + 1,
      current_conversation_id: String(conversation.id),
      current_conversation_updated_at: iso(conversation.updated_time),
      next_conversation_after: result.after || null,
      current_has_next: result.hasNext === true,
      phase: 'message_index',
      status: 'running',
    };
    const updatedAt = Date.parse(next.current_conversation_updated_at || '');
    const cutoff = Date.parse(state.cutoff_at || '');
    if (Number.isFinite(updatedAt) && Number.isFinite(cutoff) && updatedAt < cutoff) {
      next = afterSuccessfulCall(completeState(next, 'cutoff_reached', now), result.usage, now);
    } else {
      next = afterSuccessfulCall(next, result.usage, now);
    }
    await persistState(client, claim, next);
    return 'handled';
  }

  if (state.phase === 'message_index') {
    const result = await dependencies.fetchConversationMessages({
      conversationId: state.current_conversation_id,
      pageToken: context.pageToken,
      limit: options.maxMessagesPerConversation,
      authVariant: context.authVariant,
    });
    const stubs = sanitizedMessageStubs(result.messages, options.maxMessagesPerConversation);
    let next = {
      ...state,
      requests: (Number(state.requests) || 0) + 1,
      participants: sanitizedParticipants(result.participants),
      pending_messages: stubs,
      pending_index: 0,
      phase: 'message_detail',
      status: 'running',
    };
    next = stubs.length
      ? afterSuccessfulCall(next, result.usage, now)
      : afterSuccessfulCall(finishConversation(next, options, now), result.usage, now);
    await persistState(client, claim, next);
    return 'handled';
  }

  if (state.phase === 'message_detail') {
    const pending = asArray(state.pending_messages)[Number(state.pending_index) || 0];
    if (!pending) {
      await persistState(client, claim, finishConversation(state, options, now));
      return 'handled';
    }
    const created = Date.parse(pending.created_time || '');
    const cutoff = Date.parse(state.cutoff_at || '');
    if (pending.is_unsupported || (Number.isFinite(created) && Number.isFinite(cutoff) && created < cutoff)) {
      await persistState(client, claim, advancePending(state, options, { skipped: true }, now));
      return 'handled';
    }
    const result = await dependencies.fetchMessageDetails({
      messageId: pending.id,
      pageToken: context.pageToken,
      authVariant: context.authVariant,
    });
    const message = { ...asObject(result.message) };
    if (!message.id) message.id = pending.id;
    if (!message.created_time) message.created_time = pending.created_time;
    const event = mapHistoricalMessage({
      claim,
      context,
      message,
      participants: state.participants,
      conversationId: state.current_conversation_id,
    });
    await persistDetail(
      client,
      claim,
      { ...state, requests: (Number(state.requests) || 0) + 1 },
      event,
      result.usage,
      options,
      now,
    );
    return 'handled';
  }

  await persistState(client, claim, releaseState({
    ...state,
    status: 'failed',
    phase: 'failed',
    next_attempt_at: null,
    last_error_code: 'provider_permanent',
  }, now));
  return 'error';
}

function retryDelayMs(attempt, error) {
  const exponential = Math.min(6 * 60 * 60 * 1000, 60 * 1000 * (2 ** Math.max(0, attempt - 1)));
  const jitter = Math.floor(exponential * 0.2 * Math.random());
  return Math.max(Number(error && error.retryAfterMs) || 0, exponential + jitter);
}

function isTokenError(error) {
  return error && (error.code === 190 || error.status === 401);
}

function isPermissionError(error) {
  return error && (error.code === 10 || error.code === 200);
}

function isTransientError(error) {
  return error && (error.isTransient === true || error.outcomeUnknown === true
    || error.status === 408 || error.status === 429 || error.status >= 500
    || [1, 2, 4, 17, 32, 613].includes(error.code));
}

function isPermanentDetailError(error, state) {
  return state.phase === 'message_detail'
    && error && (error.status === 404 || error.code === 100);
}

async function handleFailure(client, claim, error, now = new Date(), {
  connection = null,
  markStatusByAccount = channelConnections.markStatusByAccount,
} = {}) {
  const options = cfg();
  const state = claim.state;
  if (isPermanentDetailError(error, state)) {
    await persistState(client, claim, advancePending(state, options, { skipped: true }, now));
    return 'handled';
  }
  if (isTokenError(error)) {
    const blocked = releaseState({
      ...state,
      status: 'blocked_token',
      next_attempt_at: null,
      last_error_code: 'token_expired',
    }, now);
    const marked = await markStatusByAccount(
      claim.platform,
      claim.accountId,
      'token_expired',
      'history_backfill_token_expired',
      {
        tenantId: claim.tenantId,
        connectionId: claim.id,
        tokenGeneration: connection && connection.tokenGeneration,
        // The history lease and token status move together under the exact
        // token-generation row lock. A rollback cannot leave one parked while
        // the other remains active.
        afterUpdate: async (lockedClient) => writeState(lockedClient, claim, blocked),
      },
      client,
    );
    if (!marked || marked.ok !== true) {
      // The provider failure belongs to an old token generation. Keep the
      // current connection active and retry with its fresh token rather than
      // parking a healthy reconnect behind a stale code-190 response.
      await persistState(client, claim, releaseState({
        ...state,
        status: 'retry',
        attempts: 0,
        next_attempt_at: new Date(now.getTime() + 60 * 1000).toISOString(),
        last_error_code: 'provider_transient',
      }, now));
    }
    return 'error';
  }
  if (isPermissionError(error)) {
    const next = releaseState({
      ...state,
      status: 'blocked_permission',
      next_attempt_at: null,
      last_error_code: 'permission_missing',
    }, now);
    await client.query('BEGIN');
    try {
      await client.query(
        `UPDATE anvatrix.channel_connections
            SET last_error='history_backfill_permission_missing',updated_at=now()
          WHERE id=$1 AND status='active'`,
        [claim.id],
      );
      await writeState(client, claim, next);
      await client.query('COMMIT');
    } catch (writeError) {
      await client.query('ROLLBACK').catch(() => {});
      throw writeError;
    }
    return 'error';
  }
  if (isTransientError(error)) {
    const attempts = (Number(state.attempts) || 0) + 1;
    const exhausted = attempts >= options.maxAttempts;
    const next = releaseState({
      ...state,
      attempts,
      status: exhausted ? 'failed' : 'retry',
      next_attempt_at: exhausted
        ? null
        : new Date(now.getTime() + retryDelayMs(attempts, error)).toISOString(),
      last_error_code: exhausted ? 'retry_exhausted' : 'provider_transient',
    }, now);
    await persistState(client, claim, next);
    return 'error';
  }
  await persistState(client, claim, releaseState({
    ...state,
    status: 'failed',
    next_attempt_at: null,
    last_error_code: 'provider_permanent',
  }, now));
  return 'error';
}

async function processOne({
  tenantId = null,
  queryPool = adminPool,
  sessionPool = metaSessionPool,
  now = () => new Date(),
  dependencies = {},
} = {}) {
  const at = now();
  await repairMissingSchedule({ tenantId, queryable: queryPool, now: at });
  const claim = await claimOne({ tenantId, queryable: queryPool, now: at });
  if (!claim) return 'empty';
  const accountKeys = [metaAdvisoryLocks.accountKey(claim.platform, claim.accountId)];
  const client = await sessionPool.connect();
  let releaseError = null;
  try {
    return await metaAdvisoryLocks.withSessionLocks(client, accountKeys, async () => {
      let context = null;
      try {
        context = await loadActiveContext(client, claim);
        if (!context) {
          await persistState(client, claim, releaseState({
            ...claim.state,
            status: 'failed',
            next_attempt_at: null,
            last_error_code: 'connection_inactive',
          }, at));
          return 'error';
        }
        if (!connectionReady(context, claim)) {
          const permission = new metaGraph.GraphError('history permission missing', { code: 10 });
          return handleFailure(client, claim, permission, at);
        }
        return await runStep(client, claim, context, {
          fetchConversationPage: dependencies.fetchConversationPage || metaGraph.fetchConversationPage,
          fetchConversationMessages: dependencies.fetchConversationMessages || metaGraph.fetchConversationMessages,
          fetchMessageDetails: dependencies.fetchMessageDetails || metaGraph.fetchMessageDetails,
        }, at);
      } catch (error) {
        logger.warn(
          { err: error.message, tenantId: claim.tenantId, platform: claim.platform },
          '[meta-history] step deferred',
        );
        return handleFailure(client, claim, error, at, { connection: context });
      }
    });
  } catch (error) {
    releaseError = error;
    throw error;
  } finally {
    client.release(releaseError || undefined);
  }
}

module.exports = {
  HISTORY_KEY,
  HARD_MAX_CONVERSATIONS,
  HARD_MAX_MESSAGES_PER_CONVERSATION,
  HARD_MAX_MESSAGES,
  initialState,
  stateForSchedule,
  historyStateMatchesConnection,
  scheduleConnection,
  repairMissingSchedule,
  publicStatus,
  claimOne,
  connectionReady,
  loadActiveContext,
  normalizeAttachments,
  mapHistoricalMessage,
  usageDelayMs,
  processOne,
  runStep,
  handleFailure,
};
