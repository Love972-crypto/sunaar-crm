'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const socialEventSweeper = require('../src/jobs/socialEventSweeper');

const event = (overrides = {}) => ({
  id: '11111111-1111-4111-8111-111111111111',
  tenant_id: '22222222-2222-4222-8222-222222222222',
  platform: 'instagram',
  event_kind: 'delivery',
  external_thread_key: 'dm:IGSID1',
  attempts: 1,
  ...overrides,
});

describe('social receipt ordering', () => {
  it('defers a missing delivery only when the same thread has a pending ledger target', async () => {
    const calls = [];
    const client = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (calls.length === 1) return { rows: [], rowCount: 0 };
        return { rows: [{ pending_target: true }], rowCount: 1 };
      },
    };

    await assert.rejects(
      () => socialEventSweeper.applyReceipt(client, event(), {
        raw: { delivery: { mids: ['mid.1'] } },
      }),
      (error) => error instanceof socialEventSweeper.ReceiptTargetPendingError
        && error.code === 'social_receipt_target_pending',
    );
    assert.equal(calls.length, 2);
    assert.match(calls[0].sql, /external_message_id=ANY/);
    assert.match(calls[0].sql, /delivery_status='read' THEN delivery_status/);
    assert.match(calls[1].sql, /social_outbound_operations/);
    assert.match(calls[1].sql, /materialized_at IS NULL/);
    assert.match(calls[1].sql, /materialize_dead_at IS NULL/);
    assert.match(calls[1].sql, /external_message_id=ANY/);
    assert.deepEqual(calls[1].params, [
      event().tenant_id, 'instagram', 'dm:IGSID1', ['mid.1'],
    ]);
  });

  it('moves an out-of-order receipt back to pending with bounded backoff, not dead', async () => {
    let call;
    const queryable = {
      async query(sql, params) {
        call = { sql: String(sql), params };
        return { rows: [], rowCount: 1 };
      },
    };
    const pending = new socialEventSweeper.ReceiptTargetPendingError();
    const receipt = event({ attempts: 4 });
    const delay = await socialEventSweeper.deferReceipt(receipt, pending, queryable);

    assert.equal(delay, socialEventSweeper.receiptDeferBackoffMs(4));
    assert.match(call.sql, /SET status='pending'/);
    assert.match(call.sql, /processing_started_at=NULL/);
    assert.doesNotMatch(call.sql, /status='dead'/);
    assert.deepEqual(call.params, [receipt.id, delay, pending.message]);
  });

  it('applies the deferred read receipt once the target message exists', async () => {
    const client = {
      async query(sql, params) {
        assert.match(String(sql), /delivery_status=CASE/);
        assert.deepEqual(params.slice(0, 3), [event().tenant_id, 'instagram', 'read']);
        return { rows: [{ external_message_id: 'mid.1' }], rowCount: 1 };
      },
    };
    const applied = await socialEventSweeper.applyReceipt(client, event({ event_kind: 'read' }), {
      raw: { read: { mid: 'mid.1' } },
    });
    assert.deepEqual(applied, { matched: 1, untracked: false });
  });

  it('completes an unknown/native watermark receipt when no local ledger target exists', async () => {
    const calls = [];
    const client = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (calls.length === 1) return { rows: [], rowCount: 0 };
        return { rows: [{ pending_target: false }], rowCount: 1 };
      },
    };
    const receipt = event({ event_kind: 'read' });
    const applied = await socialEventSweeper.applyReceipt(client, receipt, {
      raw: { read: { watermark: 1700000000000 } },
    });

    assert.deepEqual(applied, { matched: 0, untracked: true });
    assert.equal(calls.length, 2);
    assert.match(calls[0].sql, /m\.occurred_at<=to_timestamp/);
    assert.match(calls[1].sql, /status IN \('sending','uncertain','sent'\)/);
    assert.deepEqual(calls[1].params, [
      receipt.tenant_id, receipt.platform, receipt.external_thread_key, [],
    ]);
  });
});
