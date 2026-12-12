const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  analyzeMovementRoute,
  routeGapThresholdSeconds,
} = require('../src/services/movementContinuity');
const {
  snapRoadSegments,
  MAX_SNAP_SEGMENTS,
} = require('../src/services/roads');

const start = Date.parse('2026-07-10T10:00:00.000Z');
function point(id, seconds, lat, extra = {}) {
  return {
    id: String(id),
    recorded_at: new Date(start + seconds * 1000).toISOString(),
    lat,
    lng: 77.59,
    gps_accuracy_m: 5,
    speed_kmh: 10,
    is_mock: false,
    ...extra,
  };
}

describe('movement route continuity', () => {
  it('uses a practical interval-aware break threshold', () => {
    assert.equal(routeGapThresholdSeconds(5), 30);
    assert.equal(routeGapThresholdSeconds(30), 75);
  });

  it('keeps every raw point but excludes a missing-fix chord from route and distance', () => {
    const raw = [
      point(1, 0, 12.9700),
      point(2, 30, 12.9710),
      point(3, 300, 13.0000),
      point(4, 330, 13.0010),
    ];
    const result = analyzeMovementRoute(raw, {
      expectedIntervalS: 5,
      startedAt: raw[0].recorded_at,
      endedAt: raw[3].recorded_at,
    });
    assert.equal(result.points.length, raw.length);
    assert.equal(result.segments.length, 2);
    assert.equal(result.gaps.length, 1);
    assert.equal(result.gaps[0].duration_s, 270);
    assert.equal(result.points[2].route_break_before, true);
    assert.equal(result.points[2].route_break_reason, 'no_fix');
    assert.equal(result.points[2].segment_distance_m, null);
    assert.ok(result.routeDistanceM > 100 && result.routeDistanceM < 300);
    assert.equal(result.integrity.reason_counts.no_fix, 1);
  });

  it('preserves but quarantines mock, low-accuracy and impossible-jump evidence', () => {
    const raw = [
      point(1, 0, 12.9700),
      point(2, 5, 12.9701, { is_mock: true }),
      point(3, 10, 12.9702, { gps_accuracy_m: 300 }),
      point(4, 15, 13.1000, { speed_kmh: 999 }),
      point(5, 20, 13.1001),
    ];
    const result = analyzeMovementRoute(raw, { expectedIntervalS: 5 });
    assert.equal(result.points.length, 5);
    assert.equal(result.points.filter((p) => !p.route_eligible).length, 3);
    assert.equal(result.integrity.mock_point_count, 1);
    assert.equal(result.integrity.low_accuracy_point_count, 1);
    assert.equal(result.integrity.impossible_jump_count, 1);
    assert.equal(result.integrity.mock_signal_is_device_reported, true);
    assert.equal(result.routeDistanceM, 0);
  });

  it('clamps session duration and coverage to non-negative values', () => {
    const result = analyzeMovementRoute([], {
      expectedIntervalS: 5,
      startedAt: '2026-07-10T10:01:00Z',
      endedAt: '2026-07-10T10:00:00Z',
    });
    assert.equal(result.sessionDurationS, 0);
    assert.equal(result.coveragePercent, null);
  });

  it('keeps fragmented road snapping inside a bounded billing envelope', async () => {
    const segments = Array.from({ length: MAX_SNAP_SEGMENTS + 1 }, (_, index) => [
      { lat: 12.97 + index / 1000, lng: 77.59 },
      { lat: 12.9701 + index / 1000, lng: 77.5901 },
    ]);
    const result = await snapRoadSegments(segments);
    assert.equal(result.length, segments.length);
    assert.deepEqual(result[0], [
      [segments[0][0].lat, segments[0][0].lng],
      [segments[0][1].lat, segments[0][1].lng],
    ]);
  });
});
