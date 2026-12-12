'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const callsTest = require('../src/routes/calls').__test;

function batchEvent(inputIndex) {
  return {
    inputIndex,
    phone: { e164: `+91990000${String(inputIndex).padStart(4, '0')}` },
    recordingUploadable: false,
    call: {
      event_id: `v2-event-${String(inputIndex).padStart(6, '0')}`,
      legacy_device_call_id: `legacy-${String(inputIndex).padStart(6, '0')}`,
      number: `+91 990000${String(inputIndex).padStart(4, '0')}`,
      type: 'outgoing',
      duration_seconds: inputIndex,
      date_ms: Date.UTC(2026, 6, 16, 8, 0) + inputIndex,
      cached_name: null,
    },
  };
}

describe('call V2 bounded set batch', () => {
  it('uses one data query for both one event and the maximum 100-event batch', async () => {
    for (const size of [1, 100]) {
      let queryCount = 0;
      const db = {
        async query(sql, params) {
          queryCount += 1;
          assert.equal(sql, callsTest.CALL_SYNC_V2_BATCH_SQL);
          assert.deepEqual(params.slice(0, 3), [
            'tenant-1',
            'user-1',
            'android-install-01',
          ]);
          const payload = JSON.parse(params[3]);
          assert.equal(payload.length, size);
          return {
            rows: payload.map(event => ({
              input_index: event.input_index,
              event_id: event.event_id,
              call_id: `call-${event.input_index}`,
              inserted: true,
            })),
          };
        },
      };
      const rows = await callsTest.upsertCallLogV2Batch(db, {
        tenantId: 'tenant-1',
        userId: 'user-1',
        deviceInstallId: 'android-install-01',
        events: Array.from({ length: size }, (_, index) => batchEvent(index)),
      });
      assert.equal(rows.length, size);
      assert.equal(queryCount, 1, `batch size ${size} stays one round-trip`);
    }
  });

  it('claims one exact V1 collision candidate and inserts later V2 identities', () => {
    const sql = callsTest.CALL_SYNC_V2_BATCH_SQL;
    assert.match(sql, /legacy_candidates_ranked AS MATERIALIZED/);
    assert.match(sql, /PARTITION BY cl\.id\s+ORDER BY ev\.first_input_index/);
    assert.match(sql, /candidate_count = 1\s+AND claim_rank = 1/);
    assert.match(sql, /SET device_call_id_v2 = ev\.event_id/);
    assert.match(sql, /LEFT JOIN legacy_claimed claimed/);
    assert.match(sql, /claimed\.id IS NULL/);
  });

  it('merges accepted, duplicate and rejected acknowledgements in input order', () => {
    const results = [
      undefined,
      { event_id: 'bad-event', status: 'terminal_reject', reason: 'invalid_event' },
      { event_id: 'future-event', status: 'retryable_reject', reason: 'device_clock_ahead' },
      undefined,
    ];
    const first = batchEvent(0);
    first.recordingUploadable = true;
    const fourth = batchEvent(3);
    const merged = callsTest.mergeCallSyncV2Rows(
      results,
      [first, fourth],
      [
        { input_index: 3, call_id: 'call-existing', inserted: false },
        { input_index: 0, call_id: 'call-new', inserted: true },
      ]
    );

    assert.deepEqual(merged.results.map(result => result.status), [
      'accepted',
      'terminal_reject',
      'retryable_reject',
      'duplicate',
    ]);
    assert.equal(merged.results[0].call_id, 'call-new');
    assert.equal(merged.results[3].call_id, 'call-existing');
    assert.deepEqual(
      merged.pendingRecordings.map(item => [item.input_index, item.call_id]),
      [[0, 'call-new']]
    );

    assert.throws(
      () => callsTest.mergeCallSyncV2Rows([undefined], [batchEvent(0)], []),
      error => error.code === 'CALL_SYNC_V2_MISSING_ACKNOWLEDGEMENT'
    );
  });

  it('fails the transaction if SQL cannot resolve every valid event', async () => {
    const event = batchEvent(0);
    await assert.rejects(
      callsTest.upsertCallLogV2Batch({ query: async () => ({ rows: [] }) }, {
        tenantId: 'tenant-1',
        userId: 'user-1',
        deviceInstallId: 'android-install-01',
        events: [event],
      }),
      error => error.code === 'CALL_SYNC_V2_UNRESOLVED_EVENT'
    );
  });

  it('inserts event_id into BOTH device_call_id and device_call_id_v2 (namespace is load-bearing)', () => {
    // The v2 INSERT reuses ev.event_id for the legacy NOT-NULL device_call_id column while the
    // ON CONFLICT arbiter is only the partial v2 index. That is collision-safe ONLY because the
    // dcv2_ event-id namespace is disjoint from legacy dc_ ids (CallSyncPolicyTest pins the
    // prefixes on the Kotlin side); the savepoint fallback below is the defense if it ever isn't.
    assert.match(
      callsTest.CALL_SYNC_V2_BATCH_SQL,
      /SELECT \$1, \$2, ev\.matched_customer_id, \$3, ev\.event_id,\s+ev\.event_id/
    );
  });

  it('quarantines an identity-conflict event through savepoints instead of wedging the batch', async () => {
    const events = [batchEvent(0), batchEvent(1), batchEvent(2)];
    const results = new Array(3);
    const controlLog = [];
    let batchCalls = 0;
    const conflict = () => Object.assign(new Error('duplicate key'), { code: '23505' });
    const db = {
      async query(sql, params) {
        if (sql !== callsTest.CALL_SYNC_V2_BATCH_SQL) {
          controlLog.push(sql);
          return { rows: [] };
        }
        batchCalls += 1;
        const payload = JSON.parse(params[3]);
        if (batchCalls === 1) {
          assert.equal(payload.length, 3);
          throw conflict();
        }
        assert.equal(payload.length, 1, 'fallback persists one event per statement');
        if (payload[0].input_index === 1) throw conflict();
        return {
          rows: [{
            input_index: payload[0].input_index,
            event_id: payload[0].event_id,
            call_id: `call-${payload[0].input_index}`,
            inserted: true,
          }],
        };
      },
    };
    const { persistedRows, survivingEvents } = await callsTest.persistCallSyncV2Events(db, {
      tenantId: 'tenant-1',
      userId: 'user-1',
      deviceInstallId: 'android-install-01',
      events,
      results,
    });
    assert.deepEqual(controlLog, [
      'SAVEPOINT call_sync_v2_batch',
      'ROLLBACK TO SAVEPOINT call_sync_v2_batch',
      'SAVEPOINT call_sync_v2_ev',
      'RELEASE SAVEPOINT call_sync_v2_ev',
      'SAVEPOINT call_sync_v2_ev',
      'ROLLBACK TO SAVEPOINT call_sync_v2_ev',
      'SAVEPOINT call_sync_v2_ev',
      'RELEASE SAVEPOINT call_sync_v2_ev',
    ]);
    assert.deepEqual(results[1], {
      event_id: 'v2-event-000001',
      status: 'terminal_reject',
      reason: 'identity_conflict',
    });
    assert.deepEqual(survivingEvents.map(event => event.inputIndex), [0, 2]);
    assert.deepEqual(persistedRows.map(row => row.input_index), [0, 2]);

    // Every input slot resolves after the merge — the missing-ack guard stays satisfied.
    const merged = callsTest.mergeCallSyncV2Rows(results, survivingEvents, persistedRows);
    assert.deepEqual(merged.results.map(result => result.status), [
      'accepted',
      'terminal_reject',
      'accepted',
    ]);
  });

  it('rethrows non-unique-violation errors from the batch persist', async () => {
    const db = {
      async query(sql) {
        if (sql !== callsTest.CALL_SYNC_V2_BATCH_SQL) return { rows: [] };
        throw Object.assign(new Error('serialization'), { code: '40001' });
      },
    };
    await assert.rejects(
      callsTest.persistCallSyncV2Events(db, {
        tenantId: 'tenant-1',
        userId: 'user-1',
        deviceInstallId: 'android-install-01',
        events: [batchEvent(0)],
        results: new Array(1),
      }),
      error => error.code === '40001'
    );
  });

  it('skips savepoints entirely for an empty valid-event set', async () => {
    const db = {
      async query() {
        throw new Error('no queries expected');
      },
    };
    const { persistedRows, survivingEvents } = await callsTest.persistCallSyncV2Events(db, {
      tenantId: 'tenant-1',
      userId: 'user-1',
      deviceInstallId: 'android-install-01',
      events: [],
      results: [],
    });
    assert.deepEqual(persistedRows, []);
    assert.deepEqual(survivingEvents, []);
  });
});
