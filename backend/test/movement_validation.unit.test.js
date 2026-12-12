const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const movementRouter = require('../src/routes/movement');

const {
  requestSchema,
  queueSchema,
  reportsQuerySchema,
  buildReportsFilter,
  boundPointTimes,
  buildMovementLeg,
  nonNegativeDurationSeconds,
  movementPointsQuerySchema,
  simplifyMovementPoints,
  ensureMovementSessionEffectiveCols,
  loadWithEffectiveSessionColumns,
  effectiveSessionColumnsSql,
  activeSession,
  createMovementSession,
  resetMovementSessionEffectiveColsProbe,
} = movementRouter.__test;

describe('movement request/query validation', () => {
  it('parses explicit query booleans without treating "false" or "0" as truthy', () => {
    assert.equal(queueSchema.parse({ own_only: 'true' }).own_only, true);
    assert.equal(queueSchema.parse({ own_only: '1' }).own_only, true);
    assert.equal(queueSchema.parse({ own_only: 'false' }).own_only, false);
    assert.equal(queueSchema.parse({ own_only: '0' }).own_only, false);
    assert.equal(queueSchema.parse({ exclude_self: 'false' }).exclude_self, false);
    assert.equal(queueSchema.parse({ exclude_self: '0' }).exclude_self, false);
    assert.equal(queueSchema.safeParse({ own_only: 'yes' }).success, false);
  });

  it('requires a departure when expected return is supplied', () => {
    const parsed = requestSchema.safeParse({
      purpose: 'Customer meeting',
      planned_end_at: '2026-07-10T17:30:00+05:30',
    });
    assert.equal(parsed.success, false);
    assert.deepEqual(parsed.error.issues[0].path, ['planned_end_at']);
  });

  it('compares planned times chronologically, including different UTC offsets', () => {
    const laterDespiteLexicalOrder = requestSchema.safeParse({
      purpose: 'Customer meeting',
      planned_start_at: '2026-07-10T10:00:00+05:30', // 04:30Z
      planned_end_at: '2026-07-10T05:00:00+00:00', // 05:00Z
    });
    assert.equal(laterDespiteLexicalOrder.success, true);

    const earlierDespiteLexicalOrder = requestSchema.safeParse({
      purpose: 'Customer meeting',
      planned_start_at: '2026-07-10T05:00:00+00:00', // 05:00Z
      planned_end_at: '2026-07-10T10:00:00+05:30', // 04:30Z
    });
    assert.equal(earlierDespiteLexicalOrder.success, false);
  });

  it('validates and combines atomic request and trip report statuses', () => {
    for (const status of [
      'pending', 'approved', 'rejected', 'cancelled',
      'active', 'completed', 'force_stopped', 'auto_completed',
      'review_required',
    ]) {
      // Legacy clients remain readable while the current client uses the two
      // atomic fields below.
      assert.equal(reportsQuerySchema.safeParse({ status }).success, true, status);
    }
    assert.equal(reportsQuerySchema.safeParse({ status: 'done' }).success, false);
    assert.equal(reportsQuerySchema.safeParse({ request_status: 'approved' }).success, true);
    assert.equal(reportsQuerySchema.safeParse({ trip_status: 'completed' }).success, true);
    assert.equal(reportsQuerySchema.safeParse({
      request_status: 'approved',
      trip_status: 'completed',
    }).success, true);
    assert.equal(reportsQuerySchema.safeParse({ request_status: 'active' }).success, false);
    assert.equal(reportsQuerySchema.safeParse({ trip_status: 'approved' }).success, false);
    assert.equal(reportsQuerySchema.safeParse({
      status: 'approved',
      trip_status: 'completed',
    }).success, false, 'the mixed legacy/current form is rejected instead of becoming ambiguous');

    const auth = { tenantId: 'tenant-1', role: 'admin' };
    const combined = buildReportsFilter(auth, {
      request_status: 'approved',
      trip_status: 'completed',
    });
    assert.match(combined.fromWhere, /mr\.status = \$2/);
    assert.match(combined.fromWhere, /s\.status = \$3/);
    assert.deepEqual(combined.params, ['tenant-1', 'approved', 'completed']);

    const reviewFilter = buildReportsFilter(auth, {
      request_status: 'approved',
      trip_status: 'review_required',
    });
    assert.match(reviewFilter.fromWhere, /mr\.status = \$2/);
    assert.match(reviewFilter.fromWhere, /employee_completed_review_required/);
    assert.deepEqual(reviewFilter.params, ['tenant-1', 'approved']);

    const legacySessionFilter = buildReportsFilter(auth, { status: 'completed' });
    assert.match(legacySessionFilter.fromWhere, /s\.status = \$2/);
    assert.deepEqual(legacySessionFilter.params, ['tenant-1', 'completed']);
  });
});

describe('movement point time and route bounds', () => {
  const point = (devicePointId, recordedAt, lat = 12.97, lng = 77.59) => ({
    device_point_id: devicePointId,
    recorded_at: recordedAt,
    lat,
    lng,
  });

  it('rejects pre-session and future points with separate counts and sorts by instant', () => {
    const bounded = boundPointTimes({
      startedAt: '2026-07-10T10:00:00Z',
      endedAt: null,
      finalDrain: false,
      nowMs: Date.parse('2026-07-10T12:00:00Z'),
      points: [
        point(1, '2026-07-10T09:59:59Z'),
        point(2, '2026-07-10T11:00:00Z'),
        point(3, '2026-07-10T16:15:00+05:30'), // 10:45Z; lexical order is later
        point(4, '2026-07-10T12:03:00Z'),
      ],
    });
    assert.equal(bounded.rejectedBeforeStart, 1);
    assert.equal(bounded.rejectedInFuture, 1);
    assert.equal(bounded.rejectedAfterEnd, 0);
    assert.deepEqual(bounded.eligible.map((p) => p.device_point_id), [3, 2]);
  });

  it('allows final-drain points only through ended_at', () => {
    const bounded = boundPointTimes({
      startedAt: '2026-07-10T10:00:00Z',
      endedAt: '2026-07-10T11:00:00Z',
      finalDrain: true,
      nowMs: Date.parse('2026-07-10T12:00:00Z'),
      points: [
        point(1, '2026-07-10T10:30:00Z'),
        point(2, '2026-07-10T11:00:00Z'),
        point(3, '2026-07-10T11:00:00.001Z'),
        point(4, '2026-07-10T12:03:00Z'),
      ],
    });
    assert.deepEqual(bounded.eligible.map((p) => p.device_point_id), [1, 2]);
    assert.equal(bounded.rejectedAfterEnd, 1);
    assert.equal(bounded.rejectedInFuture, 1);
  });

  it('does not create a leg or advance the route tip for delayed/equal-time points', () => {
    const prev = point(1, '2026-07-10T11:00:00Z', 12.97, 77.59);
    const delayed = buildMovementLeg(
      prev,
      point(2, '2026-07-10T10:59:59Z', 13.00, 77.62)
    );
    assert.deepEqual(delayed, {
      advancesRouteTip: false,
      segmentMeters: null,
      speedKmh: null,
    });

    const equalTime = buildMovementLeg(
      prev,
      point(3, '2026-07-10T11:00:00Z', 13.00, 77.62)
    );
    assert.equal(equalTime.advancesRouteTip, false);
    assert.equal(equalTime.segmentMeters, null);
    assert.equal(equalTime.speedKmh, null);

    const newer = buildMovementLeg(
      prev,
      point(4, '2026-07-10T11:01:00Z', 12.971, 77.591)
    );
    assert.equal(newer.advancesRouteTip, true);
    assert.ok(newer.segmentMeters > 0);
    assert.ok(newer.speedKmh > 0);
  });

  it('accepts bounded phone-clock skew at server-now so the next normal fix advances', () => {
    const nowMs = Date.parse('2026-07-10T12:00:00Z');
    const bounded = boundPointTimes({
      startedAt: '2026-07-10T10:00:00Z',
      endedAt: null,
      finalDrain: false,
      nowMs,
      points: [point(1, '2026-07-10T12:01:30Z')],
    });
    assert.equal(bounded.rejectedInFuture, 0);
    assert.equal(bounded.eligible[0].recorded_at, '2026-07-10T12:00:00.000Z');

    const next = buildMovementLeg(
      bounded.eligible[0],
      point(2, '2026-07-10T12:00:05Z', 12.971, 77.591)
    );
    assert.equal(next.advancesRouteTip, true);
    assert.ok(next.segmentMeters > 0);
  });

  it('advances the latest known tip without adding distance across a coverage gap', () => {
    const prev = point(1, '2026-07-10T11:00:00Z', 12.97, 77.59);
    const afterGap = buildMovementLeg(
      prev,
      point(2, '2026-07-10T11:05:00Z', 13.00, 77.62),
      { expectedIntervalS: 5 }
    );
    assert.equal(afterGap.advancesRouteTip, true);
    assert.equal(afterGap.segmentMeters, null);
  });

  it('never exposes a negative authoritative duration', () => {
    assert.equal(nonNegativeDurationSeconds(
      '2026-07-10T11:00:01Z',
      '2026-07-10T11:00:00Z'
    ), 0);
    assert.equal(nonNegativeDurationSeconds(
      '2026-07-10T11:00:00Z',
      '2026-07-10T11:01:00Z'
    ), 60);
  });
});

describe('movement session policy migration compatibility', () => {
  function fakeDb(columnCount) {
    const calls = [];
    return {
      calls,
      async query(sql, params = []) {
        calls.push({ sql, params });
        if (sql.includes('information_schema.columns')) return { rows: [{ n: columnCount }] };
        if (sql.includes('INSERT INTO anvatrix.movement_sessions')) {
          return { rows: [{ id: 'session-1', request_id: 'request-1', started_at: '2026-07-10T00:00:00Z' }] };
        }
        return { rows: [] };
      },
    };
  }

  const createArgs = {
    tenantId: 'tenant-1',
    requestId: 'request-1',
    userId: 'user-1',
    branchId: 'branch-1',
    attendanceRecordId: 'attendance-1',
    branchLat: 12.97,
    branchLng: 77.59,
    configuredInterval: 11,
    configuredBatchMax: 2,
  };

  it('uses legacy-safe SELECT and INSERT SQL before the snapshot columns exist', async () => {
    resetMovementSessionEffectiveColsProbe();
    const db = fakeDb(0);
    const ready = await ensureMovementSessionEffectiveCols(db);
    assert.equal(ready, false);
    assert.equal(
      effectiveSessionColumnsSql(ready, false),
      'NULL::integer AS effective_tracking_interval_s',
      'the points endpoint projection never names a missing physical column'
    );

    await activeSession(db, 'tenant-1', 'user-1', ready);
    await createMovementSession(db, { ...createArgs, effectiveColsReady: ready });

    const select = db.calls.find((x) => x.sql.includes("status='active'"));
    assert.match(select.sql, /NULL::integer AS effective_tracking_interval_s/);
    assert.match(select.sql, /NULL::integer AS effective_batch_max_points/);

    const insert = db.calls.find((x) => x.sql.includes('INSERT INTO anvatrix.movement_sessions'));
    assert.doesNotMatch(insert.sql, /effective_tracking_interval_s/);
    assert.doesNotMatch(insert.sql, /effective_batch_max_points/);
    assert.equal(insert.params.length, 7);
  });

  it('switches all session reads and writes to the snapshot columns after migration', async () => {
    resetMovementSessionEffectiveColsProbe();
    const db = fakeDb(2);
    const ready = await ensureMovementSessionEffectiveCols(db);
    assert.equal(ready, true);
    assert.equal(effectiveSessionColumnsSql(ready, false), 'effective_tracking_interval_s');

    await activeSession(db, 'tenant-1', 'user-1', ready);
    await createMovementSession(db, { ...createArgs, effectiveColsReady: ready });

    const select = db.calls.find((x) => x.sql.includes("status='active'"));
    assert.match(select.sql, /effective_tracking_interval_s, effective_batch_max_points/);
    assert.doesNotMatch(select.sql, /NULL::integer AS effective_tracking_interval_s/);

    const insert = db.calls.find((x) => x.sql.includes('INSERT INTO anvatrix.movement_sessions'));
    assert.match(insert.sql, /effective_tracking_interval_s, effective_batch_max_points/);
    assert.deepEqual(insert.params.slice(-2), [11, 2]);
    assert.equal(insert.params.length, 9);
  });

  it('re-probes and reloads when migration commits between probe and first session read', async () => {
    resetMovementSessionEffectiveColsProbe();
    let probes = 0;
    const db = {
      async query(sql) {
        assert.match(sql, /information_schema\.columns/);
        probes += 1;
        return { rows: [{ n: probes === 1 ? 0 : 2 }] };
      },
    };
    const projections = [];
    const loaded = await loadWithEffectiveSessionColumns(db, async ready => {
      projections.push(ready);
      return ready ? 'snapshot-row' : 'legacy-row';
    });
    assert.deepEqual(projections, [false, true]);
    assert.deepEqual(loaded, { effectiveColsReady: true, value: 'snapshot-row' });
  });
});

describe('live movement point cursor and snapshot simplification', () => {
  it('keeps BIGINT cursors as decimal strings and rejects overflow', () => {
    const beyondJsSafeInteger = '9007199254740993';
    const parsed = movementPointsQuerySchema.parse({ after_id: beyondJsSafeInteger, limit: '500' });
    assert.equal(parsed.after_id, beyondJsSafeInteger);
    assert.equal(typeof parsed.after_id, 'string');
    assert.equal(parsed.limit, 500);
    assert.equal(
      movementPointsQuerySchema.safeParse({ after_id: '9223372036854775808' }).success,
      false
    );
  });

  it('caps a chronological snapshot while preserving endpoints and order', () => {
    const raw = Array.from({ length: 5000 }, (_, i) => ({
      id: String(i + 1),
      lat: 12.97 + Math.sin(i / 20) * 0.01,
      lng: 77.59 + i * 0.00001,
    }));
    const simplified = simplifyMovementPoints(raw, 2000);
    assert.equal(simplified.length, 2000);
    assert.equal(simplified[0].id, '1');
    assert.equal(simplified[simplified.length - 1].id, '5000');
    for (let i = 1; i < simplified.length; i += 1) {
      assert.ok(Number(simplified[i].id) > Number(simplified[i - 1].id));
    }
  });
});
