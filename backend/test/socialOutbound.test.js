'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const socialOutbound = require('../src/services/socialOutbound');
const socialEventSweeper = require('../src/jobs/socialEventSweeper');

function scripted(...steps) {
  return {
    async query(sql, params) {
      const step = steps.shift();
      assert.ok(step, `unexpected query: ${sql}`);
      assert.match(sql, step.match);
      if (step.check) step.check(params, sql);
      if (step.error) throw step.error;
      return { rows: step.rows || [], rowCount: (step.rows || []).length };
    },
    done() { assert.equal(steps.length, 0, `${steps.length} expected queries were not run`); },
  };
}

function operation(overrides = {}) {
  return {
    id: '11111111-1111-4111-8111-111111111111',
    tenant_id: '22222222-2222-4222-8222-222222222222',
    thread_id: '33333333-3333-4333-8333-333333333333',
    idempotency_key: 'social-key-123',
    request_hash: 'hash-a',
    action_kind: 'reply',
    status: 'sending',
    request_payload: {
      connection_id: '55555555-5555-4555-8555-555555555555',
      platform: 'instagram',
      body: 'Hello',
      message_type: 'text',
    },
    response_code: null,
    response_body: null,
    ...overrides,
  };
}

describe('social outbound at-most-once ledger', () => {
  it('requires a valid idempotency key and fingerprints actor + normalized intent', () => {
    assert.deepEqual(socialOutbound.parseKey(null), {
      ok: false, error: 'idempotency_key_required',
    });
    assert.equal(socialOutbound.parseKey('short').error, 'invalid_idempotency_key');
    assert.deepEqual(socialOutbound.parseKey('social-key-123'), {
      ok: true, key: 'social-key-123',
    });
    const common = { method: 'POST', endpoint: '/v1/social/inbox/t/reply', body: { text: 'Hi' } };
    const a = socialOutbound.requestHash({ ...common, actorUserId: 'user-a' });
    assert.equal(a, socialOutbound.requestHash({ ...common, actorUserId: 'user-a' }));
    assert.notEqual(a, socialOutbound.requestHash({ ...common, actorUserId: 'user-b' }));
  });

  it('autocommit-claims a fresh key before provider dispatch', async () => {
    const row = operation();
    const db = scripted({
      match: /INSERT INTO anvatrix\.social_outbound_operations/,
      rows: [row],
      check: (params) => {
        assert.equal(params[2], row.idempotency_key);
        assert.equal(params[3], row.request_hash);
        assert.equal(params[4], 'reply');
        assert.equal(JSON.parse(params[5]).connection_id, row.request_payload.connection_id);
      },
    });
    const result = await socialOutbound.claim({
      tenantId: row.tenant_id,
      threadId: row.thread_id,
      idempotencyKey: row.idempotency_key,
      requestHash: row.request_hash,
      actionKind: 'reply',
      requestPayload: row.request_payload,
      sentByUserId: '44444444-4444-4444-8444-444444444444',
      queryable: db,
    });
    assert.equal(result.kind, 'execute');
    assert.equal(result.operation.id, row.id);
    db.done();
  });

  it('refuses an irreversible claim without an exact connection generation', async () => {
    const row = operation({ request_payload: { platform: 'facebook', body: 'No generation' } });
    let queried = false;
    await assert.rejects(
      () => socialOutbound.claim({
        tenantId: row.tenant_id,
        threadId: row.thread_id,
        idempotencyKey: row.idempotency_key,
        requestHash: row.request_hash,
        actionKind: 'reply',
        requestPayload: row.request_payload,
        queryable: { query: async () => { queried = true; return { rows: [] }; } },
      }),
      /social_connection_generation_required/,
    );
    assert.equal(queried, false);
  });

  it('replays a terminal success and rejects same-key different intent', async () => {
    const sent = operation({
      status: 'sent', response_code: 201, response_body: { id: 'mid.1', sent: true },
    });
    const replayDb = scripted({ match: /FROM anvatrix\.social_outbound_operations/, rows: [sent] });
    const replay = await socialOutbound.inspect({
      tenantId: sent.tenant_id,
      idempotencyKey: sent.idempotency_key,
      requestHash: sent.request_hash,
      queryable: replayDb,
    });
    assert.equal(replay.kind, 'terminal');
    assert.equal(replay.statusCode, 201);
    assert.deepEqual(replay.body, { id: 'mid.1', sent: true });
    replayDb.done();

    const conflictDb = scripted({ match: /FROM anvatrix\.social_outbound_operations/, rows: [sent] });
    const conflict = await socialOutbound.inspect({
      tenantId: sent.tenant_id,
      idempotencyKey: sent.idempotency_key,
      requestHash: 'different-hash',
      queryable: conflictDb,
    });
    assert.equal(conflict.kind, 'conflict');
    conflictDb.done();
  });

  it('does not execute a provider call when claim loses to an existing terminal key', async () => {
    const sent = operation({
      status: 'sent', response_code: 200, response_body: { ok: true },
    });
    const db = scripted(
      { match: /INSERT INTO anvatrix\.social_outbound_operations/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [sent] },
    );
    const result = await socialOutbound.claim({
      tenantId: sent.tenant_id,
      threadId: sent.thread_id,
      idempotencyKey: sent.idempotency_key,
      requestHash: sent.request_hash,
      actionKind: sent.action_kind,
      requestPayload: sent.request_payload,
      queryable: db,
    });
    assert.equal(result.kind, 'terminal');
    assert.equal(result.replayed, true);
    assert.deepEqual(result.body, { ok: true });
    db.done();
  });

  it('reclaims a definite old-token rejection once under the original idempotency key', async () => {
    const retryable = operation({
      status: 'rejected',
      last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE,
      response_code: 409,
      response_body: socialOutbound.RETRYABLE_TOKEN_BODY,
    });
    const nextPayload = {
      ...retryable.request_payload,
      connection_id: '66666666-6666-4666-8666-666666666666',
    };
    const reclaimed = operation({
      status: 'sending',
      request_payload: nextPayload,
      attempts: 2,
      last_error: null,
    });
    const db = scripted(
      { match: /INSERT INTO anvatrix\.social_outbound_operations/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [retryable] },
      {
        match: /SET status='sending'[\s\S]*attempts=attempts\+1[\s\S]*last_error=\$8/,
        rows: [reclaimed],
        check: (params) => {
          assert.equal(params[0], retryable.tenant_id);
          assert.equal(params[1], retryable.idempotency_key);
          assert.equal(params[2], retryable.request_hash);
          assert.equal(params[3], retryable.thread_id);
          assert.equal(params[4], retryable.action_kind);
          assert.deepEqual(JSON.parse(params[5]), nextPayload);
          assert.equal(params[7], socialOutbound.RETRYABLE_TOKEN_FAILURE);
        },
      },
    );
    const result = await socialOutbound.claim({
      tenantId: retryable.tenant_id,
      threadId: retryable.thread_id,
      idempotencyKey: retryable.idempotency_key,
      requestHash: retryable.request_hash,
      actionKind: retryable.action_kind,
      requestPayload: nextPayload,
      sentByUserId: '44444444-4444-4444-8444-444444444444',
      queryable: db,
    });
    assert.equal(result.kind, 'execute');
    assert.equal(result.operation.attempts, 2);
    assert.deepEqual(result.operation.request_payload, nextPayload);
    db.done();
  });

  it('never dispatches without winning the retryable rejection reclaim CAS', async () => {
    const retryable = operation({
      status: 'rejected',
      last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE,
      response_code: 409,
      response_body: socialOutbound.RETRYABLE_TOKEN_BODY,
    });
    const db = scripted(
      { match: /INSERT INTO anvatrix\.social_outbound_operations/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [retryable] },
      { match: /SET status='sending'[\s\S]*last_error=\$8/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [retryable] },
    );
    const result = await socialOutbound.claim({
      tenantId: retryable.tenant_id,
      threadId: retryable.thread_id,
      idempotencyKey: retryable.idempotency_key,
      requestHash: retryable.request_hash,
      actionKind: retryable.action_kind,
      requestPayload: retryable.request_payload,
      queryable: db,
    });
    assert.equal(result.kind, 'in_progress');
    assert.equal(result.operation.id, retryable.id);
    db.done();
  });

  it('keeps a retryable rejection conflict-bound to its original request hash', async () => {
    const retryable = operation({
      status: 'rejected',
      last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE,
    });
    const db = scripted(
      { match: /INSERT INTO anvatrix\.social_outbound_operations/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [retryable] },
    );
    const result = await socialOutbound.claim({
      tenantId: retryable.tenant_id,
      threadId: retryable.thread_id,
      idempotencyKey: retryable.idempotency_key,
      requestHash: 'changed-request-hash',
      actionKind: retryable.action_kind,
      requestPayload: retryable.request_payload,
      queryable: db,
    });
    assert.equal(result.kind, 'conflict');
    db.done();
  });

  it('keeps a recent claim in-progress but turns a stale claim terminal-uncertain', async () => {
    const sending = operation();
    const recentDb = scripted(
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [sending] },
      { match: /SET status='uncertain'/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [sending] },
    );
    const recent = await socialOutbound.inspect({
      tenantId: sending.tenant_id,
      idempotencyKey: sending.idempotency_key,
      requestHash: sending.request_hash,
      staleMs: 30000,
      queryable: recentDb,
    });
    assert.equal(recent.kind, 'in_progress');
    recentDb.done();

    const uncertain = operation({
      status: 'uncertain', response_code: 409,
      response_body: { error: 'social_send_outcome_uncertain' },
    });
    const staleDb = scripted(
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [sending] },
      { match: /SET status='uncertain'/, rows: [uncertain] },
    );
    const stale = await socialOutbound.inspect({
      tenantId: sending.tenant_id,
      idempotencyKey: sending.idempotency_key,
      requestHash: sending.request_hash,
      staleMs: 1,
      queryable: staleDb,
    });
    assert.equal(stale.kind, 'terminal');
    assert.equal(stale.statusCode, 409);
    assert.deepEqual(stale.body, { error: 'social_send_outcome_uncertain' });
    staleDb.done();
  });

  it('observes a concurrent sending-to-retryable transition on the stale-claim re-read', async () => {
    const sending = operation();
    const retryable = operation({
      status: 'rejected',
      last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE,
      response_code: 409,
      response_body: socialOutbound.RETRYABLE_TOKEN_BODY,
    });
    const db = scripted(
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [sending] },
      { match: /SET status='uncertain'/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations/, rows: [retryable] },
    );
    const result = await socialOutbound.inspect({
      tenantId: sending.tenant_id,
      idempotencyKey: sending.idempotency_key,
      requestHash: sending.request_hash,
      staleMs: 30000,
      queryable: db,
    });
    assert.equal(result.kind, 'retryable');
    db.done();
  });

  it('persists a known provider rejection as the guarded retryable sentinel', async () => {
    const retryable = operation({
      status: 'rejected',
      response_code: 409,
      response_body: socialOutbound.RETRYABLE_TOKEN_BODY,
      last_error: socialOutbound.RETRYABLE_TOKEN_FAILURE,
    });
    const db = scripted({
      match: /UPDATE anvatrix\.social_outbound_operations/,
      rows: [retryable],
      check: (params) => {
        assert.equal(params[2], 'rejected');
        assert.equal(params[3], 409);
        assert.deepEqual(JSON.parse(params[4]), socialOutbound.RETRYABLE_TOKEN_BODY);
        assert.equal(params[8], socialOutbound.RETRYABLE_TOKEN_FAILURE);
      },
    });
    const result = await socialOutbound.markRetryableTokenFailure({
      tenantId: retryable.tenant_id,
      operationId: retryable.id,
      queryable: db,
    });
    assert.equal(result.last_error, socialOutbound.RETRYABLE_TOKEN_FAILURE);
    db.done();
  });

  it('records provider success before idempotent reply materialization', async () => {
    const sent = operation({
      status: 'sent', external_message_id: 'mid.2', response_code: 201,
      response_body: { id: 'mid.2', sent: true },
    });
    const finishDb = scripted({
      match: /UPDATE anvatrix\.social_outbound_operations/,
      rows: [sent],
      check: (params) => {
        assert.equal(params[2], 'sent');
        assert.equal(params[6], 'mid.2');
      },
    });
    const finished = await socialOutbound.markSent({
      tenantId: sent.tenant_id,
      operationId: sent.id,
      responseCode: 201,
      responseBody: sent.response_body,
      providerResponse: { message_id: 'mid.2' },
      externalMessageId: 'mid.2',
      queryable: finishDb,
    });
    assert.equal(finished.status, 'sent');
    finishDb.done();

    const materializeDb = scripted({
      match: /WITH op AS[\s\S]*INSERT INTO anvatrix\.social_messages/,
      rows: [{ tenant_id: sent.tenant_id, thread_id: sent.thread_id, inserted: true }],
      check: (_params, sql) => {
        assert.match(sql, /response_body=.*-'sync_pending'/);
        assert.match(sql, /tenant_id,connection_id,thread_id/);
        assert.match(sql, /request_payload->>'connection_id'/);
        assert.match(sql, /ON CONFLICT \(tenant_id,platform,external_message_id\) DO NOTHING/);
      },
    });
    const materialized = await socialOutbound.materializeReply(sent.id, materializeDb);
    assert.equal(materialized.inserted, true);
    materializeDb.done();
  });

  it('reconciliation reports empty without attempting a materialization', async () => {
    const db = scripted({
      match: /SELECT id FROM anvatrix\.social_outbound_operations/,
      rows: [],
    });
    assert.deepEqual(await socialOutbound.reconcileOne(db), { status: 'empty' });
    db.done();
  });

  it('reconciliation materializes at most one pending reply per pass', async () => {
    const sent = operation({ status: 'sent', external_message_id: 'mid.3' });
    const db = scripted(
      {
        match: /SELECT id FROM anvatrix\.social_outbound_operations/,
        rows: [{ id: sent.id, tenant_id: sent.tenant_id, materialize_attempts: 1 }],
        check: (params, sql) => {
          assert.deepEqual(params, [socialOutbound.reconcileLeaseMs()]);
          assert.match(sql, /ORDER BY materialize_after,completed_at,id\s+LIMIT 1 FOR UPDATE SKIP LOCKED/);
        },
      },
      {
        match: /WITH op AS[\s\S]*INSERT INTO anvatrix\.social_messages/,
        rows: [{ tenant_id: sent.tenant_id, thread_id: sent.thread_id, inserted: false }],
        check: (params) => assert.deepEqual(params, [sent.id]),
      },
    );
    assert.deepEqual(await socialOutbound.reconcileOne(db), {
      status: 'handled', tenantId: sent.tenant_id, inserted: false,
    });
    db.done();
  });

  it('ages abandoned sends to uncertain without another provider call', async () => {
    const db = scripted({
      match: /WITH stale AS[\s\S]*status='uncertain'/,
      rows: [{ id: operation().id, tenant_id: operation().tenant_id }],
      check: (params, sql) => {
        assert.equal(params[1], 25);
        assert.match(sql, /FOR UPDATE SKIP LOCKED/);
      },
    });
    const aged = await socialOutbound.ageStaleSending({
      queryable: db, staleMs: 10000, limit: 25,
    });
    assert.equal(aged.count, 1);
    db.done();
  });

  it('backs off a poison reconciliation head instead of starving later rows', async () => {
    const op = operation({ status: 'sent', materialize_attempts: 1 });
    const db = scripted(
      { match: /WITH candidate AS[\s\S]*FOR UPDATE SKIP LOCKED/, rows: [op] },
      {
        match: /WITH op AS[\s\S]*INSERT INTO anvatrix\.social_messages/,
        error: new Error('malformed payload'),
      },
      {
        match: /SET materialize_last_error=/,
        rows: [{ id: op.id, tenant_id: op.tenant_id, materialize_dead_at: null }],
        check: (params) => assert.match(params[1], /malformed payload/),
      },
    );
    const result = await socialOutbound.reconcileOne(db);
    assert.equal(result.status, 'error');
    assert.equal(result.dead, false);
    db.done();
  });

  it('correlates one outbound comment echo to the fenced reply and consumes it', async () => {
    const op = operation();
    const db = scripted(
      {
        match: /FROM anvatrix\.social_outbound_operations o[\s\S]*LIMIT 2 FOR UPDATE/,
        rows: [op],
        check: (params) => {
          assert.equal(params[3], 'ig-comment-reply-1');
          assert.equal(params[4], 'ig-parent-1');
          assert.equal(params[5], 'Thanks');
        },
      },
      { match: /SET status='sent'/, rows: [] },
      { match: /UPDATE anvatrix\.social_inbound_events[\s\S]*status='processed'/, rows: [] },
    );
    const consumed = await socialEventSweeper.consumeOutboundCommentEcho(db, {
      id: 'event-1', tenant_id: op.tenant_id, platform: 'instagram',
      account_external_id: 'ig-account-1', external_event_id: 'ig-comment-reply-1',
      occurred_at: new Date(),
    }, {
      direction: 'outbound', messageType: 'comment', parentExternalId: 'ig-parent-1',
      body: 'Thanks', raw: { field: 'comments' },
    });
    assert.equal(consumed, true);
    db.done();
  });

  it('consumes an unmatched outbound comment echo without creating a self thread', async () => {
    const db = scripted(
      {
        match: /FROM anvatrix\.social_outbound_operations o[\s\S]*LIMIT 2 FOR UPDATE/,
        rows: [],
      },
      { match: /UPDATE anvatrix\.social_inbound_events[\s\S]*status='processed'/, rows: [] },
    );
    const consumed = await socialEventSweeper.consumeOutboundCommentEcho(db, {
      id: 'event-2', tenant_id: operation().tenant_id, platform: 'facebook',
      account_external_id: 'page-1', external_event_id: 'comment-2', occurred_at: new Date(),
    }, {
      direction: 'outbound', messageType: 'comment', parentExternalId: 'parent-2', body: 'Hi',
    });
    assert.equal(consumed, true);
    db.done();
  });

  it('consumes an ambiguous outbound comment echo without claiming either reply', async () => {
    const db = scripted(
      {
        match: /FROM anvatrix\.social_outbound_operations o[\s\S]*LIMIT 2 FOR UPDATE/,
        rows: [operation(), operation({ id: '55555555-5555-4555-8555-555555555555' })],
      },
      { match: /UPDATE anvatrix\.social_inbound_events[\s\S]*status='processed'/, rows: [] },
    );
    const consumed = await socialEventSweeper.consumeOutboundCommentEcho(db, {
      id: 'event-3', tenant_id: operation().tenant_id, platform: 'instagram',
      account_external_id: 'ig-account-1', external_event_id: 'comment-3', occurred_at: new Date(),
    }, {
      direction: 'outbound', messageType: 'comment', parentExternalId: 'parent-3', body: 'Same',
    });
    assert.equal(consumed, true);
    db.done();
  });

  it('correlates an outbound Facebook comment-like echo and consumes the self event', async () => {
    const op = operation({ action_kind: 'like', status: 'uncertain' });
    const occurredAt = new Date('2026-07-11T10:00:00.000Z');
    const db = scripted(
      {
        match: /action_kind='like'[\s\S]*target_external_id'[)]?=\$3[\s\S]*LIMIT 2 FOR UPDATE/,
        rows: [op],
        check: (params) => {
          assert.deepEqual(params, [op.tenant_id, 'page-1', 'comment-1', occurredAt]);
        },
      },
      {
        match: /UPDATE anvatrix\.social_outbound_operations[\s\S]*status='sent'[\s\S]*webhook_echo/,
        rows: [],
        check: (params) => {
          assert.equal(params[0], op.id);
          assert.equal(params[2], occurredAt);
        },
      },
      { match: /UPDATE anvatrix\.social_inbound_events[\s\S]*status='processed'/, rows: [] },
    );

    const consumed = await socialEventSweeper.consumeOutboundOperationEcho(db, {
      id: 'event-like-1', tenant_id: op.tenant_id, platform: 'facebook',
      account_external_id: 'page-1', external_event_id: 'reaction-1', occurred_at: occurredAt,
    }, {
      direction: 'outbound', messageType: 'reaction', parentExternalId: 'comment-1',
      body: 'like', raw: { field: 'feed', value: { item: 'reaction' } },
    });
    assert.equal(consumed, true);
    db.done();
  });

  it('consumes an unmatched outbound Facebook like instead of creating a Page self thread', async () => {
    const db = scripted(
      { match: /action_kind='like'[\s\S]*LIMIT 2 FOR UPDATE/, rows: [] },
      { match: /UPDATE anvatrix\.social_inbound_events[\s\S]*status='processed'/, rows: [] },
    );
    const consumed = await socialEventSweeper.consumeOutboundOperationEcho(db, {
      id: 'event-like-2', tenant_id: operation().tenant_id, platform: 'facebook',
      account_external_id: 'page-2', external_event_id: 'reaction-2', occurred_at: new Date(),
    }, {
      direction: 'outbound', messageType: 'reaction', parentExternalId: 'comment-2', body: 'like',
    });
    assert.equal(consumed, true);
    db.done();
  });

  it('terminal updates never overwrite a different completed outcome', async () => {
    const rejected = operation({ status: 'rejected', response_code: 400 });
    const db = scripted(
      { match: /UPDATE anvatrix\.social_outbound_operations/, rows: [] },
      { match: /FROM anvatrix\.social_outbound_operations WHERE tenant_id=\$1 AND id=\$2/, rows: [rejected] },
    );
    await assert.rejects(
      () => socialOutbound.markSent({
        tenantId: rejected.tenant_id,
        operationId: rejected.id,
        responseCode: 201,
        responseBody: { sent: true },
        queryable: db,
      }),
      /social_outbound_operation_terminal/,
    );
    db.done();
  });
});
