'use strict';

// Durable at-most-once fence for irreversible Facebook/Instagram mutations.
// The claim is written on adminPool AUTOCOMMIT before Meta is called. A retry
// therefore cannot repeat a send whose process died after provider dispatch but
// before the local conversation row was written.
const { adminPool } = require('../db');
const { config } = require('../config');
const { sha256 } = require('./tokens');

const KEY_RE = /^[A-Za-z0-9._:-]{8,255}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const UNCERTAIN_BODY = Object.freeze({ error: 'social_send_outcome_uncertain' });
const RETRYABLE_TOKEN_FAILURE = 'token_status_unconfirmed_retryable';
const RETRYABLE_TOKEN_BODY = Object.freeze({ error: 'social_connection_changed_retry' });

function parseKey(value) {
  if (value == null || value === '') return { ok: false, error: 'idempotency_key_required' };
  const key = String(value);
  if (!KEY_RE.test(key)) return { ok: false, error: 'invalid_idempotency_key' };
  return { ok: true, key };
}

function requestHash({ method, endpoint, body, actorUserId }) {
  return sha256(JSON.stringify([
    String(method || '').toUpperCase(),
    String(endpoint || ''),
    body == null ? null : body,
    actorUserId || null,
  ]));
}

function staleAfterMs() {
  const providerTimeout = Number(config.bsp && config.bsp.sendTimeoutMs) || 5000;
  return Math.max(10000, providerTimeout + 5000);
}

function reconcileLeaseMs() {
  return 5 * 60 * 1000;
}

function maxMaterializeAttempts() {
  return Number(config.socialInbox && config.socialInbox.maxAttempts) || 5;
}

function terminalOutcome(row, replayed = true) {
  return {
    kind: 'terminal',
    replayed,
    operation: row,
    statusCode: Number(row.response_code) || (row.status === 'sent' ? 200 : 409),
    body: row.response_body || (row.status === 'uncertain'
      ? UNCERTAIN_BODY
      : { error: 'social_send_rejected' }),
  };
}

function isRetryableTokenFailure(row) {
  return row && row.status === 'rejected' && row.last_error === RETRYABLE_TOKEN_FAILURE;
}

async function selectOperation(queryable, tenantId, idempotencyKey) {
  const { rows } = await queryable.query(
    `SELECT id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
            request_payload,provider_response,external_message_id,response_code,response_body,
            sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error
       FROM anvatrix.social_outbound_operations
      WHERE tenant_id=$1 AND idempotency_key=$2`,
    [tenantId, idempotencyKey],
  );
  return rows[0] || null;
}

async function resolveExisting({
  tenantId,
  idempotencyKey,
  expectedHash,
  operation,
  queryable = adminPool,
  staleMs = staleAfterMs(),
}) {
  const row = operation || await selectOperation(queryable, tenantId, idempotencyKey);
  if (!row) return null;
  if (row.request_hash !== expectedHash) {
    return { kind: 'conflict', operation: row };
  }
  if (isRetryableTokenFailure(row)) return { kind: 'retryable', operation: row };
  if (row.status !== 'sending') return terminalOutcome(row);

  const uncertain = await queryable.query(
    `UPDATE anvatrix.social_outbound_operations
        SET status='uncertain', response_code=409, response_body=$4::jsonb,
            completed_at=now(), last_error='send_interrupted_uncertain', updated_at=now()
      WHERE tenant_id=$1 AND idempotency_key=$2 AND status='sending'
        AND sending_started_at < now()-($3::bigint * interval '1 millisecond')
      RETURNING id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
                request_payload,provider_response,external_message_id,response_code,response_body,
                sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error`,
    [tenantId, idempotencyKey, staleMs, JSON.stringify(UNCERTAIN_BODY)],
  );
  if (uncertain.rows.length) return terminalOutcome(uncertain.rows[0]);

  // The holder may have completed while the stale UPDATE raced. Re-read before
  // reporting in-progress so a just-finished request is replayed immediately.
  const fresh = await selectOperation(queryable, tenantId, idempotencyKey);
  if (!fresh) return null;
  if (fresh.request_hash !== expectedHash) return { kind: 'conflict', operation: fresh };
  if (isRetryableTokenFailure(fresh)) return { kind: 'retryable', operation: fresh };
  if (fresh.status !== 'sending') return terminalOutcome(fresh);
  return { kind: 'in_progress', operation: fresh };
}

async function inspect({
  tenantId,
  idempotencyKey,
  requestHash: expectedHash,
  queryable = adminPool,
  staleMs,
}) {
  return resolveExisting({
    tenantId,
    idempotencyKey,
    expectedHash,
    queryable,
    staleMs,
  });
}

async function claim({
  tenantId,
  threadId,
  idempotencyKey,
  requestHash: expectedHash,
  actionKind,
  requestPayload,
  sentByUserId,
  queryable = adminPool,
  staleMs,
}) {
  // Provider mutations must retain the exact credential/ownership generation
  // used for dispatch. A thread is intentionally reused across reconnects, so
  // deriving this later from social_threads.connection_id can misattribute a
  // new reply to the previous authorizer.
  if (!UUID_RE.test(String(requestPayload && requestPayload.connection_id || ''))) {
    throw new Error('social_connection_generation_required');
  }
  const { rows } = await queryable.query(
    `INSERT INTO anvatrix.social_outbound_operations
       (tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
        request_payload,sent_by_user_id,sending_started_at)
     VALUES ($1,$2,$3,$4,$5,'sending',$6::jsonb,$7,now())
     ON CONFLICT (tenant_id,idempotency_key) DO NOTHING
     RETURNING id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
               request_payload,provider_response,external_message_id,response_code,response_body,
               sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error`,
    [tenantId, threadId, idempotencyKey, expectedHash, actionKind,
      JSON.stringify(requestPayload || {}), sentByUserId || null],
  );
  if (rows.length) return { kind: 'execute', operation: rows[0] };

  const existing = await resolveExisting({
    tenantId,
    idempotencyKey,
    expectedHash,
    queryable,
    staleMs,
  });
  if (!existing || existing.kind !== 'retryable') return existing;

  // Code 190 is a definite provider rejection, so a request that raced a token
  // refresh/reconnect is safe to dispatch again. Reclaim the same durable row
  // instead of deleting it or asking the client to use a new idempotency key.
  // The CAS permits exactly one concurrent retry to return `execute`.
  const reclaimed = await queryable.query(
    `UPDATE anvatrix.social_outbound_operations
        SET status='sending',request_payload=$6::jsonb,sent_by_user_id=$7,
            provider_response=NULL,external_message_id=NULL,response_code=NULL,response_body=NULL,
            attempts=attempts+1,sending_started_at=now(),completed_at=NULL,materialized_at=NULL,
            last_error=NULL,updated_at=now()
      WHERE tenant_id=$1 AND idempotency_key=$2 AND request_hash=$3
        AND thread_id=$4 AND action_kind=$5
        AND status='rejected' AND last_error=$8
      RETURNING id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
                request_payload,provider_response,external_message_id,response_code,response_body,
                sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error`,
    [tenantId, idempotencyKey, expectedHash, threadId, actionKind,
      JSON.stringify(requestPayload || {}), sentByUserId || null, RETRYABLE_TOKEN_FAILURE],
  );
  if (reclaimed.rows.length) return { kind: 'execute', operation: reclaimed.rows[0] };
  const afterReclaim = await resolveExisting({
    tenantId,
    idempotencyKey,
    expectedHash,
    queryable,
    staleMs,
  });
  // A caller may dispatch only after winning the rejected -> sending CAS. If
  // the row is still retryable, report contention and let a later request try
  // the CAS again; never hand an unowned operation to the provider route.
  return afterReclaim && afterReclaim.kind === 'retryable'
    ? { kind: 'in_progress', operation: afterReclaim.operation }
    : afterReclaim;
}

async function updateTerminal({
  tenantId,
  operationId,
  status,
  responseCode,
  responseBody,
  providerResponse = null,
  externalMessageId = null,
  lastError = null,
  materialized = false,
  queryable = adminPool,
}) {
  const { rows } = await queryable.query(
    `UPDATE anvatrix.social_outbound_operations
        SET status=$3, response_code=$4, response_body=$5::jsonb,
            provider_response=$6::jsonb, external_message_id=$7,
            completed_at=now(), materialized_at=CASE WHEN $8 THEN now() ELSE materialized_at END,
            last_error=$9, updated_at=now()
      WHERE tenant_id=$1 AND id=$2 AND status IN ('sending','uncertain')
      RETURNING id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
                request_payload,provider_response,external_message_id,response_code,response_body,
                sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error`,
    [tenantId, operationId, status, responseCode, JSON.stringify(responseBody || {}),
      providerResponse == null ? null : JSON.stringify(providerResponse), externalMessageId,
      materialized, lastError == null ? null : String(lastError).slice(0, 1000)],
  );
  if (rows.length) return rows[0];

  const { rows: current } = await queryable.query(
    `SELECT id,tenant_id,thread_id,idempotency_key,request_hash,action_kind,status,
            request_payload,provider_response,external_message_id,response_code,response_body,
            sent_by_user_id,attempts,sending_started_at,completed_at,materialized_at,last_error
       FROM anvatrix.social_outbound_operations WHERE tenant_id=$1 AND id=$2`,
    [tenantId, operationId],
  );
  if (!current.length) throw new Error('social_outbound_operation_missing');
  if (current[0].status !== status) throw new Error('social_outbound_operation_terminal');
  if (status === 'sent' && externalMessageId && current[0].external_message_id
      && String(current[0].external_message_id) !== String(externalMessageId)) {
    throw new Error('social_outbound_provider_id_mismatch');
  }
  return current[0];
}

function markSent(input) {
  return updateTerminal({ ...input, status: 'sent', lastError: null });
}

function markRejected(input) {
  return updateTerminal({ ...input, status: 'rejected' });
}

function markUncertain(input) {
  return updateTerminal({
    ...input,
    status: 'uncertain',
    responseCode: input.responseCode || 409,
    responseBody: input.responseBody || UNCERTAIN_BODY,
  });
}

function markRetryableTokenFailure(input) {
  return updateTerminal({
    ...input,
    status: 'rejected',
    responseCode: 409,
    responseBody: RETRYABLE_TOKEN_BODY,
    lastError: RETRYABLE_TOKEN_FAILURE,
  });
}

// Periodically close abandoned send claims even when the client never retries.
// This only changes ledger state; it never calls the provider.
async function ageStaleSending({
  queryable = adminPool,
  staleMs = staleAfterMs(),
  limit = 50,
} = {}) {
  const { rows } = await queryable.query(
    `WITH stale AS (
       SELECT id FROM anvatrix.social_outbound_operations
        WHERE status='sending'
          AND sending_started_at < now()-($1::bigint * interval '1 millisecond')
        ORDER BY sending_started_at,id
        LIMIT $2 FOR UPDATE SKIP LOCKED
     )
     UPDATE anvatrix.social_outbound_operations o
        SET status='uncertain',response_code=409,response_body=$3::jsonb,
            completed_at=now(),last_error='send_interrupted_uncertain',updated_at=now()
       FROM stale s WHERE o.id=s.id AND o.status='sending'
     RETURNING o.id,o.tenant_id`,
    [staleMs, Math.max(1, Number(limit) || 1), JSON.stringify(UNCERTAIN_BODY)],
  );
  return { count: rows.length, operations: rows };
}

// Idempotently repairs the conversation row after a provider-confirmed reply.
// The operation is marked materialized in the same statement as the message and
// thread writes; a DB error leaves it eligible for the next sweeper pass.
async function materializeReply(operationId, queryable = adminPool) {
  const { rows } = await queryable.query(
    `WITH op AS (
       SELECT * FROM anvatrix.social_outbound_operations
        WHERE id=$1 AND status='sent' AND action_kind='reply' AND materialized_at IS NULL
     ), inserted AS (
       INSERT INTO anvatrix.social_messages
         (tenant_id,connection_id,thread_id,platform,external_message_id,direction,message_type,body,
          sender_external_id,recipient_external_id,parent_external_id,delivery_status,
          raw_payload,sent_by_user_id,occurred_at)
       SELECT o.tenant_id,NULLIF(o.request_payload->>'connection_id','')::uuid,
              o.thread_id,o.request_payload->>'platform',o.external_message_id,
              'outbound',o.request_payload->>'message_type',o.request_payload->>'body',
              o.request_payload->>'sender_external_id',o.request_payload->>'recipient_external_id',
              o.request_payload->>'parent_external_id','sent',COALESCE(o.provider_response,'{}'::jsonb),
              o.sent_by_user_id,COALESCE(o.completed_at,now())
         FROM op o WHERE o.external_message_id IS NOT NULL
       ON CONFLICT (tenant_id,platform,external_message_id) DO NOTHING
       RETURNING tenant_id,thread_id,body,occurred_at
     ), thread_updated AS (
       UPDATE anvatrix.social_threads t
          SET last_message_preview=LEFT(COALESCE(i.body,''),240),
              last_message_at=GREATEST(t.last_message_at,i.occurred_at),updated_at=now()
         FROM inserted i WHERE t.tenant_id=i.tenant_id AND t.id=i.thread_id
       RETURNING t.id
     ), marked AS (
       UPDATE anvatrix.social_outbound_operations o
          SET materialized_at=now(),
              response_body=COALESCE(o.response_body,'{}'::jsonb)-'sync_pending',
              materialize_last_error=NULL,materialize_dead_at=NULL,
              updated_at=now()
        WHERE o.id=$1 AND o.status='sent' AND o.action_kind='reply'
          AND o.materialized_at IS NULL AND o.external_message_id IS NOT NULL
       RETURNING o.tenant_id,o.thread_id
     )
     SELECT m.tenant_id,m.thread_id,
            EXISTS(SELECT 1 FROM inserted) AS inserted,
            (SELECT count(*)::int FROM thread_updated) AS thread_updates
       FROM marked m`,
    [operationId],
  );
  return rows[0] || null;
}

async function claimReconciliation({
  queryable = adminPool,
  leaseMs = reconcileLeaseMs(),
} = {}) {
  const { rows } = await queryable.query(
    `WITH candidate AS (
       SELECT id FROM anvatrix.social_outbound_operations
        WHERE status='sent' AND action_kind='reply' AND materialized_at IS NULL
          AND materialize_dead_at IS NULL AND materialize_after <= now()
        ORDER BY materialize_after,completed_at,id
        LIMIT 1 FOR UPDATE SKIP LOCKED
     )
     UPDATE anvatrix.social_outbound_operations o
        SET materialize_attempts=o.materialize_attempts+1,
            materialize_after=now()+($1::bigint * interval '1 millisecond'),updated_at=now()
       FROM candidate c WHERE o.id=c.id
     RETURNING o.id,o.tenant_id,o.materialize_attempts`,
    [leaseMs],
  );
  return rows[0] || null;
}

async function markReconcileFailure(operation, error, queryable = adminPool) {
  const attempts = Number(operation.materialize_attempts) || 1;
  const dead = attempts >= maxMaterializeAttempts();
  const backoffMs = Math.min(15 * 60 * 1000, 30000 * (2 ** Math.max(0, attempts - 1)));
  const { rows } = await queryable.query(
    `UPDATE anvatrix.social_outbound_operations
        SET materialize_last_error=$2,
            materialize_dead_at=CASE WHEN $3 THEN now() ELSE NULL END,
            materialize_after=CASE WHEN $3 THEN materialize_after
                                   ELSE now()+($4::bigint * interval '1 millisecond') END,
            updated_at=now()
      WHERE id=$1 AND status='sent' AND action_kind='reply' AND materialized_at IS NULL
      RETURNING id,tenant_id,materialize_dead_at`,
    [operation.id, String(error.message || error).slice(0, 1000), dead, backoffMs],
  );
  return rows[0] || null;
}

async function reconcileOne(queryable = adminPool) {
  const operation = await claimReconciliation({ queryable });
  if (!operation) return { status: 'empty' };
  try {
    const result = await materializeReply(operation.id, queryable);
    if (!result) throw new Error('social_outbound_materialize_noop');
    return {
      status: 'handled',
      tenantId: result.tenant_id,
      inserted: !!result.inserted,
    };
  } catch (error) {
    const failed = await markReconcileFailure(operation, error, queryable);
    return {
      status: failed ? 'error' : 'handled',
      tenantId: failed ? failed.tenant_id : operation.tenant_id,
      inserted: false,
      dead: !!(failed && failed.materialize_dead_at),
    };
  }
}

module.exports = {
  KEY_RE,
  UNCERTAIN_BODY,
  RETRYABLE_TOKEN_FAILURE,
  RETRYABLE_TOKEN_BODY,
  parseKey,
  requestHash,
  staleAfterMs,
  reconcileLeaseMs,
  inspect,
  claim,
  markSent,
  markRejected,
  markUncertain,
  markRetryableTokenFailure,
  ageStaleSending,
  materializeReply,
  claimReconciliation,
  markReconcileFailure,
  reconcileOne,
};
