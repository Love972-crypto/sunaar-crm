const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { deriveTimeline } = require('../src/services/movementTimeline');

const session = {
  status: 'active',
  started_at: '2026-07-10T10:00:00.000Z',
  branch_lat: 12.97,
  branch_lng: 77.59,
};

function point(minutes, lat, lng = 77.59) {
  return {
    lat,
    lng,
    recorded_at: new Date(Date.parse(session.started_at) + minutes * 60_000).toISOString(),
    speed_kmh: 0,
    gps_accuracy_m: 5,
    distance_from_branch_m: 0,
  };
}

describe('movement timeline tenant stop policy', () => {
  it('uses configured stop_threshold_m instead of a hard-coded radius', () => {
    // ~11 metres north over three minutes at zero reported speed.
    const points = [point(0, 12.97000), point(3, 12.97010)];

    const strict = deriveTimeline(session, points, [], {
      stopThresholdM: 5,
      longHaltMinutes: 15,
      expectedIntervalS: 180,
    });
    assert.equal(strict.some((e) => e.type === 'stop'), false);
    assert.equal(strict.some((e) => e.type === 'move'), true);

    const tolerant = deriveTimeline(session, points, [], {
      stopThresholdM: 20,
      longHaltMinutes: 15,
      expectedIntervalS: 180,
    });
    const stop = tolerant.find((e) => e.type === 'stop');
    assert.ok(stop);
    assert.equal(stop.is_long, false);
  });

  it('uses configured long_halt_minutes for the long-stop label', () => {
    const points = [point(0, 12.97000), point(6, 12.97001)];

    const fiveMinutePolicy = deriveTimeline(session, points, [], {
      stopThresholdM: 5,
      longHaltMinutes: 5,
      expectedIntervalS: 360,
    });
    assert.equal(fiveMinutePolicy.find((e) => e.type === 'stop')?.is_long, true);
    assert.equal(fiveMinutePolicy.find((e) => e.type === 'stop')?.label, 'Long stop');

    const fifteenMinutePolicy = deriveTimeline(session, points, [], {
      stopThresholdM: 5,
      longHaltMinutes: 15,
      expectedIntervalS: 360,
    });
    assert.equal(fifteenMinutePolicy.find((e) => e.type === 'stop')?.is_long, false);
    assert.equal(fifteenMinutePolicy.find((e) => e.type === 'stop')?.label, 'Stopped');
  });
});

describe('movement timeline factual coverage', () => {
  it('emits explicit gaps and never lets move distance/duration cross them', () => {
    const s = {
      ...session,
      status: 'completed',
      ended_at: '2026-07-10T10:08:00.000Z',
      distance_m: 999999,
    };
    const points = [
      { ...point(0, 12.9700), id: '1', speed_kmh: 12, received_at: '2026-07-10T10:00:01Z' },
      { ...point(0.5, 12.9710), id: '2', speed_kmh: 12, received_at: '2026-07-10T10:00:31Z' },
      { ...point(5, 13.0000), id: '3', speed_kmh: 20, received_at: '2026-07-10T10:05:01Z' },
      { ...point(5.5, 13.0010), id: '4', speed_kmh: 20, received_at: '2026-07-10T10:05:31Z' },
    ];
    const events = deriveTimeline(s, points, [], {
      expectedIntervalS: 5,
      stopThresholdM: 5,
      longHaltMinutes: 15,
    });
    const gap = events.find((event) => event.type === 'gap'
      && event.reason === 'no_fix');
    assert.ok(gap);
    assert.equal(gap.duration_s, 270);
    const moves = events.filter((event) => event.type === 'move');
    assert.ok(moves.length >= 2);
    assert.ok(moves.every((event) => !(
      Date.parse(event.at) < Date.parse(gap.end_at)
      && Date.parse(event.end_at) > Date.parse(gap.at)
    )));
    const ended = events.find((event) => event.type === 'ended');
    assert.ok(ended.distance_m < 1000, 'ended uses recomputed continuous distance, not legacy rollup');
  });

  it('does not claim an 8 metre accuracy-radius drift was on foot', () => {
    const points = [
      { ...point(0, 12.970000), id: '1', gps_accuracy_m: 4, speed_kmh: 1.1 },
      { ...point(26 / 60, 12.970072), id: '2', gps_accuracy_m: 4, speed_kmh: 1.1 },
    ];
    const events = deriveTimeline(session, points, [], {
      expectedIntervalS: 30,
      stopThresholdM: 5,
      longHaltMinutes: 15,
    });
    assert.equal(events.some((event) => event.label === 'On foot'), false);
    assert.equal(events.some((event) => event.type === 'move'), false);
  });

  it('places recovery at the first received fix and uses factual lifecycle copy', () => {
    const points = [
      {
        ...point(10, 12.9700),
        id: '1',
        received_at: '2026-07-10T10:10:01.000Z',
      },
    ];
    const events = deriveTimeline(session, points, [
      { action: 'offline', created_at: '2026-07-10T10:05:00.000Z' },
      { action: 'resumed', created_at: '2026-07-10T10:11:00.000Z' },
    ], { expectedIntervalS: 30 });
    const started = events.find((event) => event.type === 'started');
    const lost = events.find((event) => event.type === 'gps_lost');
    const restored = events.find((event) => event.type === 'gps_restored');
    assert.equal(started.detail, 'The employee started live location tracking.');
    assert.equal(lost.detail, 'No location updates were received after the last fix.');
    assert.equal(new Date(restored.at).toISOString(), points[0].recorded_at);
  });
});
