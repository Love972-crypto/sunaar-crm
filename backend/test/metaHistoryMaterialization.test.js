'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const socialEventSweeper = require('../src/jobs/socialEventSweeper');

describe('historical inbox materialization guards', () => {
  it('creates history only, with zero CRM lead/unread side effects and a monotonic preview', async (t) => {
    const calls = [];
    let released = false;
    const client = {
      async query(sql, params = []) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        calls.push({ sql: statement, params });
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(statement)) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.includes('SELECT 1 FROM anvatrix.social_messages')) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.includes('FROM ( SELECT customer_id')) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.startsWith('INSERT INTO anvatrix.social_identities')) {
          return { rows: [{ id: 'identity-1', customer_id: null }], rowCount: 1 };
        }
        if (statement.startsWith('INSERT INTO anvatrix.social_threads')) {
          return { rows: [{ id: 'thread-1' }], rowCount: 1 };
        }
        if (statement.startsWith('INSERT INTO anvatrix.social_messages')) {
          return { rows: [{ id: 'message-1' }], rowCount: 1 };
        }
        return { rows: [], rowCount: 1 };
      },
      release() { released = true; },
    };
    t.mock.method(adminPool, 'connect', async () => client);

    const result = await socialEventSweeper.materialize({
      id: 'event-1',
      tenant_id: '11111111-1111-4111-8111-111111111111',
      connection_id: '22222222-2222-4222-8222-222222222222',
      platform: 'facebook',
      event_kind: 'message',
      external_event_id: 'MID-HISTORY-1',
      account_external_id: 'PAGE1',
      actor_external_id: 'PSID1',
      recipient_external_id: 'PAGE1',
      external_thread_key: 'dm:PSID1',
      occurred_at: '2026-07-10T10:00:00.000Z',
      payload: {
        platform: 'facebook',
        accountId: 'PAGE1',
        kind: 'message',
        messageType: 'text',
        channelKind: 'dm',
        direction: 'inbound',
        externalEventId: 'MID-HISTORY-1',
        threadKey: 'dm:PSID1',
        actorId: 'PSID1',
        recipientId: 'PAGE1',
        identityId: 'PSID1',
        actorName: 'Asha',
        body: 'Historical hello',
        occurredAt: '2026-07-10T10:00:00.000Z',
        messagingSurface: true,
        historyBackfill: true,
        createLead: false,
        incrementUnread: false,
        skipProfileEnrichment: true,
        context: { history_backfill: true },
        raw: { id: 'MID-HISTORY-1', ingested_via: 'history_backfill' },
      },
    });

    assert.equal(result.inserted, true);
    // Owner rule 22-Aug-2026: materialize() no longer creates leads at all, so the
    // result carries no createdLead flag (history backfill included).
    assert.equal(result.createdLead, undefined);
    assert.equal(released, true);
    assert.equal(calls.some((call) => call.sql.includes('INSERT INTO anvatrix.customers')), false);
    assert.equal(calls.some((call) => call.sql.includes('INSERT INTO anvatrix.customer_sources')), false);
    const messageInsert = calls.find((call) => (
      call.sql.startsWith('INSERT INTO anvatrix.social_messages')
    ));
    assert.ok(messageInsert);
    assert.match(messageInsert.sql, /tenant_id,connection_id,thread_id/);
    assert.match(messageInsert.sql,
      /ON CONFLICT \(tenant_id,platform,external_message_id\) DO NOTHING/);
    assert.equal(messageInsert.params[1], '22222222-2222-4222-8222-222222222222');
    const threadUpdate = calls.find((call) => call.sql.startsWith('UPDATE anvatrix.social_threads')
      && call.sql.includes('unread_count=unread_count'));
    assert.ok(threadUpdate);
    assert.equal(threadUpdate.params[2], 0);
    assert.match(threadUpdate.sql, /last_message_preview=CASE WHEN \$5 >= last_message_at/);
    assert.match(threadUpdate.sql, /last_message_at=GREATEST\(last_message_at,\$5\)/);
  });
});
