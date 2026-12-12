import 'package:anvatrix_crm/core/duration_format.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/movement_route_geometry.dart';
import 'package:anvatrix_crm/widgets/movement_live_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

void main() {
  group('MovementTrailPoint strict parsing', () {
    test('keeps BIGINT identities as strings', () {
      final point = MovementTrailPoint.tryFromJson({
        'id': '9223372036854775806',
        'device_point_id': '9007199254740993',
        'recorded_at': '2026-07-10T10:00:00.000Z',
        'lat': '28.6139000',
        'lng': 77.2090,
        'gps_accuracy_m': '8',
        'speed_kmh': '14.5',
        'segment_distance_m': '12',
        'route_eligible': false,
        'route_break_before': true,
        'is_mock': true,
      });

      expect(point, isNotNull);
      expect(point!.id, '9223372036854775806');
      expect(point.devicePointId, '9007199254740993');
      expect(point.accuracyM, 8);
      expect(point.speedKmh, 14.5);
      expect(point.segmentDistanceM, 12);
      expect(point.routeEligible, isFalse);
      expect(point.routeBreakBefore, isTrue);
      expect(point.isMock, isTrue);
    });

    test('drops malformed and out-of-range coordinates', () {
      expect(MovementTrailPoint.tryFromJson({'lat': 'bad', 'lng': 77}), isNull);
      expect(MovementTrailPoint.tryFromJson({'lat': 91, 'lng': 77}), isNull);
      expect(MovementTrailPoint.tryFromJson({'lat': 28, 'lng': 181}), isNull);
    });
  });

  test('MovementPointPage follows the stable live cursor contract', () {
    final page = MovementPointPage.fromJson({
      'request_id': 'request-1',
      'session_id': 'session-1',
      'status': 'active',
      'next_after_id': '9223372036854775806',
      'has_more': true,
      'history_truncated': true,
      'raw_point_count': '24001',
      'server_time': '2026-07-10T10:01:00.000Z',
      'expected_interval_s': 30,
      'points': [
        {
          'id': '7',
          'device_point_id': '11',
          'recorded_at': '2026-07-10T10:00:00.000Z',
          'lat': 28.61,
          'lng': 77.20,
        },
        {
          'id': '8',
          'device_point_id': '12',
          'recorded_at': '2026-07-10T10:00:05.000Z',
          'lat': 999,
          'lng': 77.21,
        },
      ],
    });

    expect(page.requestId, 'request-1');
    expect(page.nextAfterId, '9223372036854775806');
    expect(page.points, hasLength(1), reason: 'invalid point is dropped');
    expect(page.rawPointCount, 24001, reason: 'session total, not page size');
    expect(page.expectedIntervalS, 30);
    expect(page.historyTruncated, isTrue);
    expect(page.hasMore, isTrue);
  });

  test('point-page defaults stay honest when optional metadata is absent', () {
    final page = MovementPointPage.fromJson({
      'request_id': 'request-1',
      'session_id': null,
      'status': null,
      'points': const [],
      'next_after_id': '0',
      'has_more': false,
      'history_truncated': false,
      'raw_point_count': 0,
      'server_time': '2026-07-10T10:01:00.000Z',
    });

    expect(page.expectedIntervalS, 5);
    expect(page.isEnded, isFalse);
    expect(page.points, isEmpty);
  });

  test('live board carries the server clock beside active trips', () {
    final board = MovementLiveBoard.fromJson({
      'server_time': '2026-07-10T10:01:00.000Z',
      'active': [
        {
          'request_id': 'request-1',
          'session_id': 'session-1',
          'user_id': 'user-1',
          'last_is_mock': true,
          'last_accuracy_m': '180',
          'last_integrity_status': 'impossible_jump',
          'collector_state': 'degraded',
          'collector_failure_code': 'gps_unavailable',
          'collector_last_heartbeat_at': '2026-07-10T10:00:45.000Z',
        },
      ],
    });

    expect(board.active.single.requestId, 'request-1');
    expect(board.active.single.lastIsMock, isTrue);
    expect(board.active.single.lastAccuracyM, 180);
    expect(board.active.single.lastIntegrityStatus, 'impossible_jump');
    expect(board.active.single.collectorState, 'degraded');
    expect(board.active.single.collectorFailureCode, 'gps_unavailable');
    expect(board.active.single.collectorLastHeartbeatAt, isNotNull);
    expect(board.serverTime, DateTime.utc(2026, 7, 10, 10, 1));
  });

  test('active legacy session is pending until native acknowledgement', () {
    final session = MovementSession.fromJson({
      'id': 'session-legacy',
      'status': 'active',
    });

    expect(session.collectorState, 'collector_pending');
  });

  test('movement settings use the recommended five-second fallback', () {
    final settings = MovementSettings.fromJson(const {});
    expect(settings.trackingIntervalS, 5);
    expect(settings.batchMaxPoints, 100);
  });

  test('trail parses server timing and coverage metadata compatibly', () {
    final trail = MovementTrail.fromJson({
      'session': {'id': 's1', 'status': 'active'},
      'server_time': '2026-07-11T08:22:05.000Z',
      'duration_s': -4,
      'expected_interval_s': 5,
      'route_distance_m': 5800,
      'coverage': {
        'gap_count': 2,
        'coverage_percent': '39.4',
        'gps_covered_duration_s': 120,
        'integrity': {
          'mock_point_count': 1,
          'low_accuracy_point_count': 2,
          'impossible_jump_count': 3,
        },
      },
      'route_segments': [
        [
          [30.65, 76.75],
          [30.66, 76.76],
        ],
        [
          [30.70, 76.80],
          [30.71, 76.81],
        ],
      ],
      'points': const [],
      'activity': const [],
    });

    expect(trail.serverTime, DateTime.utc(2026, 7, 11, 8, 22, 5));
    expect(
      trail.durationS,
      0,
      reason: 'bad server duration never leaks negative',
    );
    expect(trail.expectedIntervalS, 5);
    expect(trail.gapCount, 2);
    expect(trail.coveragePercent, 39.4);
    expect(trail.gpsCoveredDurationS, 120);
    expect(trail.routeDistanceM, 5800);
    expect(trail.routeSegments, hasLength(2));
    expect(trail.integrity.mockPointCount, 1);
    expect(trail.integrity.lowAccuracyPointCount, 2);
    expect(trail.integrity.impossibleJumpCount, 3);
    expect(trail.integrity.needsReview, isTrue);
  });

  test('route segmenter never bridges explicit, timed, or ineligible gaps', () {
    expect(MovementRouteSegmenter.gapThreshold(5), const Duration(seconds: 30));
    expect(
      MovementRouteSegmenter.gapThreshold(30),
      const Duration(seconds: 75),
    );
    final start = DateTime.utc(2026, 7, 11, 8, 22);
    MovementTrailPoint point(
      String id,
      int seconds, {
      bool eligible = true,
      bool breakBefore = false,
      bool? mock,
    }) => MovementTrailPoint(
      id: id,
      lat: 30.65 + seconds / 100000,
      lng: 76.75,
      recordedAt: start.add(Duration(seconds: seconds)),
      routeEligible: eligible,
      routeBreakBefore: breakBefore,
      isMock: mock,
    );

    final geometry = MovementRouteSegmenter.build([
      point('1', 0),
      point('2', 5),
      point('3', 10, eligible: false),
      point('4', 15),
      point('5', 20),
      point('6', 120),
      point('7', 125, breakBefore: true),
      point('8', 130, mock: true),
      point('9', 135),
    ], expectedIntervalS: 5);

    expect(
      geometry.segments.map((segment) => segment.map((p) => p.id).toList()),
      [
        ['1', '2'],
        ['4', '5'],
        ['6'],
        ['7'],
        ['9'],
      ],
    );
    expect(geometry.gaps, hasLength(4));
    expect(geometry.excludedPoints.map((p) => p.id), ['3', '8']);
  });

  test('route segmenter rechecks time after a delayed cursor insertion', () {
    final start = DateTime.utc(2026, 7, 11, 8, 22);
    MovementTrailPoint point(String id, int seconds) => MovementTrailPoint(
      id: id,
      lat: 30.65 + seconds / 100000,
      lng: 76.75,
      recordedAt: start.add(Duration(seconds: seconds)),
      routeMetadataPresent: true,
    );

    // `existing-1` may have been fetched before the older `late` point was
    // inserted, so its original server break flag cannot describe this new
    // adjacency. The client must still split the 120-second uncovered span.
    final geometry = MovementRouteSegmenter.build([
      point('late', 0),
      point('existing-1', 120),
      point('existing-2', 125),
    ], expectedIntervalS: 5);

    expect(
      geometry.segments.map((segment) => segment.map((p) => p.id).toList()),
      [
        ['late'],
        ['existing-1', 'existing-2'],
      ],
    );
    expect(geometry.gaps, hasLength(1));
  });

  test('compaction continuity is valid only for its exact predecessor', () {
    final start = DateTime.utc(2026, 7, 11, 8, 22);
    MovementTrailPoint point(String id, int seconds, {String? compactedFrom}) =>
        MovementTrailPoint(
          id: id,
          lat: 30.65 + seconds / 100000,
          lng: 76.75,
          recordedAt: start.add(Duration(seconds: seconds)),
          routeMetadataPresent: true,
          compactedContinuityFromId: compactedFrom,
        );

    final retainedStart = point('retained-start', 0);
    final retainedEnd = point(
      'retained-end',
      120,
      compactedFrom: 'retained-start',
    );
    expect(
      MovementRouteSegmenter.build([
        retainedStart,
        retainedEnd,
      ], expectedIntervalS: 5).gaps,
      isEmpty,
      reason: 'a proven compacted adjacency must not become a false time gap',
    );

    final lateInsertion = point('late', 10);
    final afterInsertion = MovementRouteSegmenter.build([
      retainedStart,
      lateInsertion,
      retainedEnd,
    ], expectedIntervalS: 5);
    expect(afterInsertion.gaps, hasLength(1));
    expect(afterInsertion.gaps.single.from.id, 'late');
    expect(afterInsertion.gaps.single.to.id, 'retained-end');
  });

  test(
    'elapsed duration clamps clock skew and freezes authoritative completion',
    () {
      final start = DateTime.utc(2026, 7, 11, 8, 22);
      expect(
        elapsedSessionSeconds(
          startedAt: start,
          endedAt: null,
          now: start.subtract(const Duration(seconds: 20)),
        ),
        0,
      );
      expect(formatElapsedMinutes(0), '0 min');
      expect(
        elapsedSessionSeconds(
          startedAt: start,
          endedAt: start.add(const Duration(minutes: 56)),
          now: start.add(const Duration(hours: 3)),
          authoritativeSeconds: 3360,
        ),
        3360,
      );
      expect(formatElapsedMinutes(3360), '56 min');
    },
  );

  test('live marker interpolation settles exactly on its target', () {
    const from = LatLng(28.6139, 77.2090);
    const to = LatLng(28.6145, 77.2102);

    expect(MovementLiveMap.debugInterpolatePosition(from, to, 0), same(from));
    expect(MovementLiveMap.debugInterpolatePosition(from, to, 1), same(to));
    expect(MovementLiveMap.debugInterpolatePosition(from, to, 2), same(to));
    expect(
      MovementLiveMap.debugFollowTarget(animationTo: to, routeTip: from),
      same(to),
      reason: 'follow camera must target the pending animation destination',
    );
    expect(
      MovementLiveMap.debugStartMarkerLabel(false),
      'Recorded route begins',
    );
    expect(
      MovementLiveMap.debugStartMarkerLabel(true),
      'Displayed route begins',
    );
  });
}
