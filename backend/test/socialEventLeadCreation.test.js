'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const leadRouter = require('../src/services/leadRouter');
const socialEventSweeper = require('../src/jobs/socialEventSweeper');

const TENANT_ID = '10000000-0000-4000-8000-000000000001';
const CONNECTION_ID = '10000000-0000-4000-8000-000000000002';
const CUSTOMER_ID = '10000000-0000-4000-8000-000000000003';
const IDENTITY_ID = '10000000-0000-4000-8000-000000000004';
const THREAD_ID = '10000000-0000-4000-8000-000000000005';
const MESSAGE_ID = '10000000-0000-4000-8000-000000000006';

function event({ kind, externalId, identityId, messagingSurface, channelKind, messageType }) {
  return {
    id: `event-${externalId}`,
    tenant_id: TENANT_ID,
    connection_id: CONNECTION_ID,
    platform: 'instagram',
    event_kind: kind,
    external_event_id: externalId,
    account_external_id: 'ig-business-1',
    actor_external_id: identityId,
    recipient_external_id: 'ig-business-1',
    external_thread_key: `instagram:${channelKind}:${identityId}`,
    occurred_at: new Date('2026-07-11T10:00:00.000Z'),
    payload: {
      direction: 'inbound',
      identityId,
      actorId: identityId,
      recipientId: 'ig-business-1',
      actorName: 'Instagram Prospect',
      actorUsername: 'instagram.prospect',
      messagingSurface,
      createLead: true,
      channelKind,
      messageType,
      body: kind === 'comment' ? 'Public question' : 'Please contact me',
      raw: { fixture: externalId },
    },
  };
}

function fakeDb({ allowCustomerInsert, linkedCustomerId = null }) {
  const state = {
    calls: [],
    customerInsert: null,
    sourceInsert: null,
    identityCustomerUpdate: null,
    threadInsert: null,
    released: false,
  };
  const client = {
    async query(sql, params = []) {
      const text = String(sql).replace(/\s+/g, ' ').trim();
      state.calls.push({ text, params });
      if (text === 'BEGIN' || text === 'COMMIT' || text === 'ROLLBACK') return { rows: [] };
      if (text.includes('pg_advisory_xact_lock')) return { rows: [{}] };
      if (text.startsWith('SELECT 1 FROM anvatrix.social_messages')) return { rows: [] };
      if (text.includes('FROM anvatrix.social_identities')
          && text.includes('UNION ALL') && text.includes('anvatrix.customer_sources')) {
        return { rows: linkedCustomerId ? [{ customer_id: linkedCustomerId }] : [] };
      }
      if (text.includes('FROM anvatrix.tenant_subscriptions')) {
        return { rows: [{
          code: 'enterprise', limits: { max_leads: null }, features: {},
        }] };
      }
      if (text.startsWith('INSERT INTO anvatrix.customers')) {
        assert.equal(allowCustomerInsert, true, 'public comments must not auto-create CRM leads');
        state.customerInsert = { text, params };
        return { rows: [{ id: CUSTOMER_ID }], rowCount: 1 };
      }
      if (text.startsWith('INSERT INTO anvatrix.customer_sources')) {
        state.sourceInsert = { text, params };
        return { rows: [], rowCount: 1 };
      }
      if (text.startsWith('INSERT INTO anvatrix.social_identities')) {
        return { rows: [{ id: IDENTITY_ID, customer_id: null }], rowCount: 1 };
      }
      if (text.startsWith('UPDATE anvatrix.social_identities SET customer_id=')) {
        state.identityCustomerUpdate = { text, params };
        return { rows: [], rowCount: 1 };
      }
      if (text.startsWith('UPDATE anvatrix.social_threads SET customer_id=')) {
        return { rows: [], rowCount: 0 };
      }
      if (text.startsWith('INSERT INTO anvatrix.social_threads')) {
        state.threadInsert = { text, params };
        return { rows: [{ id: THREAD_ID }], rowCount: 1 };
      }
      if (text.startsWith('INSERT INTO anvatrix.social_messages')) {
        return { rows: [{ id: MESSAGE_ID }], rowCount: 1 };
      }
      if (text.startsWith('UPDATE anvatrix.social_threads')) return { rows: [], rowCount: 1 };
      if (text.startsWith('UPDATE anvatrix.social_inbound_events')) return { rows: [], rowCount: 1 };
      throw new Error(`unexpected social materializer query: ${text}`);
    },
    release() { state.released = true; },
  };
  return { state, client };
}

describe('socialEventSweeper Instagram lead acceptance', { concurrency: false }, () => {
  it('hydrates a username-only comment into a stable provider identity off the webhook path', async () => {
    const provisional = {
      id: 'event-comment-hydration',
      tenant_id: TENANT_ID,
      connection_id: CONNECTION_ID,
      platform: 'instagram',
      event_kind: 'comment',
      external_event_id: 'COMMENT1',
      account_external_id: 'ig-business-1',
      actor_external_id: null,
      recipient_external_id: 'ig-business-1',
      external_thread_key: 'comment:MEDIA1:provisional:comment:COMMENT1',
      payload: {
        direction: 'inbound',
        identityId: 'provisional:comment:COMMENT1',
        actorId: null,
        actorName: 'asha',
        actorUsername: 'asha',
        channelKind: 'comment',
        context: {
          actor_identity_provisional: true,
          actor_hydration_id: 'COMMENT1',
          thread_root: 'MEDIA1',
          reply_supported: true,
        },
      },
    };
    let fetchedWith = null;
    const hydrated = await socialEventSweeper.hydrateInstagramCommentActor(provisional, {
      resolveConnection: async (platform, accountId) => {
        assert.deepEqual([platform, accountId], ['instagram', 'ig-business-1']);
        return {
          tenantId: TENANT_ID,
          connectionId: CONNECTION_ID,
          externalAccountId: 'ig-business-1',
          status: 'active',
          pageToken: 'page-token',
        };
      },
      fetchCommentActor: async (commentId, pageToken) => {
        fetchedWith = [commentId, pageToken];
        return {
          commentId, actorId: 'IGSID1', username: 'asha', displayName: 'Asha Mehta',
        };
      },
    });

    assert.deepEqual(fetchedWith, ['COMMENT1', 'page-token']);
    assert.equal(hydrated.actor_external_id, 'IGSID1');
    assert.equal(hydrated.external_thread_key, 'comment:MEDIA1:IGSID1');
    assert.equal(hydrated.payload.identityId, 'IGSID1');
    assert.equal(hydrated.payload.actorId, 'IGSID1');
    assert.equal(hydrated.payload.actorName, 'Asha Mehta');
    assert.equal(hydrated.payload.context.actor_identity_provisional, false);
    assert.equal(hydrated.payload.context.actor_hydrated_from_comment, true);
    assert.equal(provisional.payload.context.actor_identity_provisional, true);
  });

  // Owner rule 22-Aug-2026: DMs/comments/mentions live in the Social Inbox ONLY — a lead
  // is never auto-created from them (only Lead Ads submissions create leads, and the inbox
  // "Add as lead"/link flow promotes a person manually). Even a stale createLead:true flag
  // in an old queued payload must be ignored.
  it('an inbound Instagram DM never auto-creates a CRM lead', async (t) => {
    const db = fakeDb({ allowCustomerInsert: false });
    let routeCalls = 0;
    t.mock.method(adminPool, 'connect', async () => db.client);
    t.mock.method(leadRouter, 'assignLead', async () => {
      routeCalls += 1;
      throw new Error('an inbound DM must not enter lead routing');
    });

    const result = await socialEventSweeper.materialize(event({
      kind: 'message',
      externalId: 'ig-dm-first-1',
      identityId: 'igsid-dm-1',
      messagingSurface: true,
      channelKind: 'dm',
      messageType: 'text',
    }));

    assert.equal(result.inserted, true);
    assert.equal(result.createdLead, undefined);
    assert.equal(db.state.customerInsert, null);
    assert.equal(db.state.sourceInsert, null);
    assert.equal(db.state.identityCustomerUpdate, null);
    assert.equal(db.state.threadInsert.params[3], IDENTITY_ID);
    assert.equal(db.state.threadInsert.params[4], null);
    assert.equal(routeCalls, 0);
    assert.equal(db.state.released, true);
  });

  it('a DM from an already-linked person still links the thread to that customer', async (t) => {
    const db = fakeDb({ allowCustomerInsert: false, linkedCustomerId: CUSTOMER_ID });
    let routeCalls = 0;
    t.mock.method(adminPool, 'connect', async () => db.client);
    t.mock.method(leadRouter, 'assignLead', async () => {
      routeCalls += 1;
      throw new Error('a linked customer must not enter lead routing');
    });

    const result = await socialEventSweeper.materialize(event({
      kind: 'message',
      externalId: 'ig-dm-linked-1',
      identityId: 'igsid-dm-linked-1',
      messagingSurface: true,
      channelKind: 'dm',
      messageType: 'text',
    }));

    assert.equal(result.inserted, true);
    // Linking to an EXISTING customer is preserved — only creation is gone.
    assert.equal(db.state.customerInsert, null);
    assert.deepEqual(db.state.identityCustomerUpdate.params, [
      TENANT_ID, IDENTITY_ID, CUSTOMER_ID,
    ]);
    assert.equal(db.state.threadInsert.params[4], CUSTOMER_ID);
    assert.equal(routeCalls, 0);
    assert.equal(db.state.released, true);
  });

  it('materializes a public Instagram comment without auto-creating a CRM lead', async (t) => {
    const db = fakeDb({ allowCustomerInsert: false });
    let routeCalls = 0;
    t.mock.method(adminPool, 'connect', async () => db.client);
    t.mock.method(leadRouter, 'assignLead', async () => {
      routeCalls += 1;
      throw new Error('public comment must not enter lead routing');
    });

    const result = await socialEventSweeper.materialize(event({
      kind: 'comment',
      externalId: 'ig-comment-public-1',
      identityId: 'igsid-comment-1',
      messagingSurface: false,
      channelKind: 'comment',
      messageType: 'comment',
    }));

    assert.equal(result.createdLead, undefined);
    assert.equal(db.state.customerInsert, null);
    assert.equal(db.state.sourceInsert, null);
    assert.equal(db.state.identityCustomerUpdate, null);
    assert.equal(db.state.threadInsert.params[4], null);
    assert.equal(routeCalls, 0);
    assert.equal(db.state.released, true);
  });
});
