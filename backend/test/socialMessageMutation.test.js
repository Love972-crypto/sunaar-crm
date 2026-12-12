'use strict';
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const socialEventSweeper = require('../src/jobs/socialEventSweeper');

function clientWithTarget(rawPayload = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params = []) {
      calls.push({ sql, params });
      if (sql.includes('SELECT id,thread_id,occurred_at,raw_payload')) {
        return {
          rows: [{
            id: 'message-row',
            thread_id: 'thread-1',
            occurred_at: '2026-07-11T12:00:00.000Z',
            raw_payload: rawPayload,
          }],
        };
      }
      return { rows: [], rowCount: 1 };
    },
  };
}

const event = {
  id: 'event-1',
  tenant_id: 'tenant-1',
  platform: 'instagram',
  occurred_at: '2026-07-11T12:05:00.000Z',
  attempts: 1,
};

describe('social message mutations', () => {
  it('applies an edit in place without inserting or incrementing unread', async () => {
    const client = clientWithTarget({});
    const result = await socialEventSweeper.applyMessageMutation(client, event, {
      messageMutation: 'edit',
      mutationTargetId: 'MESSAGE1',
      mutationVersion: 2,
      body: 'Edited text',
      raw: { message_edit: { mid: 'MESSAGE1', text: 'Edited text', num_edit: 2 } },
    });

    assert.deepEqual(result, { changed: true });
    const update = client.calls.find((call) => call.sql.includes('SET body=$4'));
    assert.ok(update);
    assert.equal(update.params[3], 'Edited text');
    assert.ok(!client.calls.some((call) => /unread_count\s*=/.test(call.sql)));
    assert.ok(client.calls.some((call) => call.sql.includes("status='processed'")));
  });

  it('erases deleted content and media while retaining a tombstone', async () => {
    const client = clientWithTarget({ message: { text: 'private old text' } });
    const result = await socialEventSweeper.applyMessageMutation(client, event, {
      messageMutation: 'delete',
      mutationTargetId: 'MESSAGE1',
      raw: { message: { mid: 'MESSAGE1', is_deleted: true } },
    });

    assert.deepEqual(result, { changed: true });
    const update = client.calls.find((call) => call.sql.includes("body=NULL,media='[]'::jsonb"));
    assert.ok(update);
    const stored = JSON.parse(update.params[3]);
    assert.equal(stored.is_deleted, true);
    assert.ok(!JSON.stringify(stored).includes('private old text'));
    const thread = client.calls.find((call) => call.sql.includes('last_message_preview=$4'));
    assert.equal(thread.params[3], 'Message deleted');
  });

  it('ignores an older edit without regressing the visible message', async () => {
    const client = clientWithTarget({ is_edited: true, edit_count: 3 });
    const result = await socialEventSweeper.applyMessageMutation(client, event, {
      messageMutation: 'edit',
      mutationTargetId: 'MESSAGE1',
      mutationVersion: 2,
      body: 'Old edit',
      raw: {},
    });

    assert.deepEqual(result, { changed: false });
    assert.ok(!client.calls.some((call) => call.sql.includes('SET body=$4')));
    assert.ok(client.calls.some((call) => call.sql.includes("status='processed'")));
  });

  it('keeps an out-of-order mutation retryable until its original arrives', async () => {
    const client = {
      async query(sql) {
        if (sql.includes('SELECT id,thread_id,occurred_at,raw_payload')) return { rows: [] };
        return { rows: [], rowCount: 0 };
      },
    };
    await assert.rejects(
      () => socialEventSweeper.applyMessageMutation(client, { ...event, attempts: 1 }, {
        messageMutation: 'delete', mutationTargetId: 'MISSING', raw: {},
      }),
      /target not materialized/,
    );
    // Boundary: every in-grace attempt (grace = maxAttempts, default 5) still
    // defers to webhook ordering — the full pre-existing retry window holds.
    await assert.rejects(
      () => socialEventSweeper.applyMessageMutation(client, { ...event, attempts: 4 }, {
        messageMutation: 'delete', mutationTargetId: 'MISSING', raw: {},
      }),
      /target not materialized/,
    );
  });

  it('skips a mutation whose target can never materialize once the grace is exhausted', async () => {
    const calls = [];
    const client = {
      async query(sql, params = []) {
        calls.push({ sql, params });
        if (sql.includes('SELECT id,thread_id,occurred_at,raw_payload')) return { rows: [] };
        return { rows: [], rowCount: 1 };
      },
    };
    const result = await socialEventSweeper.applyMessageMutation(
      client,
      { ...event, attempts: 5 },
      { messageMutation: 'delete', mutationTargetId: 'PURGED', raw: {} },
    );
    assert.deepEqual(result, { changed: false, skipped: true });
    const close = calls.find((call) => call.sql.includes("SET status='processed'"));
    assert.ok(close, 'the event must close as processed');
    assert.deepEqual(close.params, [
      'event-1', 'mutation target never materialized; skipped as no-op',
    ]);
    assert.ok(
      !calls.some((call) => call.sql.includes('last_message_preview')),
      'a skipped mutation must not rewrite any thread preview',
    );
  });
});
