'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const history = require('../src/services/metaHistoryBackfill');
const metaGraph = require('../src/services/metaGraph');
const channelConnections = require('../src/services/channelConnections');

const NOW = new Date('2026-07-11T12:00:00.000Z');
const TENANT = '11111111-1111-4111-8111-111111111111';
const CONNECTION = '22222222-2222-4222-8222-222222222222';

function claimedState(platform = 'facebook', accountId = 'PAGE1') {
  return {
    ...history.initialState({
      platform,
      accountId,
      facebookPageId: 'PAGE1',
      now: NOW,
    }),
    status: 'running',
    lease_owner: 'worker-1',
    lease_until: '2026-07-11T12:02:00.000Z',
    started_at: NOW.toISOString(),
  };
}

function claim(state, platform = 'facebook', accountId = 'PAGE1') {
  return {
    id: CONNECTION,
    tenantId: TENANT,
    platform,
    accountId,
    owner: 'worker-1',
    state,
  };
}

function stateClient({ insertRowCount = 1 } = {}) {
  const calls = [];
  let storedState = null;
  let queuedEvent = null;
  return {
    calls,
    get state() { return storedState; },
    get event() { return queuedEvent; },
    async query(sql, params = []) {
      const statement = String(sql).replace(/\s+/g, ' ').trim();
      calls.push({ sql: statement, params });
      if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(statement)) {
        return { rows: [], rowCount: 0 };
      }
      if (statement.startsWith('INSERT INTO anvatrix.social_inbound_events')) {
        queuedEvent = JSON.parse(params[10]);
        return { rows: [], rowCount: insertRowCount };
      }
      if (statement.startsWith('UPDATE anvatrix.channel_connections')
          && statement.includes("'{history_backfill}'")) {
        storedState = JSON.parse(params[2]);
        return { rows: [], rowCount: 1 };
      }
      if (statement.startsWith('UPDATE anvatrix.channel_connections')) {
        return { rows: [], rowCount: 1 };
      }
      throw new Error(`unexpected query: ${statement}`);
    },
  };
}

function context(platform = 'facebook') {
  return {
    pageId: 'PAGE1',
    pageToken: 'secret-page-token',
    platform,
  };
}

describe('Meta history durable scheduling and public status', () => {
  it('preserves a completed same-account import but resets a repaired blocked import', () => {
    const complete = {
      ...claimedState(), status: 'complete', completed_at: NOW.toISOString(),
      messages_enqueued: 7,
    };
    assert.equal(history.stateForSchedule(complete, {
      platform: 'facebook', accountId: 'PAGE1', facebookPageId: 'PAGE1', now: NOW,
    }), complete);

    const reset = history.stateForSchedule({ ...complete, status: 'blocked_token' }, {
      platform: 'facebook', accountId: 'PAGE1', facebookPageId: 'PAGE1', now: NOW,
    });
    assert.equal(reset.status, 'scheduled');
    assert.equal(reset.messages_enqueued, 0);
    assert.equal(reset.facebook_page_id, 'PAGE1');

    const switchedHost = history.stateForSchedule(complete, {
      platform: 'instagram', accountId: 'PAGE1', facebookPageId: 'PAGE1',
      authVariant: 'instagram_business', now: NOW,
    });
    assert.equal(switchedHost.status, 'scheduled');
    assert.equal(switchedHost.instagram_auth_variant, 'instagram_business');
    assert.equal(switchedHost.conversation_after, null);
  });

  it('publishes only safe summary fields, never leases, cursors, pending ids, or Meta references', () => {
    const summary = history.publicStatus({
      ...claimedState(),
      status: 'retry',
      messages_enqueued: 9,
      messages_skipped: 2,
      last_error_code: 'provider_transient',
      conversation_after: 'opaque-cursor',
      pending_messages: [{ id: 'SECRET-MID' }],
      meta_user_ref: 'secret-ref',
    });
    assert.deepEqual(summary, {
      status: 'retry', messages_enqueued: 9, messages_skipped: 2,
      completed_at: null, blocker: 'provider_transient',
    });
  });

  it('schedules with jsonb_set so unrelated capabilities survive', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (String(sql).includes('SELECT id,capabilities')) {
          return { rows: [{ id: CONNECTION, capabilities: {
            meta_user_ref: 'kept', messages: true,
          } }] };
        }
        return { rows: [], rowCount: 1 };
      },
    };
    const result = await history.scheduleConnection({
      tenantId: TENANT,
      platform: 'instagram',
      accountId: 'IG1',
      facebookPageId: 'PAGE1',
      ready: true,
      queryable,
      now: NOW,
    });
    assert.equal(result.scheduled, true);
    assert.match(calls[1].sql, /jsonb_set\(COALESCE\(capabilities/);
    const state = JSON.parse(calls[1].params[1]);
    assert.equal(state.platform, 'instagram');
    assert.equal(state.facebook_page_id, 'PAGE1');
  });

  it('claims with a cross-replica row lease and SKIP LOCKED', async () => {
    let call;
    const queryable = {
      async query(sql, params) {
        call = { sql: String(sql), params };
        return { rows: [{
          id: CONNECTION,
          tenant_id: TENANT,
          platform: 'facebook',
          external_account_id: 'PAGE1',
          history_backfill: claimedState(),
        }] };
      },
    };
    const result = await history.claimOne({
      tenantId: TENANT, queryable, now: NOW, owner: 'worker-fixed',
    });
    assert.match(call.sql, /FOR UPDATE SKIP LOCKED/);
    assert.match(call.sql, /lease_until/);
    assert.match(call.sql, /c\.status='active'/);
    assert.match(call.sql, /history_backfill,instagram_auth_variant/);
    assert.match(call.sql, /history_backfill,account_external_id/);
    assert.match(call.sql, /history_backfill,facebook_page_id/);
    assert.match(
      call.sql,
      /'started_at',COALESCE\(\s*c\.capabilities#>>'\{history_backfill,started_at\}',\$4::text\s*\)/,
      'the JSON text fallback must not reuse the timestamptz-typed $2 placeholder',
    );
    assert.match(call.sql, /c\.tenant_id=\$5/);
    assert.doesNotMatch(call.sql, /token_expired/);
    assert.equal(call.params[0], 'worker-fixed');
    assert.equal(call.params[1], NOW.toISOString());
    assert.equal(call.params[3], NOW.toISOString());
    assert.equal(call.params[4], TENANT);
    assert.equal(result.owner, 'worker-fixed');
    assert.equal(result.tenantId, TENANT);
  });

  it('uses the linked Page stored on the Instagram connection itself', () => {
    const state = claimedState('instagram', 'IG1');
    const igClaim = claim(state, 'instagram', 'IG1');
    const ready = {
      scopes: [
        'instagram_basic', 'instagram_manage_messages',
        'pages_manage_metadata', 'pages_read_engagement',
      ],
      subscribed_fields: ['messages'],
      capabilities: { page_tasks: ['MESSAGING'], facebook_page_id: 'PAGE1' },
    };
    assert.equal(history.connectionReady(ready, igClaim), true);
    assert.equal(history.connectionReady({
      ...ready,
      capabilities: { ...ready.capabilities, facebook_page_id: 'OTHER-PAGE' },
    }, igClaim), false);
    assert.equal(history.connectionReady({ ...ready, facebook_status: 'revoked' }, igClaim), true,
      'an unrelated Facebook row cannot block Instagram history');
  });

  it('schedules and validates direct Instagram history without Page capabilities', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (String(sql).includes('SELECT id,capabilities')) {
          return { rows: [{ id: CONNECTION, capabilities: {
            instagram_auth_variant: 'instagram_business',
          } }] };
        }
        return { rows: [], rowCount: 1 };
      },
    };
    const scheduled = await history.scheduleConnection({
      tenantId: TENANT,
      platform: 'instagram',
      accountId: 'IG1',
      facebookPageId: null,
      authVariant: 'instagram_business',
      ready: true,
      queryable,
      now: NOW,
    });
    assert.equal(scheduled.scheduled, true);
    const state = JSON.parse(calls[1].params[1]);
    assert.equal(state.instagram_auth_variant, 'instagram_business');
    assert.equal(state.facebook_page_id, 'IG1');
    assert.equal(history.connectionReady({
      scopes: ['instagram_business_basic', 'instagram_business_manage_messages'],
      subscribed_fields: ['comments', 'messages'],
      capabilities: { instagram_auth_variant: 'instagram_business' },
    }, claim(state, 'instagram', 'IG1')), true);
  });

  it('rejects a Page-host cursor before resolving a token for direct Instagram', async (t) => {
    const staleState = claimedState('instagram', 'IG1');
    const staleClaim = claim(staleState, 'instagram', 'IG1');
    const directRow = {
      id: CONNECTION,
      tenant_id: TENANT,
      platform: 'instagram',
      external_account_id: 'IG1',
      status: 'active',
      scopes: ['instagram_business_basic', 'instagram_business_manage_messages'],
      subscribed_fields: ['comments', 'messages'],
      capabilities: {
        instagram_auth_variant: 'instagram_business',
        history_backfill: staleState,
      },
    };
    assert.equal(history.connectionReady(directRow, staleClaim), false);

    let tokenResolutions = 0;
    t.mock.method(channelConnections, 'resolveByAccount', async () => {
      tokenResolutions += 1;
      return { pageToken: 'must-not-be-read' };
    });
    const loaded = await history.loadActiveContext({
      query: async () => ({ rows: [directRow] }),
    }, staleClaim);
    assert.equal(loaded, null);
    assert.equal(tokenResolutions, 0,
      'a stale host cursor must be rejected before token resolution or any provider call');
  });

  it('repairs a missed OAuth schedule without making a provider call', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (String(sql).includes('SELECT c.id,c.tenant_id')) {
          return { rows: [
            {
              id: 'unready', tenant_id: TENANT, platform: 'facebook',
              external_account_id: 'PAGE0', fb_page_id: 'PAGE0',
              scopes: [], subscribed_fields: [], capabilities: {},
            },
            {
              id: CONNECTION, tenant_id: TENANT, platform: 'facebook',
              external_account_id: 'PAGE1', fb_page_id: 'PAGE1',
              scopes: ['pages_manage_metadata', 'pages_read_engagement', 'pages_messaging'],
              subscribed_fields: ['messages'],
              capabilities: { meta_user_ref: 'preserved', page_tasks: ['MESSAGING', 'MODERATE'] },
            },
          ] };
        }
        return { rows: [], rowCount: 1 };
      },
    };
    const result = await history.repairMissingSchedule({
      tenantId: TENANT, queryable, now: NOW,
    });
    assert.deepEqual(result, { repaired: true, connectionId: CONNECTION });
    assert.equal(calls.length, 2, 'repair is one bounded scan plus one conditional DB update');
    assert.match(calls[0].sql, /history_backfill,instagram_auth_variant/);
    assert.match(calls[0].sql, /account_external_id/);
    assert.match(calls[1].sql, /COALESCE\(capabilities->'history_backfill','null'::jsonb\)=\$3::jsonb/);
    const state = JSON.parse(calls[1].params[1]);
    assert.equal(state.status, 'scheduled');
    assert.equal(state.facebook_page_id, 'PAGE1');
    assert.equal(calls[1].params[2], 'null');
  });

  it('repairs a stale Page-host cursor after the connection switches to direct Instagram', async () => {
    const legacyState = {
      ...history.initialState({
        platform: 'instagram', accountId: 'IG1', facebookPageId: 'PAGE1', now: NOW,
      }),
      status: 'complete',
      completed_at: NOW.toISOString(),
      conversation_after: 'legacy-page-cursor',
    };
    const calls = [];
    const queryable = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (String(sql).includes('SELECT c.id,c.tenant_id')) {
          return { rows: [{
            id: CONNECTION,
            tenant_id: TENANT,
            platform: 'instagram',
            external_account_id: 'IG1',
            scopes: ['instagram_business_basic', 'instagram_business_manage_messages'],
            subscribed_fields: ['comments', 'messages'],
            capabilities: {
              instagram_auth_variant: 'instagram_business',
              history_backfill: legacyState,
            },
          }] };
        }
        return { rows: [], rowCount: 1 };
      },
    };

    const result = await history.repairMissingSchedule({ queryable, now: NOW });
    assert.deepEqual(result, { repaired: true, connectionId: CONNECTION });
    const repaired = JSON.parse(calls[1].params[1]);
    assert.equal(repaired.status, 'scheduled');
    assert.equal(repaired.instagram_auth_variant, 'instagram_business');
    assert.equal(repaired.facebook_page_id, 'IG1');
    assert.equal(repaired.conversation_after, null);
    assert.deepEqual(JSON.parse(calls[1].params[2]), legacyState,
      'the repair compare-and-set is fenced to the stale state it inspected');
  });

  it('leaves matching durable failure and operator-blocked states parked', async () => {
    let scanSql = '';
    const queryable = {
      async query(sql) {
        scanSql = String(sql);
        return { rows: [], rowCount: 0 };
      },
    };

    assert.deepEqual(
      await history.repairMissingSchedule({ queryable, now: NOW }),
      { repaired: false },
    );
    assert.match(scanSql, /'failed','blocked_token','blocked_permission'/,
      'the repair sweep must not silently retry terminal or operator-blocked work');
  });

  it('repairs Instagram independently of any Facebook connection generation', async () => {
    let updates = 0;
    const queryable = {
      async query(sql) {
        if (String(sql).includes('SELECT c.id,c.tenant_id')) {
          return { rows: [{
            id: CONNECTION,
            tenant_id: TENANT,
            platform: 'instagram',
            external_account_id: 'IG1',
            scopes: [
              'instagram_basic', 'instagram_manage_messages',
              'pages_manage_metadata', 'pages_read_engagement',
            ],
            subscribed_fields: ['messages'],
            capabilities: { page_tasks: ['MESSAGING'], facebook_page_id: 'OLD-PAGE' },
          }] };
        }
        updates += 1;
        return { rows: [], rowCount: 1 };
      },
    };
    const result = await history.repairMissingSchedule({ queryable, now: NOW });
    assert.deepEqual(result, { repaired: true, connectionId: CONNECTION });
    assert.equal(updates, 1);
  });
});

describe('Meta history worker session-lock cleanup', () => {
  it('destroys the checked-out client when unlock proves session ownership was lost', async () => {
    let releaseError = null;
    const client = {
      async query(sql) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: false }], rowCount: 1 };
        }
        if (statement.includes('pg_try_advisory_lock')) {
          return { rows: [{ locked: true }], rowCount: 1 };
        }
        if (statement.startsWith('SELECT c.id,c.tenant_id,c.platform,c.external_account_id,c.status')) {
          return { rows: [], rowCount: 0 };
        }
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(statement)) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.startsWith('UPDATE anvatrix.channel_connections')) {
          return { rows: [], rowCount: 1 };
        }
        throw new Error(`unexpected client query: ${statement}`);
      },
      release(error) { releaseError = error || null; },
    };
    const queryPool = {
      async query(sql, params = []) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.startsWith('SELECT c.id,c.tenant_id,c.platform')) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.startsWith('WITH candidate AS')) {
          return {
            rows: [{
              id: CONNECTION,
              tenant_id: TENANT,
              platform: 'facebook',
              external_account_id: 'PAGE1',
              history_backfill: {
                ...claimedState(),
                lease_owner: params[0],
              },
            }],
            rowCount: 1,
          };
        }
        throw new Error(`unexpected pool query: ${statement}`);
      },
    };
    const sessionPool = { async connect() { return client; } };
    let failure = null;

    await assert.rejects(
      history.processOne({ queryPool, sessionPool, now: () => NOW }),
      (error) => {
        failure = error;
        return error && error.code === 'meta_advisory_unlock_not_owned';
      },
    );

    assert.equal(releaseError, failure);
  });
});

describe('Meta historical message mapping', () => {
  it('maps a Facebook inbound PSID to the webhook-compatible dm thread without lead/unread flags', () => {
    const event = history.mapHistoricalMessage({
      claim: claim(claimedState()),
      context: context(),
      conversationId: 'THREAD1',
      participants: [{ id: 'PAGE1' }, { id: 'PSID1', name: 'Asha' }],
      message: {
        id: 'MID1', created_time: '2026-07-11T11:00:00+0000',
        from: { id: 'PSID1', name: 'Asha' }, to: { data: [{ id: 'PAGE1' }] },
        message: 'Hello',
      },
    });
    assert.equal(event.direction, 'inbound');
    assert.equal(event.identityId, 'PSID1');
    assert.equal(event.threadKey, 'dm:PSID1');
    assert.equal(event.accountId, 'PAGE1');
    assert.equal(event.createLead, false);
    assert.equal(event.incrementUnread, false);
    assert.equal(event.skipProfileEnrichment, true);
    assert.equal(event.raw.ingested_via, 'history_backfill');
  });

  it('uses the IG business id for direction/routing while the fetch context remains the Page id', () => {
    const state = claimedState('instagram', 'IG1');
    const event = history.mapHistoricalMessage({
      claim: claim(state, 'instagram', 'IG1'),
      context: context('instagram'),
      conversationId: 'IGTHREAD1',
      participants: [{ id: 'IG1' }, { id: 'IGSID1', username: 'ravi' }],
      message: {
        id: 'IGMID1', created_time: '2026-07-11T11:00:00+0000',
        from: { id: 'IG1', username: 'brand' },
        to: { data: [{ id: 'IGSID1', username: 'ravi' }] },
        attachments: { data: [{
          type: 'image', image_data: { url: 'https://cdn.example/image.jpg' }, title: 'Photo',
        }] },
        reply_to: { mid: 'OLDER1', story: { id: 'STORY1' } },
      },
    });
    assert.equal(event.direction, 'outbound');
    assert.equal(event.accountId, 'IG1');
    assert.equal(event.identityId, 'IGSID1');
    assert.equal(event.threadKey, 'dm:IGSID1');
    assert.equal(event.messageType, 'story_reply');
    assert.equal(event.parentExternalId, 'OLDER1');
    assert.deepEqual(event.media, [{
      type: 'image', url: 'https://cdn.example/image.jpg', title: 'Photo',
    }]);
  });

  it('rejects an ambiguous/self-only record instead of creating a Page identity', () => {
    const event = history.mapHistoricalMessage({
      claim: claim(claimedState()),
      context: context(),
      conversationId: 'THREAD1',
      participants: [{ id: 'PAGE1' }],
      message: {
        id: 'MID1', created_time: '2026-07-11T11:00:00+0000',
        from: { id: 'PAGE1' }, to: { data: [{ id: 'PAGE1' }] },
      },
    });
    assert.equal(event, null);
  });
});

describe('Meta history one-call state machine', () => {
  it('uses one provider call per tick and durably advances conversation, index, then details', async () => {
    let state = claimedState();
    let client = stateClient();
    const providerCalls = [];
    await history.runStep(client, claim(state), context(), {
      fetchConversationPage: async () => {
        providerCalls.push('conversation');
        return {
          conversations: [{ id: 'THREAD1', updated_time: '2026-07-11T11:30:00Z' }],
          after: null, hasNext: false, usage: {},
        };
      },
      fetchConversationMessages: async () => { throw new Error('same tick index call'); },
      fetchMessageDetails: async () => { throw new Error('same tick detail call'); },
    }, NOW);
    assert.deepEqual(providerCalls, ['conversation']);
    assert.equal(client.state.phase, 'message_index');

    state = { ...client.state, status: 'running', lease_owner: 'worker-1' };
    client = stateClient();
    await history.runStep(client, claim(state), context(), {
      fetchConversationPage: async () => { throw new Error('wrong phase'); },
      fetchConversationMessages: async () => {
        providerCalls.push('index');
        return {
          messages: [
            { id: 'NEW', created_time: '2026-07-11T11:20:00Z' },
            { id: 'OLD', created_time: '2026-07-11T11:10:00Z' },
          ],
          participants: [{ id: 'PAGE1' }, { id: 'PSID1', name: 'Asha' }],
          usage: {},
        };
      },
      fetchMessageDetails: async () => { throw new Error('same tick detail call'); },
    }, NOW);
    assert.deepEqual(providerCalls, ['conversation', 'index']);
    assert.deepEqual(client.state.pending_messages.map((item) => item.id), ['OLD', 'NEW']);

    state = { ...client.state, status: 'running', lease_owner: 'worker-1' };
    client = stateClient();
    await history.runStep(client, claim(state), context(), {
      fetchMessageDetails: async ({ messageId }) => {
        providerCalls.push(`detail:${messageId}`);
        return {
          message: {
            id: messageId, created_time: '2026-07-11T11:10:00Z',
            from: { id: 'PSID1', name: 'Asha' }, to: { data: [{ id: 'PAGE1' }] },
            message: 'Old first',
          },
          usage: {},
        };
      },
    }, NOW);
    assert.deepEqual(providerCalls, ['conversation', 'index', 'detail:OLD']);
    assert.equal(client.event.externalEventId, 'OLD');
    assert.equal(client.event.createLead, false);
    assert.ok(client.calls.some((item) => (
      item.sql.startsWith('INSERT INTO anvatrix.social_inbound_events')
        && item.sql.includes('ON CONFLICT (tenant_id,platform,external_event_id) DO NOTHING')
    )));
    assert.equal(client.state.pending_index, 1);
    assert.equal(client.state.messages_enqueued, 1);

    state = { ...client.state, status: 'running', lease_owner: 'worker-1' };
    client = stateClient();
    await history.runStep(client, claim(state), context(), {
      fetchMessageDetails: async ({ messageId }) => {
        providerCalls.push(`detail:${messageId}`);
        return {
          message: {
            id: messageId, created_time: '2026-07-11T11:20:00Z',
            from: { id: 'PAGE1' }, to: { data: [{ id: 'PSID1' }] }, message: 'Newest',
          }, usage: {},
        };
      },
    }, NOW);
    assert.deepEqual(providerCalls, ['conversation', 'index', 'detail:OLD', 'detail:NEW']);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.messages_enqueued, 2);
    assert.equal(client.state.completion_reason, 'edge_exhausted');
  });

  it('fails closed on a repeated provider cursor', async () => {
    const state = { ...claimedState(), conversation_after: 'same' };
    const client = stateClient();
    const result = await history.runStep(client, claim(state), context(), {
      fetchConversationPage: async () => ({
        conversations: [{ id: 'THREAD1', updated_time: '2026-07-11T11:30:00Z' }],
        after: 'same', hasNext: true, usage: {},
      }),
    }, NOW);
    assert.equal(result, 'error');
    assert.equal(client.state.status, 'failed');
    assert.equal(client.state.last_error_code, 'cursor_stalled');
  });

  it('terminal-completes at the cutoff even when Meta advertises older pages', async () => {
    const client = stateClient();
    let calls = 0;
    await history.runStep(client, claim(claimedState()), context(), {
      fetchConversationPage: async () => {
        calls += 1;
        return {
          conversations: [{ id: 'TOO-OLD', updated_time: '2026-05-01T10:00:00Z' }],
          after: 'older-cursor', hasNext: true, usage: {},
        };
      },
    }, NOW);
    assert.equal(calls, 1);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.phase, 'complete');
    assert.equal(client.state.completion_reason, 'cutoff_reached');
    assert.equal(client.state.next_attempt_at, null);
    assert.equal(client.state.conversation_after, null);
  });

  it('never rewrites an edge-exhausted terminal state to retry on high usage', async () => {
    const usage = { 'x-app-usage': { call_count: 99 } };
    let client = stateClient();
    await history.runStep(client, claim(claimedState()), context(), {
      fetchConversationPage: async () => ({
        conversations: [], after: null, hasNext: false, usage,
      }),
    }, NOW);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.phase, 'complete');
    assert.equal(client.state.next_attempt_at, null);

    const detailState = {
      ...claimedState(),
      phase: 'message_detail',
      current_conversation_id: 'FINAL-THREAD',
      current_has_next: false,
      participants: [{ id: 'PAGE1' }, { id: 'PSID1' }],
      pending_messages: [{ id: 'FINAL-MID', created_time: '2026-07-11T11:00:00Z' }],
      pending_index: 0,
    };
    client = stateClient();
    await history.runStep(client, claim(detailState), context(), {
      fetchMessageDetails: async () => ({
        message: {
          id: 'FINAL-MID', created_time: '2026-07-11T11:00:00Z',
          from: { id: 'PSID1' }, to: { data: [{ id: 'PAGE1' }] }, message: 'final',
        },
        usage,
      }),
    }, NOW);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.phase, 'complete');
    assert.equal(client.state.next_attempt_at, null);
  });

  it('absorbs a live-webhook/history race on the original Meta message id', async () => {
    const state = {
      ...claimedState(),
      phase: 'message_detail',
      current_conversation_id: 'THREAD1',
      current_has_next: false,
      participants: [{ id: 'PAGE1' }, { id: 'PSID1' }],
      pending_messages: [{ id: 'SAME-MID', created_time: '2026-07-11T11:00:00Z' }],
      pending_index: 0,
    };
    const client = stateClient({ insertRowCount: 0 });
    await history.runStep(client, claim(state), context(), {
      fetchMessageDetails: async () => ({
        message: {
          id: 'SAME-MID', created_time: '2026-07-11T11:00:00Z',
          from: { id: 'PSID1' }, to: { data: [{ id: 'PAGE1' }] }, message: 'same',
        }, usage: {},
      }),
    }, NOW);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.messages_seen, 1);
    assert.equal(client.state.messages_enqueued, 0);
    assert.equal(client.state.messages_skipped, 0);
  });

  it('stops at immutable conversation/message ceilings without another provider call', async () => {
    const state = { ...claimedState(), conversations_seen: history.HARD_MAX_CONVERSATIONS };
    const client = stateClient();
    let providerCalled = false;
    await history.runStep(client, claim(state), context(), {
      fetchConversationPage: async () => { providerCalled = true; throw new Error('over cap'); },
    }, NOW);
    assert.equal(providerCalled, false);
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.completion_reason, 'bounded_cap');

    const messageState = {
      ...claimedState(),
      phase: 'message_detail',
      messages_seen: history.HARD_MAX_MESSAGES,
      pending_messages: [{ id: 'EXTRA' }],
    };
    const messageClient = stateClient();
    await history.runStep(messageClient, claim(messageState), context(), {
      fetchMessageDetails: async () => { providerCalled = true; throw new Error('over cap'); },
    }, NOW);
    assert.equal(providerCalled, false);
    assert.equal(messageClient.state.status, 'complete');
  });

  it('pauses when Meta usage headers approach exhaustion', () => {
    assert.equal(history.usageDelayMs({ 'x-app-usage': { call_count: 80 } }), 15 * 60 * 1000);
    assert.equal(history.usageDelayMs({
      'x-business-use-case-usage': { page: [{ estimated_time_to_regain_access: 3 }] },
    }), 3 * 60 * 1000);
  });
});

describe('Meta history recovery classification', () => {
  it('blocks a dead token without hammering Graph', async () => {
    const client = stateClient();
    let mutation;
    await history.handleFailure(
      client,
      claim(claimedState()),
      new metaGraph.GraphError('dead', { status: 401, code: 190 }),
      NOW,
      {
        connection: { tokenGeneration: 'history-token-generation' },
        markStatusByAccount: async (...args) => {
          mutation = args;
          await args[4].afterUpdate(client);
          return { ok: true, stale: false };
        },
      },
    );
    assert.equal(client.state.status, 'blocked_token');
    assert.equal(client.state.last_error_code, 'token_expired');
    assert.deepEqual(mutation.slice(0, 4), [
      'facebook', 'PAGE1', 'token_expired', 'history_backfill_token_expired',
    ]);
    assert.equal(mutation[4].tenantId, TENANT);
    assert.equal(mutation[4].connectionId, CONNECTION);
    assert.equal(mutation[4].tokenGeneration, 'history-token-generation');
  });

  it('retries instead of parking history when code 190 belongs to a stale token', async () => {
    const client = stateClient();
    await history.handleFailure(
      client,
      claim(claimedState()),
      new metaGraph.GraphError('stale dead token', { status: 401, code: 190 }),
      NOW,
      {
        connection: { tokenGeneration: 'old-history-token-generation' },
        markStatusByAccount: async () => ({ ok: false, stale: true }),
      },
    );
    assert.equal(client.state.status, 'retry');
    assert.equal(client.state.last_error_code, 'provider_transient');
    assert.equal(client.state.next_attempt_at, '2026-07-11T12:01:00.000Z');
  });

  it('blocks a missing permission and exhausts bounded transient retries', async () => {
    let client = stateClient();
    await history.handleFailure(
      client,
      claim(claimedState()),
      new metaGraph.GraphError('denied', { status: 400, code: 10 }),
      NOW,
    );
    assert.equal(client.state.status, 'blocked_permission');
    assert.equal(client.state.last_error_code, 'permission_missing');

    client = stateClient();
    await history.handleFailure(
      client,
      claim({ ...claimedState(), attempts: 7 }),
      new metaGraph.GraphError('upstream', { status: 503, isTransient: true }),
      NOW,
    );
    assert.equal(client.state.status, 'failed');
    assert.equal(client.state.last_error_code, 'retry_exhausted');
  });

  it('advances past a permanently unavailable old detail', async () => {
    const state = {
      ...claimedState(),
      phase: 'message_detail',
      current_conversation_id: 'THREAD1',
      current_has_next: false,
      pending_messages: [{ id: 'OLD', created_time: '2026-07-11T11:00:00Z' }],
      pending_index: 0,
    };
    const client = stateClient();
    const result = await history.handleFailure(
      client,
      claim(state),
      new metaGraph.GraphError('deleted', { status: 400, code: 100 }),
      NOW,
    );
    assert.equal(result, 'handled');
    assert.equal(client.state.status, 'complete');
    assert.equal(client.state.messages_skipped, 1);
  });
});
