'use strict';

// Durable Facebook/Instagram event materializer. The public Meta webhook only
// HMAC-verifies, resolves the owning tenant, and inserts normalized envelopes;
// this worker builds tenant-scoped identities, threads, and messages off-path.
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const realtime = require('../services/realtime');
const socialOutbound = require('../services/socialOutbound');
const socialIdentity = require('../services/socialIdentity');
const metaHistoryBackfill = require('../services/metaHistoryBackfill');
const channelConnections = require('../services/channelConnections');
const metaGraph = require('../services/metaGraph');
const leadRouter = require('../services/leadRouter');

let timer = null;
let running = false;
let active = null;
let readyMemo = false;

function cfg() {
  return config.socialInbox || {};
}

// Ordering-grace budget for edit/delete mutations whose target message has not
// materialized yet. It deliberately equals the dead-letter budget: the mutation
// retries through the exact same backoff window as before (webhook ordering,
// late Meta redeliveries), and only where the old behavior would have
// dead-lettered it does the target count as permanently gone (compliance
// purge, unsent pre-connect history) and the mutation close as a no-op skip.
// Tracking maxAttempts keeps the skip ahead of dead-lettering for any
// SOCIAL_INBOX_MAX_ATTEMPTS override.
function mutationTargetGraceAttempts() {
  return Math.max(2, Number(cfg().maxAttempts) || 5);
}

async function hydrateInstagramCommentActor(event, {
  resolveConnection = channelConnections.resolveByAccount,
  fetchCommentActor = metaGraph.fetchInstagramCommentActor,
} = {}) {
  const payload = event && event.payload && typeof event.payload === 'object'
    ? event.payload
    : {};
  const context = payload.context && typeof payload.context === 'object'
    ? payload.context
    : {};
  const provisional = context.actor_identity_provisional === true;
  const commentId = context.actor_hydration_id;
  if (!event || event.platform !== 'instagram' || !provisional || !commentId
      || !['comment', 'mention'].includes(event.event_kind)) {
    return event;
  }

  try {
    const connection = await resolveConnection('instagram', event.account_external_id);
    if (!connection || connection.tenantId !== event.tenant_id
        || connection.connectionId !== event.connection_id
        || connection.externalAccountId !== event.account_external_id
        || connection.status !== 'active' || !connection.pageToken) {
      return event;
    }
    const hydrated = await fetchCommentActor(
      String(commentId),
      connection.pageToken,
      { authVariant: connection.authVariant },
    );
    if (!hydrated || !hydrated.actorId) return event;
    const actorId = String(hydrated.actorId);
    const channelKind = payload.channelKind === 'mention' ? 'mention' : 'comment';
    const root = context.thread_root || String(commentId);
    return {
      ...event,
      actor_external_id: actorId,
      external_thread_key: `${channelKind}:${root}:${actorId}`,
      payload: {
        ...payload,
        actorId,
        identityId: actorId,
        actorName: hydrated.displayName || hydrated.username || payload.actorName || null,
        actorUsername: hydrated.username || payload.actorUsername || null,
        direction: actorId === event.account_external_id ? 'outbound' : 'inbound',
        context: {
          ...context,
          actor_identity_provisional: false,
          actor_hydration_id: null,
          actor_hydrated_from_comment: true,
        },
      },
    };
  } catch (error) {
    // The event is already durable. Retain its immutable event-scoped identity
    // so the comment remains readable/replyable even during a Graph outage.
    logger.warn(
      { err: error.message, eventId: event.id, tenantId: event.tenant_id },
      '[social-inbox] Instagram comment actor hydration unavailable; using provisional identity',
    );
    return event;
  }
}

async function tableReady() {
  if (readyMemo) return true;
  const { rows } = await adminPool.query(
    `SELECT to_regclass('anvatrix.social_inbound_events') AS inbound_events,
            to_regclass('anvatrix.social_identities') AS identities,
            to_regclass('anvatrix.social_threads') AS threads,
            to_regclass('anvatrix.social_messages') AS messages,
            to_regclass('anvatrix.social_outbound_operations') AS outbound_operations`,
  );
  const tablesReady = rows.length
    && rows[0].inbound_events
    && rows[0].identities
    && rows[0].threads
    && rows[0].messages
    && rows[0].outbound_operations;
  if (!tablesReady) return false;

  // A partially-applied migration is not usable: the webhook might enqueue an
  // event while the sweeper or inbox route then crashes on a later column.
  const requiredColumns = [
    'social_inbound_events.id',
    'social_inbound_events.tenant_id',
    'social_inbound_events.connection_id',
    'social_inbound_events.platform',
    'social_inbound_events.event_kind',
    'social_inbound_events.external_event_id',
    'social_inbound_events.account_external_id',
    'social_inbound_events.actor_external_id',
    'social_inbound_events.recipient_external_id',
    'social_inbound_events.external_thread_key',
    'social_inbound_events.occurred_at',
    'social_inbound_events.payload',
    'social_inbound_events.status',
    'social_inbound_events.attempts',
    'social_inbound_events.available_at',
    'social_inbound_events.processing_started_at',
    'social_inbound_events.processed_at',
    'social_inbound_events.last_error',
    'social_inbound_events.created_at',
    'social_inbound_events.updated_at',
    'social_identities.id',
    'social_identities.tenant_id',
    'social_identities.platform',
    'social_identities.external_user_id',
    'social_identities.display_name',
    'social_identities.username',
    'social_identities.avatar_url',
    'social_identities.customer_id',
    'social_identities.metadata',
    'social_identities.first_seen_at',
    'social_identities.last_seen_at',
    'social_identities.created_at',
    'social_identities.updated_at',
    'social_threads.id',
    'social_threads.tenant_id',
    'social_threads.platform',
    'social_threads.connection_id',
    'social_threads.identity_id',
    'social_threads.customer_id',
    'social_threads.external_thread_key',
    'social_threads.channel_kind',
    'social_threads.subject',
    'social_threads.context',
    'social_threads.status',
    'social_threads.unread_count',
    'social_threads.last_message_preview',
    'social_threads.last_message_at',
    'social_threads.created_at',
    'social_threads.updated_at',
    'social_messages.id',
    'social_messages.tenant_id',
    'social_messages.connection_id',
    'social_messages.thread_id',
    'social_messages.platform',
    'social_messages.external_message_id',
    'social_messages.direction',
    'social_messages.message_type',
    'social_messages.body',
    'social_messages.sender_external_id',
    'social_messages.recipient_external_id',
    'social_messages.parent_external_id',
    'social_messages.media',
    'social_messages.delivery_status',
    'social_messages.raw_payload',
    'social_messages.sent_by_user_id',
    'social_messages.occurred_at',
    'social_messages.created_at',
    'social_messages.updated_at',
    'social_outbound_operations.id',
    'social_outbound_operations.tenant_id',
    'social_outbound_operations.thread_id',
    'social_outbound_operations.idempotency_key',
    'social_outbound_operations.request_hash',
    'social_outbound_operations.action_kind',
    'social_outbound_operations.status',
    'social_outbound_operations.request_payload',
    'social_outbound_operations.provider_response',
    'social_outbound_operations.external_message_id',
    'social_outbound_operations.response_code',
    'social_outbound_operations.response_body',
    'social_outbound_operations.sent_by_user_id',
    'social_outbound_operations.attempts',
    'social_outbound_operations.sending_started_at',
    'social_outbound_operations.completed_at',
    'social_outbound_operations.materialized_at',
    'social_outbound_operations.materialize_attempts',
    'social_outbound_operations.materialize_after',
    'social_outbound_operations.materialize_last_error',
    'social_outbound_operations.materialize_dead_at',
    'social_outbound_operations.last_error',
    'social_outbound_operations.created_at',
    'social_outbound_operations.updated_at',
  ];
  const columnResult = await adminPool.query(
    `SELECT count(*)::int AS matched
       FROM information_schema.columns
      WHERE table_schema='anvatrix'
        AND (table_name || '.' || column_name)=ANY($1::text[])`,
    [requiredColumns],
  );
  if (columnResult.rows[0].matched !== requiredColumns.length) return false;
  const invariantResult = await adminPool.query(
    `SELECT
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_inbound_events'::regclass AND contype='u'
                  AND pg_get_constraintdef(oid) LIKE 'UNIQUE%tenant_id%platform%external_event_id%')
         AS inbound_unique,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_identities'::regclass AND contype='u'
                  AND pg_get_constraintdef(oid) LIKE 'UNIQUE%tenant_id%platform%external_user_id%')
         AS identity_unique,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_threads'::regclass AND contype='u'
                  AND pg_get_constraintdef(oid) LIKE 'UNIQUE%tenant_id%platform%external_thread_key%')
         AS thread_unique,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_messages'::regclass AND contype='u'
                  AND pg_get_constraintdef(oid) LIKE 'UNIQUE%tenant_id%platform%external_message_id%')
          AS message_unique,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_outbound_operations'::regclass AND contype='u'
                  AND pg_get_constraintdef(oid) LIKE 'UNIQUE%tenant_id%idempotency_key%')
          AS outbound_unique,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_inbound_events'::regclass
                  AND conname='social_inbound_events_connection_id_fkey' AND confdeltype='n')
         AS inbound_preserved,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_threads'::regclass
                  AND conname='social_threads_connection_id_fkey' AND confdeltype='n')
         AS thread_preserved,
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid='anvatrix.social_messages'::regclass
                  AND conname='social_messages_connection_id_fkey' AND confdeltype='n')
         AS message_preserved,
       to_regclass('anvatrix.ix_social_inbound_pending') IS NOT NULL AS inbound_index,
       to_regclass('anvatrix.ix_social_threads_inbox') IS NOT NULL AS thread_index,
       to_regclass('anvatrix.ix_social_messages_thread_time') IS NOT NULL AS message_index,
       to_regclass('anvatrix.ix_social_messages_connection') IS NOT NULL AS message_connection_index,
       to_regclass('anvatrix.ix_social_outbound_reconcile') IS NOT NULL AS outbound_index`,
  );
  readyMemo = Object.values(invariantResult.rows[0]).every(Boolean);
  return readyMemo;
}

// `force` (tests only — tenantId required): claim a tenant's events even before available_at.
// Hand an unowned conversation to somebody. Never overwrites an existing assignee, never throws
// into the ingest path (a chat that fails to route must still arrive).
async function assignThreadIfUnowned(client, { tenantId, threadId, customerId }) {
  if (!(await chatAssignmentReady(client))) return null;
  const { rows: current } = await client.query(
    'SELECT assigned_user_id FROM anvatrix.social_threads WHERE tenant_id = $1 AND id = $2',
    [tenantId, threadId],
  );
  if (!current.length || current[0].assigned_user_id) return null;

  let userId = null;
  let branchId = null;
  if (customerId) {
    const { rows } = await client.query(
      `SELECT c.assigned_agent_id, c.branch_id
         FROM anvatrix.customers c
         LEFT JOIN anvatrix.users u
           ON u.id = c.assigned_agent_id AND u.tenant_id = c.tenant_id
          AND u.is_active AND u.is_crm_user
        WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL`,
      [tenantId, customerId],
    );
    if (rows.length) {
      branchId = rows[0].branch_id || null;
      userId = rows[0].assigned_agent_id || null; // the customer's own agent, if they still work here
    }
  }
  if (!userId) {
    if (!branchId) branchId = await leadRouter.resolveBranch(client, tenantId, null);
    userId = await leadRouter.pickFairShareAgent(client, tenantId, branchId);
  }
  if (!userId) return null;

  const { rows: done } = await client.query(
    `UPDATE anvatrix.social_threads
        SET assigned_user_id = $3, assigned_at = now(), updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND assigned_user_id IS NULL
      RETURNING id`,
    [tenantId, threadId, userId],
  );
  return done.length ? userId : null;
}

// Guarded: the column arrives with migrate-chat-assignment.sql, and ingest must keep working on a
// server that has not run it yet. Positive-only cache.
let _chatAssignReady = false;
async function chatAssignmentReady(client) {
  if (_chatAssignReady) return true;
  const { rows } = await client.query(
    `SELECT COUNT(*)::int AS n FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'social_threads'
        AND column_name = 'assigned_user_id'`,
  );
  _chatAssignReady = Number(rows[0].n) === 1;
  return _chatAssignReady;
}

async function claimOne(tenantId = null, { force = false } = {}) {
  if (!(await tableReady())) return null;
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const params = [];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND tenant_id = $${params.length}`;
    }
    const { rows } = await client.query(
      `SELECT id, tenant_id, connection_id, platform, event_kind, external_event_id,
              account_external_id, actor_external_id, recipient_external_id,
              external_thread_key, occurred_at, payload, attempts
         FROM anvatrix.social_inbound_events
        WHERE ${force && tenantId && config.isTest ? 'TRUE' : 'available_at <= now()'}
          AND (status = 'pending'
               OR (status = 'processing' AND processing_started_at < now() - interval '10 minutes'))
          ${tenantClause}
        ORDER BY available_at, created_at
        LIMIT 1 FOR UPDATE SKIP LOCKED`,
      params,
    );
    if (!rows.length) {
      await client.query('ROLLBACK');
      return null;
    }
    const event = rows[0];
    await client.query(
      `UPDATE anvatrix.social_inbound_events
          SET status='processing', attempts=attempts+1, processing_started_at=now(), updated_at=now()
        WHERE id=$1`,
      [event.id],
    );
    await client.query('COMMIT');
    event.attempts += 1;
    return event;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function markFailure(event, error) {
  const maxAttempts = cfg().maxAttempts || 5;
  const dead = event.attempts >= maxAttempts;
  const backoffMs = dead ? 0 : Math.min(15 * 60 * 1000, 30000 * (2 ** Math.max(0, event.attempts - 1)));
  await adminPool.query(
    `UPDATE anvatrix.social_inbound_events
        SET status=$2, last_error=$3,
            available_at=now()+($4::int * interval '1 millisecond'), updated_at=now()
      WHERE id=$1`,
    [event.id, dead ? 'dead' : 'pending', String(error.message || error).slice(0, 1000), backoffMs],
  );
}

class ReceiptTargetPendingError extends Error {
  constructor(message = 'social receipt target not materialized') {
    super(message);
    this.name = 'ReceiptTargetPendingError';
    this.code = 'social_receipt_target_pending';
  }
}

function receiptDeferBackoffMs(attempts) {
  const used = Math.max(1, Math.floor(Number(attempts) || 1));
  const exponent = Math.min(8, used - 1);
  return Math.min(15 * 60 * 1000, 5000 * (2 ** exponent));
}

// A delivery/read webhook can beat the provider-success -> local-message repair
// path. Once the ledger proves that a local target is still plausibly in flight,
// keep the durable event pending without consuming the normal dead-letter budget;
// backoff reaches 15 minutes so a slow repair cannot hot-loop or starve later work.
async function deferReceipt(event, error, queryable = adminPool) {
  const backoffMs = receiptDeferBackoffMs(event.attempts);
  await queryable.query(
    `UPDATE anvatrix.social_inbound_events
        SET status='pending',available_at=now()+($2::int * interval '1 millisecond'),
            processing_started_at=NULL,last_error=$3,updated_at=now()
      WHERE id=$1 AND status='processing'`,
    [event.id, backoffMs, String(error.message || error).slice(0, 1000)],
  );
  return backoffMs;
}

async function hasPendingReceiptTarget(client, event, externalIds = []) {
  if (!event.external_thread_key) return false;
  const ids = [...new Set((externalIds || []).map(String).filter(Boolean))];
  const { rows } = await client.query(
    `SELECT EXISTS (
       SELECT 1
         FROM anvatrix.social_outbound_operations o
         JOIN anvatrix.social_threads t
           ON t.tenant_id=o.tenant_id AND t.id=o.thread_id
        WHERE o.tenant_id=$1
          AND t.platform=$2 AND t.external_thread_key=$3
          AND o.action_kind='reply'
          AND o.status IN ('sending','uncertain','sent')
          AND o.materialized_at IS NULL
          AND o.materialize_dead_at IS NULL
          AND o.request_payload->>'platform'=$2
          AND (cardinality($4::text[])=0
               OR o.external_message_id IS NULL
               OR o.external_message_id=ANY($4::text[]))
     ) AS pending_target`,
    [event.tenant_id, event.platform, event.external_thread_key, ids],
  );
  return rows[0] && rows[0].pending_target === true;
}

async function applyReceipt(client, event, payload) {
  const raw = payload.raw || {};
  const mids = event.event_kind === 'delivery'
    ? (Array.isArray(raw.delivery && raw.delivery.mids)
      ? [...new Set(raw.delivery.mids.map(String).filter(Boolean))]
      : [])
    : raw.read && raw.read.mid ? [String(raw.read.mid)] : [];
  if (mids.length) {
    const updated = await client.query(
      `UPDATE anvatrix.social_messages
          SET delivery_status=CASE
                WHEN $3='delivered' AND delivery_status='read' THEN delivery_status
                ELSE $3
              END,
              updated_at=now()
        WHERE tenant_id=$1 AND platform=$2 AND direction='outbound'
          AND external_message_id=ANY($4::text[])
        RETURNING external_message_id`,
      [event.tenant_id, event.platform, event.event_kind === 'read' ? 'read' : 'delivered', mids],
    );
    const matchedIds = new Set((updated.rows || []).map((row) => String(row.external_message_id)));
    const missingIds = mids.filter((mid) => !matchedIds.has(mid));
    if (missingIds.length && await hasPendingReceiptTarget(client, event, missingIds)) {
      throw new ReceiptTargetPendingError(
        `social ${event.event_kind} target not materialized (${matchedIds.size}/${mids.length})`,
      );
    }
    return { matched: matchedIds.size, untracked: missingIds.length > 0 };
  } else if (event.event_kind === 'read' && raw.read && raw.read.watermark) {
    const watermark = Number(raw.read.watermark);
    if (Number.isFinite(watermark) && watermark > 0) {
      const updated = await client.query(
        `UPDATE anvatrix.social_messages m
            SET delivery_status='read',updated_at=now()
           FROM anvatrix.social_threads t
          WHERE m.tenant_id=$1 AND m.platform=$2 AND m.direction='outbound'
            AND m.thread_id=t.id AND t.tenant_id=m.tenant_id
            AND t.external_thread_key=$3
            AND m.occurred_at<=to_timestamp($4::double precision/1000.0)`,
        [event.tenant_id, event.platform, event.external_thread_key, watermark],
      );
      if (!updated.rowCount
          && await hasPendingReceiptTarget(client, event)) {
        throw new ReceiptTargetPendingError('social read watermark target not materialized');
      }
      return { matched: Number(updated.rowCount) || 0, untracked: !updated.rowCount };
    }
  }
  return { matched: 0, untracked: true };
}

// Comment/mention echoes identify the Page/IG account as the actor. Materializing
// them through the normal identity path would create a phantom Page/self thread.
// Correlate a unique in-flight reply to its frozen target/body, let the outbound
// reconciler write it into the real customer thread, and otherwise consume the
// redundant echo without creating any identity/thread.
async function consumeOutboundFacebookLikeEcho(client, event, payload) {
  const isLikeEcho = event.platform === 'facebook'
    && payload.direction === 'outbound'
    && payload.messageType === 'reaction'
    && payload.parentExternalId;
  if (!isLikeEcho) return false;

  const candidates = await client.query(
    `SELECT id,status
       FROM anvatrix.social_outbound_operations o
      WHERE o.tenant_id=$1 AND o.action_kind='like'
        AND o.status IN ('sending','uncertain','sent')
        AND o.request_payload->>'platform'='facebook'
        AND o.request_payload->>'sender_external_id'=$2
        AND o.request_payload->>'target_external_id'=$3
        AND o.sending_started_at BETWEEN $4::timestamptz-interval '15 minutes'
                                     AND $4::timestamptz+interval '2 minutes'
      ORDER BY o.sending_started_at DESC
      LIMIT 2 FOR UPDATE`,
    [event.tenant_id, event.account_external_id, String(payload.parentExternalId),
      event.occurred_at],
  );

  if (candidates.rows.length === 1) {
    await client.query(
      `UPDATE anvatrix.social_outbound_operations
          SET status='sent',
              provider_response=COALESCE(provider_response,'{}'::jsonb)
                || jsonb_build_object('webhook_echo',$2::jsonb),
              response_code=200,
              response_body='{"reacted":true,"reaction":"like"}'::jsonb,
              completed_at=COALESCE(completed_at,$3::timestamptz,now()),
              materialized_at=COALESCE(materialized_at,now()),
              last_error=NULL,updated_at=now()
        WHERE id=$1 AND status IN ('sending','uncertain','sent')`,
      [candidates.rows[0].id, JSON.stringify(payload.raw || {}), event.occurred_at],
    );
  } else if (candidates.rows.length > 1) {
    logger.warn(
      { eventId: event.id, tenantId: event.tenant_id, targetId: payload.parentExternalId },
      '[social-inbox] ambiguous outbound Facebook like echo consumed without guessing an operation',
    );
  }

  // Even an unmatched Page-authored reaction must not flow through the actor
  // identity path: the actor is the Page itself, which creates a phantom self
  // conversation. Native/unmatched Page likes are therefore safely consumed.
  await client.query(
    `UPDATE anvatrix.social_inbound_events
        SET status='processed',processed_at=now(),last_error=NULL,updated_at=now()
      WHERE id=$1`,
    [event.id],
  );
  return true;
}

async function consumeOutboundOperationEcho(client, event, payload) {
  if (await consumeOutboundFacebookLikeEcho(client, event, payload)) return true;
  const commentEcho = payload.direction === 'outbound'
    && ['comment', 'mention'].includes(payload.messageType);
  const messageEcho = payload.direction === 'outbound' && payload.messagingSurface === true
    && ['text', 'media', 'story_reply'].includes(payload.messageType);
  if (!commentEcho && !messageEcho) return false;
  const expectedMessageType = commentEcho ? 'comment' : 'text';
  const expectedRecipient = messageEcho
    ? (payload.identityId || event.recipient_external_id || null)
    : null;
  if (messageEcho && !expectedRecipient) return false;

  const candidates = await client.query(
    `SELECT id,external_message_id,materialized_at
       FROM anvatrix.social_outbound_operations o
      WHERE o.tenant_id=$1 AND o.action_kind='reply'
        AND o.status IN ('sending','uncertain','sent')
        AND o.request_payload->>'platform'=$2
        AND o.request_payload->>'sender_external_id'=$3
        AND o.request_payload->>'message_type'=$8
        AND ($8='comment' OR o.request_payload->>'recipient_external_id'=$9)
        AND (o.external_message_id=$4 OR (
          o.external_message_id IS NULL
          AND ($8<>'comment' OR
               (o.request_payload->>'parent_external_id') IS NOT DISTINCT FROM $5::text)
          AND (o.request_payload->>'body') IS NOT DISTINCT FROM $6::text
          AND o.sending_started_at BETWEEN $7::timestamptz-interval '15 minutes'
                                       AND $7::timestamptz+interval '2 minutes'
        ))
      ORDER BY (o.external_message_id=$4) DESC,o.sending_started_at DESC
      LIMIT 2 FOR UPDATE`,
    [event.tenant_id, event.platform, event.account_external_id, event.external_event_id,
      payload.parentExternalId || null, payload.body || null, event.occurred_at,
      expectedMessageType, expectedRecipient],
  );

  if (candidates.rows.length === 1) {
    const operation = candidates.rows[0];
    await client.query(
      `UPDATE anvatrix.social_outbound_operations
          SET status='sent',external_message_id=COALESCE(external_message_id,$2),
              provider_response=COALESCE(provider_response,$3::jsonb),response_code=201,
              response_body=CASE WHEN materialized_at IS NULL
                THEN jsonb_build_object('id',$2,'sent',TRUE,'sync_pending',TRUE)
                ELSE jsonb_build_object('id',$2,'sent',TRUE) END,
              completed_at=COALESCE(completed_at,$4::timestamptz,now()),
              materialize_attempts=CASE WHEN materialize_dead_at IS NOT NULL
                                        THEN 0 ELSE materialize_attempts END,
              materialize_after=now(),materialize_dead_at=NULL,materialize_last_error=NULL,
              last_error=NULL,updated_at=now()
        WHERE id=$1 AND status IN ('sending','uncertain','sent')`,
      [operation.id, event.external_event_id, JSON.stringify(payload.raw || {}), event.occurred_at],
    );
  } else if (candidates.rows.length > 1) {
    logger.warn(
      { eventId: event.id, tenantId: event.tenant_id },
      '[social-inbox] ambiguous outbound echo consumed without guessing a thread',
    );
  }

  // A Page-authored comment cannot be safely represented through the normal
  // actor-identity path (it would create a Page/self thread). A uniquely matched
  // messaging echo is also redundant; an unmatched native messaging echo remains
  // eligible for normal materialization.
  if (candidates.rows.length === 0 && !commentEcho) return false;

  await client.query(
    `UPDATE anvatrix.social_inbound_events
        SET status='processed',processed_at=now(),last_error=NULL,updated_at=now()
      WHERE id=$1`,
    [event.id],
  );
  return true;
}

async function applyMessageMutation(client, event, payload) {
  const mutation = payload.messageMutation;
  if (!['edit', 'delete'].includes(mutation)) return null;
  const targetId = payload.mutationTargetId || payload.parentExternalId;
  if (!targetId) throw new Error('social message mutation has no target');

  const existing = await client.query(
    `SELECT id,thread_id,occurred_at,raw_payload
       FROM anvatrix.social_messages
      WHERE tenant_id=$1 AND platform=$2 AND external_message_id=$3
      FOR UPDATE`,
    [event.tenant_id, event.platform, String(targetId)],
  );
  if (!existing.rows.length) {
    // Webhook ordering is not guaranteed. Returning this event to the durable
    // retry queue lets the original message arrive before we apply its mutation.
    // A target can also be permanently gone (compliance purge, unsent pre-connect
    // history); once the ordering grace is exhausted, close the mutation as a
    // no-op instead of dead-lettering an expected outcome.
    if (Number(event.attempts) >= mutationTargetGraceAttempts()) {
      await client.query(
        `UPDATE anvatrix.social_inbound_events
            SET status='processed',processed_at=now(),last_error=$2,updated_at=now()
          WHERE id=$1`,
        [event.id, 'mutation target never materialized; skipped as no-op'],
      );
      return { changed: false, skipped: true };
    }
    throw new Error('social message mutation target not materialized');
  }

  const target = existing.rows[0];
  const metadata = target.raw_payload && typeof target.raw_payload === 'object'
    ? target.raw_payload
    : {};
  let changed = false;
  if (mutation === 'delete') {
    if (metadata.is_deleted !== true) {
      await client.query(
        `UPDATE anvatrix.social_messages
            SET body=NULL,media='[]'::jsonb,
                raw_payload=$4::jsonb,updated_at=now()
          WHERE tenant_id=$1 AND platform=$2 AND external_message_id=$3`,
        [event.tenant_id, event.platform, String(targetId), JSON.stringify({
          is_deleted: true,
          deleted_at: event.occurred_at,
          mutation: payload.raw || {},
        })],
      );
      changed = true;
    }
  } else {
    const nextVersion = Number(payload.mutationVersion);
    const previousVersion = Number(metadata.edit_count);
    const isNewer = !Number.isFinite(nextVersion)
      || !Number.isFinite(previousVersion)
      || nextVersion > previousVersion;
    if (metadata.is_deleted !== true && isNewer) {
      await client.query(
        `UPDATE anvatrix.social_messages
            SET body=$4,raw_payload=$5::jsonb,updated_at=now()
          WHERE tenant_id=$1 AND platform=$2 AND external_message_id=$3`,
        [event.tenant_id, event.platform, String(targetId), payload.body || null,
          JSON.stringify({
            is_edited: true,
            edit_count: Number.isFinite(nextVersion) ? nextVersion : null,
            edited_at: event.occurred_at,
            mutation: payload.raw || {},
          })],
      );
      changed = true;
    }
  }

  if (changed) {
    await client.query(
      `UPDATE anvatrix.social_threads
          SET last_message_preview=$4,updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND last_message_at<=$3`,
      [event.tenant_id, target.thread_id, target.occurred_at,
        mutation === 'delete' ? 'Message deleted' : String(payload.body || 'Edited message').slice(0, 240)],
    );
  }
  await client.query(
    `UPDATE anvatrix.social_inbound_events
        SET status='processed',processed_at=now(),last_error=NULL,updated_at=now()
      WHERE id=$1`,
    [event.id],
  );
  return { changed };
}

async function materialize(event) {
  const payload = event.payload && typeof event.payload === 'object' ? event.payload : {};
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', [
      `${event.tenant_id}:${event.platform}:${event.external_event_id}`,
    ]);

    const mutation = await applyMessageMutation(client, event, payload);
    if (mutation) {
      await client.query('COMMIT');
      return { inserted: mutation.changed, tenantId: event.tenant_id };
    }

    if (event.event_kind === 'delivery' || event.event_kind === 'read') {
      await applyReceipt(client, event, payload);
      await client.query(
        `UPDATE anvatrix.social_inbound_events
            SET status='processed', processed_at=now(), last_error=NULL, updated_at=now()
          WHERE id=$1`,
        [event.id],
      );
      await client.query('COMMIT');
      return { inserted: false, tenantId: event.tenant_id };
    }

    if (await consumeOutboundOperationEcho(client, event, payload)) {
      await client.query('COMMIT');
      return { inserted: false, tenantId: event.tenant_id };
    }

    // Provider echoes can arrive after the outbound operation is fenced but
    // before its local message is materialized. Never create a Page/self
    // identity + phantom thread for an external id we already own.
    const duplicate = await client.query(
      `SELECT 1 FROM anvatrix.social_messages
        WHERE tenant_id=$1 AND platform=$2 AND external_message_id=$3
       UNION ALL
       SELECT 1 FROM anvatrix.social_outbound_operations
        WHERE tenant_id=$1 AND external_message_id=$3 AND status='sent'
       LIMIT 1`,
      [event.tenant_id, event.platform, event.external_event_id],
    );
    if (duplicate.rows.length) {
      await client.query(
        `UPDATE anvatrix.social_inbound_events
            SET status='processed',processed_at=now(),last_error=NULL,updated_at=now()
          WHERE id=$1`,
        [event.id],
      );
      await client.query('COMMIT');
      return { inserted: false, tenantId: event.tenant_id };
    }

    const identityExternalId = payload.identityId || event.actor_external_id || event.recipient_external_id;
    if (!identityExternalId) throw new Error('social event has no external identity');
    let customerId = null;
    if (payload.direction !== 'outbound' && identityExternalId) {
      await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', [
        `${event.tenant_id}:${event.platform}:lead:${identityExternalId}`,
      ]);
      const source = event.platform === 'instagram' ? 'instagram_dm' : 'facebook_message';
      // Owner rule 22-Aug-2026: a DM/comment/mention NEVER auto-creates a CRM lead — the
      // same doctrine as device calls ("link to an EXISTING customer only"). Social events
      // live in the Social Inbox; only Lead Ads submissions (leadgenSweeper) create leads.
      // A person is promoted to a lead manually via the inbox "Add as lead"/link flow.
      // The lookup below only LINKS the thread to a customer that already exists — an
      // explicit inbox link is authoritative even if a legacy installation missed its
      // customer_sources row. The shared advisory lock serializes this read with
      // linkThreadToCustomer().
      const found = await client.query(
        `SELECT customer_id
           FROM (
             SELECT customer_id,0 AS priority
               FROM anvatrix.social_identities
              WHERE tenant_id=$1 AND platform=$2 AND external_user_id=$3
                AND customer_id IS NOT NULL
             UNION ALL
             SELECT customer_id,1 AS priority
               FROM anvatrix.customer_sources
              WHERE tenant_id=$1 AND source=$4 AND source_subtype=$3
           ) linked
          ORDER BY priority LIMIT 1`,
        [event.tenant_id, event.platform, String(identityExternalId), source],
      );
      customerId = found.rows[0] && found.rows[0].customer_id;
    }
    const identity = await client.query(
      `INSERT INTO anvatrix.social_identities
         (tenant_id,platform,external_user_id,display_name,username,avatar_url,metadata,
          last_seen_at,updated_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7::jsonb,$8,now())
       ON CONFLICT (tenant_id,platform,external_user_id) DO UPDATE SET
         display_name=CASE WHEN EXCLUDED.metadata ? 'provider_profile_fetched_at'
           THEN EXCLUDED.display_name
           ELSE COALESCE(EXCLUDED.display_name,anvatrix.social_identities.display_name) END,
         username=CASE WHEN EXCLUDED.metadata ? 'provider_profile_fetched_at'
           THEN EXCLUDED.username
           ELSE COALESCE(EXCLUDED.username,anvatrix.social_identities.username) END,
         avatar_url=CASE WHEN EXCLUDED.metadata ? 'provider_profile_fetched_at'
           THEN EXCLUDED.avatar_url
           ELSE COALESCE(EXCLUDED.avatar_url,anvatrix.social_identities.avatar_url) END,
         metadata=anvatrix.social_identities.metadata || EXCLUDED.metadata,
         last_seen_at=GREATEST(anvatrix.social_identities.last_seen_at,EXCLUDED.last_seen_at),
         updated_at=now()
       RETURNING id,customer_id`,
      [event.tenant_id, event.platform, String(identityExternalId), payload.actorName || null,
        payload.actorUsername || null, payload.actorAvatarUrl || null, JSON.stringify({
          ...(payload.context || {}),
          ...(payload.profileMetadata || {}),
        }), event.occurred_at],
    );
    const identityRow = identity.rows[0];
    if (customerId && !identityRow.customer_id) {
      await client.query(`UPDATE anvatrix.social_identities SET customer_id=$3,updated_at=now()
        WHERE tenant_id=$1 AND id=$2`, [event.tenant_id, identityRow.id, customerId]);
      identityRow.customer_id = customerId;
    }
    if (identityRow.customer_id) {
      await client.query(
        `UPDATE anvatrix.social_threads
            SET customer_id=$3,updated_at=now()
          WHERE tenant_id=$1 AND identity_id=$2 AND customer_id IS NULL`,
        [event.tenant_id, identityRow.id, identityRow.customer_id],
      );
    }
    // A transient first-profile lookup may have created a deliberately generic
    // lead name. Once Meta later returns the real display name, repair only that
    // exact generated placeholder; never overwrite a name edited by a CRM user.
    if (identityRow.customer_id && payload.actorName && payload.profileMetadata) {
      const placeholder = `${event.platform === 'instagram' ? 'Instagram' : 'Facebook'} ${identityExternalId}`;
      await client.query(
        `UPDATE anvatrix.customers c
            SET name=$4,updated_at=now()
          WHERE c.tenant_id=$1 AND c.id=$2 AND c.name=$3
            AND EXISTS (
              SELECT 1 FROM anvatrix.customer_sources cs
               WHERE cs.tenant_id=c.tenant_id AND cs.customer_id=c.id
                 AND cs.source=$5 AND cs.source_subtype=$6
                 AND cs.metadata->>'linked_from' IS NULL
            )`,
        [event.tenant_id, identityRow.customer_id, placeholder, payload.actorName,
          socialIdentity.socialSource(event.platform), String(identityExternalId)],
      );
    }
    const thread = await client.query(
      `INSERT INTO anvatrix.social_threads
         (tenant_id,platform,connection_id,identity_id,customer_id,external_thread_key,
          channel_kind,subject,context,last_message_at,updated_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9::jsonb,$10,now())
       ON CONFLICT (tenant_id,platform,external_thread_key) DO UPDATE SET
         connection_id=EXCLUDED.connection_id,
         identity_id=COALESCE(EXCLUDED.identity_id,anvatrix.social_threads.identity_id),
         customer_id=COALESCE(EXCLUDED.customer_id,anvatrix.social_threads.customer_id),
         channel_kind=EXCLUDED.channel_kind,
         context=anvatrix.social_threads.context || EXCLUDED.context,
         updated_at=now()
       RETURNING id`,
      [event.tenant_id, event.platform, event.connection_id, identityRow.id,
        identityRow.customer_id || null, event.external_thread_key, payload.channelKind || 'dm',
        payload.subject || null, JSON.stringify({
          ...(payload.context || {}),
          account_external_id: event.account_external_id,
          messaging_surface: payload.messagingSurface === true,
        }), event.occurred_at],
    );
    const threadId = thread.rows[0].id;
    // Give the conversation an owner if it does not have one yet. Continuity first: a customer who
    // already belongs to an agent keeps talking to that agent. Otherwise the same rotation leads
    // use — on the floor first, fewest chats today, never the workspace owner.
    await assignThreadIfUnowned(client, {
      tenantId: event.tenant_id,
      threadId,
      customerId: identityRow.customer_id || null,
    }).catch((e) => logger.warn(
      { err: e.message, tenantId: event.tenant_id, threadId },
      '[social] chat not auto-assigned (it stays in the shared pool)',
    ));
    const messageType = ['text', 'comment', 'reaction', 'mention', 'story_reply', 'postback', 'media', 'system']
      .includes(payload.messageType) ? payload.messageType : 'system';
    const insert = await client.query(
      `INSERT INTO anvatrix.social_messages
         (tenant_id,connection_id,thread_id,platform,external_message_id,direction,message_type,body,
          sender_external_id,recipient_external_id,parent_external_id,media,delivery_status,
          raw_payload,occurred_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12::jsonb,$13,$14::jsonb,$15)
       ON CONFLICT (tenant_id,platform,external_message_id) DO NOTHING
       RETURNING id`,
      [event.tenant_id, event.connection_id, threadId, event.platform, event.external_event_id,
        payload.direction === 'outbound' ? 'outbound' : 'inbound', messageType,
        payload.body || null, payload.actorId || null, payload.recipientId || null,
        payload.parentExternalId || null, JSON.stringify(payload.media || []),
        payload.direction === 'outbound' ? 'sent' : 'received', JSON.stringify(payload.raw || {}),
        event.occurred_at],
    );
    const inserted = insert.rows.length > 0;
    // 22-Aug-2026 — AI agents: one durable reply job per NEW inbound DM (never for echoes,
    // comments, reactions, receipts or history backfill). SAVEPOINT-isolated; the queue is
    // drained by jobs/aiReplySweeper.js, never inline. Skipped when no enabled agent answers
    // this account.
    let aiEnqueued = false;
    // 'mention' = an Instagram STORY mention: Meta delivers it on the messaging surface and it
    // materializes inside the customer's real DM thread, exactly where Instagram shows it. Feed
    // mentions cannot leak in — those carry channelKind 'mention' and no messagingSurface flag.
    if (config.ai.enabled && inserted && payload.direction !== 'outbound' && payload.messagingSurface === true
        && ['message', 'postback', 'mention'].includes(event.event_kind) && (payload.channelKind || 'dm') === 'dm'
        && ['text', 'media', 'postback', 'story_reply', 'mention'].includes(messageType)
        // Nothing empty ever earns a reply: no words and no attachment is not a question.
        && (String(payload.body || '').trim() !== '' || (Array.isArray(payload.media) && payload.media.length > 0))
        && payload.historyBackfill !== true && payload.incrementUnread !== false
        && !(payload.raw && payload.raw.ingested_via === 'history_backfill')) {
      try {
        // eslint-disable-next-line global-require
        const aiAgents = require('../services/aiAgents');
        await client.query('SAVEPOINT social_ai');
        // tablesReady first (to_regclass cannot abort a transaction), resolveAgent inside the
        // savepoint and with no .catch — a swallowed error here used to abort the whole transaction
        // and lose the customer's DM, not just the reply.
        const agent = (await aiAgents.tablesReady(client))
          ? await aiAgents.resolveAgent(event.tenant_id, event.platform, event.account_external_id, { db: client })
          : null;
        if (agent) {
          await client.query(
            `INSERT INTO anvatrix.ai_reply_jobs
               (tenant_id, channel, thread_key, external_message_id, account_external_id, customer_id, social_thread_id,
                inbound_type, inbound_text, inbound_at, agent_id, next_attempt_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, now() + ($12::int * INTERVAL '1 millisecond'))
             ON CONFLICT (tenant_id, channel, external_message_id) DO NOTHING`,
            [event.tenant_id, event.platform, String(threadId), event.external_event_id, event.account_external_id || null,
              identityRow.customer_id || null, threadId, messageType, payload.body || null, event.occurred_at, agent.id, config.ai.enqueueDelayMs],
          );
          aiEnqueued = true;
        }
        await client.query('RELEASE SAVEPOINT social_ai');
      } catch (e) {
        try {
          await client.query('ROLLBACK TO SAVEPOINT social_ai');
          await client.query('RELEASE SAVEPOINT social_ai');
        } catch (_) { /* txn already gone */ }
        logger.warn({ err: e.message, tenantId: event.tenant_id }, '[social-inbox] AI reply enqueue failed (message still stored)');
      }
    }
    if (inserted) {
      const preview = String(payload.body || (messageType === 'media' ? 'Media' : messageType)).slice(0, 240);
      await client.query(
        `UPDATE anvatrix.social_threads
            SET unread_count=unread_count+$3,
                last_message_preview=CASE WHEN $5 >= last_message_at
                  THEN $4 ELSE last_message_preview END,
                last_message_at=GREATEST(last_message_at,$5),
                updated_at=now()
          WHERE tenant_id=$1 AND id=$2`,
        [event.tenant_id, threadId,
          payload.direction === 'outbound' || payload.incrementUnread === false ? 0 : 1,
          preview, event.occurred_at],
      );
    }
    await client.query(
      `UPDATE anvatrix.social_inbound_events
          SET status='processed', processed_at=now(), last_error=NULL, updated_at=now()
        WHERE id=$1`,
      [event.id],
    );
    await client.query('COMMIT');
    return { inserted, tenantId: event.tenant_id, aiEnqueued };
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function processOne(opts = {}) {
  const claimedEvent = await claimOne(opts.tenantId || null, { force: opts.force === true });
  if (!claimedEvent) return 'empty';
  const event = await hydrateInstagramCommentActor(claimedEvent);
  // Start the bounded provider lookup in parallel, but materialize the durable
  // message immediately. Profile slowness must not hold the inbox transaction
  // or delay first-message visibility.
  const profilePromise = socialIdentity.enrichEventProfile(event).catch((error) => {
    logger.warn(
      { err: error.message, eventId: event.id },
      '[social-inbox] profile enrichment skipped',
    );
    return event.payload;
  });
  try {
    const result = await materialize(event);
    if (result.inserted) realtime.emit(result.tenantId, 'social_inbox');
    if (result.aiEnqueued) {
      // eslint-disable-next-line global-require
      require('./aiReplySweeper').kick();
    }
    try {
      const enriched = await profilePromise;
      const persisted = await socialIdentity.persistEnrichedProfile(event, enriched);
      if (persisted.identityUpdated) realtime.emit(result.tenantId, 'social_inbox');
      if (persisted.customerUpdated) realtime.emit(result.tenantId, 'customers');
    } catch (error) {
      // The event is already durable/processed. A profile write failure is
      // retried by a later eligible inbound and must never regress queue state.
      logger.warn(
        { err: error.message, eventId: event.id },
        '[social-inbox] enriched profile persistence deferred',
      );
    }
    return 'handled';
  } catch (error) {
    if (error instanceof ReceiptTargetPendingError) {
      try {
        await deferReceipt(event, error);
        logger.info(
          { eventId: event.id, tenantId: event.tenant_id, kind: event.event_kind },
          '[social-inbox] receipt deferred until its outbound message is materialized',
        );
        return 'deferred';
      } catch (deferError) {
        await markFailure(event, deferError).catch(() => {});
        logger.error(
          { err: deferError.message, eventId: event.id },
          '[social-inbox] receipt deferral failed',
        );
        return 'error';
      }
    }
    await markFailure(event, error).catch(() => {});
    logger.error({ err: error.message, eventId: event.id }, '[social-inbox] materialize failed');
    return 'error';
  }
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  let liveAttempts = 0;
  try {
    if (!(await tableReady())) return 0;
    const batch = cfg().batchLimit || 50;
    for (let index = 0; index < batch; index += 1) {
      // eslint-disable-next-line no-await-in-loop
      const result = await processOne(opts);
      if (result === 'empty') break;
      liveAttempts += 1;
      if (result === 'handled') processed += 1;
    }
    // Live webhook work owns the batch. Only when it did not saturate the
    // worker do one resumable history step (at most one provider GET) so a
    // first-connect import cannot starve current messages or burst Graph.
    if (liveAttempts < batch) {
      try {
        const history = await metaHistoryBackfill.processOne({ tenantId: opts.tenantId || null });
        if (history === 'handled') processed += 1;
      } catch (error) {
        logger.warn({ err: error.message }, '[meta-history] tick deferred');
      }
    }
    // A confirmed provider send is committed to the operation ledger before its
    // conversation row. Repair an interrupted local write without calling Meta.
    try {
      const aged = await socialOutbound.ageStaleSending({ limit: batch });
      processed += aged.count;
      for (let index = 0; index < batch; index += 1) {
        // eslint-disable-next-line no-await-in-loop
        const result = await socialOutbound.reconcileOne();
        if (result.status === 'empty') break;
        if (result.status === 'handled') {
          processed += 1;
          if (result.inserted && result.tenantId) realtime.emit(result.tenantId, 'social_inbox');
        }
      }
    } catch (error) {
      logger.warn({ err: error.message }, '[social-inbox] outbound reconcile deferred');
    }
  } finally {
    running = false;
  }
  return processed;
}

function start() {
  if (timer || cfg().sweeperEnabled === false) return;
  const everyMs = cfg().sweepIntervalMs || 5000;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((error) => logger.error({ err: error.message }, '[social-inbox] tick failed'));
    active.finally(() => { active = null; });
  }, everyMs);
  timer.unref();
  logger.info({ everyMs }, '[social-inbox] sweeper started');
}

async function stop() {
  if (timer) clearInterval(timer);
  timer = null;
  if (active) await active.catch(() => {});
  running = false;
}

module.exports = {
  tableReady,
  claimOne,
  ReceiptTargetPendingError,
  receiptDeferBackoffMs,
  deferReceipt,
  hasPendingReceiptTarget,
  applyReceipt,
  consumeOutboundFacebookLikeEcho,
  consumeOutboundOperationEcho,
  consumeOutboundCommentEcho: consumeOutboundOperationEcho,
  applyMessageMutation,
  hydrateInstagramCommentActor,
  materialize,
  processOne,
  tick,
  start,
  stop,
};
