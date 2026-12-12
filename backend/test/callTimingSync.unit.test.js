'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { __test } = require('../src/routes/calls');

describe('call hangup timing sync', () => {
  it('accepts a legacy sync body without timing fields', () => {
    const parsed = __test.syncSchema.safeParse({
      device_install_id: 'flutter-install-01',
      calls: [{
        device_call_id: 'dc_legacy_no_timing_aaaaaaaa',
        number: '+919000000001',
        type: 'outgoing',
        duration_seconds: 45,
        date_ms: Date.UTC(2026, 8, 18, 10, 0),
      }],
    });
    assert.equal(parsed.success, true);
    assert.equal(parsed.data.calls[0].started_at_ms, undefined);
  });

  it('accepts optional timing fields on v1 and v2 events', () => {
    const started = Date.UTC(2026, 8, 18, 10, 0);
    const ended = started + 90_000;
    const v1 = __test.syncSchema.safeParse({
      device_install_id: 'flutter-install-01',
      calls: [{
        device_call_id: 'dc_with_timing_aaaaaaaaaaa',
        number: '+919000000001',
        type: 'incoming',
        duration_seconds: 90,
        date_ms: ended,
        started_at_ms: started,
        ended_at_ms: ended,
        connected_at_ms: started + 12_000,
        timing_source: 'phone_state',
      }],
    });
    assert.equal(v1.success, true);
    const v2 = __test.syncV2EventSchema.safeParse({
      event_id: 'v2-event-timing-0001',
      legacy_device_call_id: 'dc_with_timing_aaaaaaaaaaa',
      number: '+919000000001',
      type: 'incoming',
      duration_seconds: 90,
      date_ms: ended,
      started_at_ms: started,
      ended_at_ms: ended,
      timing_source: 'phone_state',
    });
    assert.equal(v2.success, true);
  });

  it('rejects an unknown timing_source because the schema is strict', () => {
    const parsed = __test.syncV2EventSchema.safeParse({
      event_id: 'v2-event-timing-0002',
      legacy_device_call_id: 'dc_with_timing_aaaaaaaaaaa',
      number: '+919000000001',
      type: 'incoming',
      duration_seconds: 90,
      date_ms: Date.UTC(2026, 8, 18, 10, 0),
      started_at_ms: 1,
      ended_at_ms: 2,
      timing_source: 'guessed',
    });
    assert.equal(parsed.success, false);
  });

  it('never writes occurred_at from the timing UPDATE', () => {
    assert.doesNotMatch(__test.CALL_SYNC_TIMING_SQL, /occurred_at/);
    assert.match(__test.CALL_SYNC_V2_BATCH_SQL, /occurred_at timestamptz/);
    assert.doesNotMatch(__test.CALL_SYNC_V2_BATCH_SQL, /started_at/);
    const payload = __test.callTimingPayload('11111111-1111-4111-8111-111111111111', {
      started_at_ms: Date.UTC(2026, 8, 18, 10, 0),
      ended_at_ms: Date.UTC(2026, 8, 18, 10, 1, 30),
      connected_at_ms: Date.UTC(2026, 8, 18, 10, 0, 12),
      timing_source: 'phone_state',
    });
    assert.equal(payload.timing_source, 'phone_state');
    assert.ok(!Object.prototype.hasOwnProperty.call(payload, 'occurred_at'));
  });

  it('CSV start and end prefer started_at and ended_at', () => {
    const occurred = new Date('2026-07-11T02:41:00.000Z');
    const started = new Date('2026-07-11T02:39:00.000Z');
    const ended = new Date('2026-07-11T02:41:00.000Z');
    const csv = __test.buildCallReportCallsCsv([{
      call_type: 'incoming',
      occurred_at: occurred,
      started_at: started,
      ended_at: ended,
      duration_seconds: 90,
      customer_id: null,
      phone_e164: '+919358402382',
      raw_number: null,
      cached_name: null,
      agent_name: 'Asha',
      agent_emp_code: 'EMP-1',
      agent_branch_name: 'Mohali',
      customer_name: null,
      recording_status: null,
    }]);
    assert.match(csv, /08:09 AM/);
    assert.match(csv, /08:11 AM/);
    assert.equal(
      new Date(__test.callReportDisplayStartAt({
        started_at: started,
        occurred_at: occurred,
      })).toISOString(),
      started.toISOString(),
    );
    assert.equal(
      __test.callReportDisplayEndAt({
        occurred_at: occurred,
        ended_at: ended,
        duration_seconds: 90,
      }).toISOString(),
      ended.toISOString(),
    );
  });

  it('skips timing writes when columns are not migrated', async () => {
    const statements = [];
    const db = {
      async query(sql) {
        statements.push(sql);
        if (sql.includes("column_name IN ('started_at'")) {
          return { rows: [{ n: 0 }] };
        }
        throw new Error(`unexpected sql: ${sql}`);
      },
    };
    await __test.applyCallLogTiming(db, {
      tenantId: 't',
      userId: 'u',
      items: [{
        id: '11111111-1111-4111-8111-111111111111',
        started_at: new Date().toISOString(),
        ended_at: new Date().toISOString(),
        connected_at: null,
        timing_source: 'phone_state',
      }],
    });
    assert.equal(statements.length, 1);
    assert.match(statements[0], /information_schema.columns/);
  });
});
