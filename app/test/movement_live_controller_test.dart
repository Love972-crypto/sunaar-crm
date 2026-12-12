import 'dart:async';

import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/movement_route_geometry.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/state/movement_live_controller.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _LiveHandler =
    Future<List<MovementLiveTrip>> Function(String? branchId);
typedef _PointHandler =
    Future<MovementPointPage> Function(String requestId, String? afterId);

class _FakeSource implements MovementLiveDataSource {
  _FakeSource({
    required this.onLive,
    required this.onPoints,
    this.liveServerTime,
  });

  final _LiveHandler onLive;
  final _PointHandler onPoints;
  final DateTime? liveServerTime;
  final List<String?> liveCalls = [];
  final List<({String requestId, String? afterId})> pointCalls = [];

  @override
  Future<MovementLiveBoard> live({String? branchId}) async {
    liveCalls.add(branchId);
    return MovementLiveBoard(
      active: await onLive(branchId),
      serverTime: liveServerTime,
    );
  }

  @override
  Future<MovementPointPage> livePoints(
    String requestId, {
    String? afterId,
    int limit = 500,
  }) {
    pointCalls.add((requestId: requestId, afterId: afterId));
    return onPoints(requestId, afterId);
  }
}

MovementLiveTrip _trip(
  String requestId, {
  String? sessionId,
  double lat = 28.61,
  double lng = 77.20,
  DateTime? at,
}) => MovementLiveTrip(
  requestId: requestId,
  sessionId: sessionId ?? 'session-$requestId',
  userId: 'user-$requestId',
  employeeName: 'Employee $requestId',
  employeeCode: 'EMP$requestId',
  branchName: 'Delhi',
  branchLat: 28.60,
  branchLng: 77.19,
  lastLat: lat,
  lastLng: lng,
  lastPointAt: at ?? DateTime.utc(2026, 7, 10, 10),
);

MovementTrailPoint _point(String id, String at, double lat) =>
    MovementTrailPoint(
      id: id,
      devicePointId: id,
      lat: lat,
      lng: 77.20,
      recordedAt: DateTime.parse(at),
    );

MovementPointPage _page(
  String requestId, {
  String? sessionId,
  String status = 'active',
  String cursor = '0',
  bool hasMore = false,
  bool truncated = false,
  int expected = 5,
  DateTime? serverTime,
  List<MovementTrailPoint> points = const [],
}) => MovementPointPage(
  requestId: requestId,
  sessionId: sessionId ?? 'session-$requestId',
  status: status,
  points: points,
  nextAfterId: cursor,
  hasMore: hasMore,
  historyTruncated: truncated,
  rawPointCount: points.length,
  serverTime: serverTime ?? DateTime.utc(2026, 7, 10, 10, 1),
  expectedIntervalS: expected,
);

MovementLiveController _controller(
  _FakeSource source,
  Stream<String> changes, {
  DateTime Function()? now,
  Duration throttle = const Duration(milliseconds: 20),
  Duration routeRecovery = const Duration(hours: 1),
  Duration endedGrace = const Duration(seconds: 3),
}) => MovementLiveController(
  source,
  changes,
  now: now ?? () => DateTime.utc(2026, 7, 10, 10, 1),
  boardRefreshInterval: const Duration(hours: 1),
  routeRecoveryInterval: routeRecovery,
  pointSignalThrottle: throttle,
  endedRouteGraceInterval: endedGrace,
);

void main() {
  test('late old-branch response cannot overwrite the new scope', () async {
    final changes = StreamController<String>.broadcast(sync: true);
    final a = Completer<List<MovementLiveTrip>>();
    final b = Completer<List<MovementLiveTrip>>();
    final source = _FakeSource(
      onLive: (branch) => branch == 'A' ? a.future : b.future,
      onPoints: (request, after) async => _page(request),
    );
    final controller = _controller(source, changes.stream);
    addTearDown(() {
      controller.dispose();
      changes.close();
    });

    final load = controller.setBranch('A');
    await Future<void>.delayed(Duration.zero);
    final switched = controller.setBranch('B');
    expect(
      controller.trips,
      isEmpty,
      reason: 'old scope is cleared immediately',
    );
    a.complete([_trip('A')]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.trips, isEmpty, reason: 'late A is ignored');
    expect(source.liveCalls, ['A', 'B']);
    b.complete([_trip('B'), _trip('B2')]);
    await Future.wait([load, switched]);

    expect(controller.branchId, 'B');
    expect(controller.trips.map((trip) => trip.requestId), ['B', 'B2']);
  });

  test('same-scope silent failure retains the last good board', () async {
    final changes = StreamController<String>.broadcast();
    var calls = 0;
    final source = _FakeSource(
      onLive: (_) async {
        calls++;
        if (calls == 1) return [_trip('1'), _trip('2')];
        throw StateError('offline');
      },
      onPoints: (request, after) async => _page(request),
    );
    final controller = _controller(source, changes.stream);
    addTearDown(() {
      controller.dispose();
      changes.close();
    });

    await controller.refreshBoard();
    await controller.refreshBoard(silent: true);

    expect(controller.trips, hasLength(2));
    expect(controller.boardDelayed, isTrue);
    expect(controller.boardError, isNull);
  });

  test(
    'an invalidation during a board fetch queues exactly one follow-up',
    () async {
      final changes = StreamController<String>.broadcast();
      final first = Completer<List<MovementLiveTrip>>();
      final second = Completer<List<MovementLiveTrip>>();
      var calls = 0;
      final source = _FakeSource(
        onLive: (_) {
          calls++;
          return calls == 1 ? first.future : second.future;
        },
        onPoints: (request, after) async => _page(request),
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() {
        controller.dispose();
        changes.close();
      });

      final pending = controller.refreshBoard(silent: true);
      controller.refreshBoard(silent: true);
      controller.refreshBoard(silent: true);
      expect(calls, 1);
      first.complete([_trip('1'), _trip('2')]);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
      second.complete([_trip('1'), _trip('2')]);
      await pending;
      expect(calls, 2);
    },
  );

  test(
    'cursor merge dedupes replay, sorts timestamp/id and never regresses tip',
    () async {
      final changes = StreamController<String>.broadcast();
      var calls = 0;
      final source = _FakeSource(
        onLive: (_) async => [_trip('1'), _trip('2')],
        onPoints: (request, after) async {
          calls++;
          if (calls == 1) {
            return _page(
              request,
              cursor: '20',
              truncated: true,
              expected: 30,
              points: [
                _point('10', '2026-07-10T10:10:00Z', 28.61),
                _point('20', '2026-07-10T10:20:00Z', 28.62),
              ],
            );
          }
          return _page(
            request,
            cursor: '22',
            points: [
              _point('20', '2026-07-10T10:20:00Z', 28.62),
              _point('21', '2026-07-10T10:05:00Z', 28.605),
              _point('22', '2026-07-10T10:30:00Z', 28.63),
            ],
          );
        },
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() {
        controller.dispose();
        changes.close();
      });

      await controller.selectTrip(_trip('1'));
      expect(controller.selectedPoints.map((point) => point.id), ['10', '20']);
      expect(
        controller.selectedLatestRecordedAt,
        DateTime.parse('2026-07-10T10:20:00Z'),
      );
      await controller.refreshSelected();

      expect(controller.selectedPoints.map((point) => point.id), [
        '21',
        '10',
        '20',
        '22',
      ]);
      expect(
        controller.selectedLatestRecordedAt,
        DateTime.parse('2026-07-10T10:30:00Z'),
      );
      expect(controller.nextAfterId, '22');
      expect(
        controller.historyTruncated,
        isTrue,
        reason: 'snapshot honesty persists',
      );
      expect(
        controller.expectedIntervalS,
        5,
        reason: 'latest server cadence wins',
      );
    },
  );

  test(
    'session mismatch discards the old cursor and restarts an initial snapshot',
    () async {
      final changes = StreamController<String>.broadcast();
      var calls = 0;
      final source = _FakeSource(
        onLive: (_) async => [_trip('1', sessionId: 'session-old')],
        onPoints: (request, after) async {
          calls++;
          if (calls == 1) {
            return _page(
              request,
              sessionId: 'session-old',
              cursor: '10',
              points: [_point('10', '2026-07-10T10:10:00Z', 28.61)],
            );
          }
          if (calls == 2) {
            return _page(
              request,
              sessionId: 'session-new',
              cursor: '20',
              points: [_point('20', '2026-07-10T10:20:00Z', 28.62)],
            );
          }
          expect(after, isNull, reason: 'new session starts without after_id');
          return _page(
            request,
            sessionId: 'session-new',
            cursor: '30',
            points: [_point('30', '2026-07-10T10:30:00Z', 28.63)],
          );
        },
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() async {
        controller.dispose();
        await changes.close();
      });

      await controller.selectTrip(_trip('1', sessionId: 'session-old'));
      await controller.refreshSelected();

      expect(source.pointCalls.map((call) => call.afterId), [null, '10', null]);
      expect(controller.selectedSessionId, 'session-new');
      expect(controller.selectedTrip?.sessionId, 'session-new');
      expect(controller.selectedPoints.map((point) => point.id), ['30']);
      expect(controller.nextAfterId, '30');
    },
  );

  test('route sync state and freshness use the server clock', () async {
    final changes = StreamController<String>.broadcast();
    final firstPage = Completer<MovementPointPage>();
    var pointCalls = 0;
    final localNow = DateTime.utc(2026, 7, 10, 7);
    final source = _FakeSource(
      liveServerTime: DateTime.utc(2026, 7, 10, 10),
      onLive: (_) async => [_trip('1'), _trip('2')],
      onPoints: (request, after) {
        pointCalls++;
        if (pointCalls == 1) return firstPage.future;
        throw StateError('offline');
      },
    );
    final controller = _controller(source, changes.stream, now: () => localNow);
    addTearDown(() async {
      controller.dispose();
      await changes.close();
    });

    await controller.refreshBoard();
    expect(controller.serverClockOffset, const Duration(hours: 3));
    final selection = controller.selectTrip(_trip('1'));
    await Future<void>.delayed(Duration.zero);
    expect(controller.routeInFlight, isTrue);
    expect(controller.routeSyncState, MovementRouteSyncState.updating);

    firstPage.complete(
      _page(
        '1',
        cursor: '1',
        serverTime: DateTime.utc(2026, 7, 10, 10, 0, 5),
        points: [_point('1', '2026-07-10T10:00:00Z', 28.61)],
      ),
    );
    await selection;

    expect(controller.currentTime, DateTime.utc(2026, 7, 10, 10, 0, 5));
    expect(controller.lastRouteSuccessAt, controller.currentTime);
    expect(controller.routeSyncState, MovementRouteSyncState.live);
    await controller.refreshSelected();
    expect(controller.routeSyncState, MovementRouteSyncState.delayed);
  });

  test('selected GPS freshness is separate from cursor sync health', () {
    final now = DateTime.utc(2026, 7, 10, 10);

    expect(
      MovementLiveController.gpsStateFor(null, now: now, expectedIntervalS: 5),
      MovementSelectedGpsState.noGps,
    );
    expect(
      MovementLiveController.gpsStateFor(
        now.subtract(const Duration(seconds: 90)),
        now: now,
        expectedIntervalS: 5,
      ),
      MovementSelectedGpsState.fresh,
    );
    expect(
      MovementLiveController.gpsStateFor(
        now.subtract(const Duration(minutes: 3)),
        now: now,
        expectedIntervalS: 5,
      ),
      MovementSelectedGpsState.stale,
    );
  });

  test(
    'long route compaction is deterministic and preserves shape endpoints',
    () {
      final started = DateTime.utc(2026, 7, 10);
      final points = List<MovementTrailPoint>.generate(10001, (index) {
        final spike = index == 5000 ? 1.0 : 0.0;
        return MovementTrailPoint(
          id: '$index',
          devicePointId: '$index',
          lat: 28 + index / 100000 + spike,
          lng: 77 + index / 100000,
          recordedAt: started.add(Duration(seconds: index)),
        );
      });

      final first = MovementLiveController.compactRoutePoints(points);
      final second = MovementLiveController.compactRoutePoints(points);

      expect(first, hasLength(MovementLiveController.maxSelectedRoutePoints));
      expect(first.first, same(points.first));
      expect(first.last, same(points.last));
      expect(first.map((point) => point.id), contains('5000'));
      expect(
        first.map((point) => point.id),
        orderedEquals(second.map((point) => point.id)),
      );
    },
  );

  test('route compaction retains both sides of an explicit coverage gap', () {
    final started = DateTime.utc(2026, 7, 10);
    final points = List<MovementTrailPoint>.generate(100, (index) {
      return MovementTrailPoint(
        id: '$index',
        lat: 28 + index / 10000,
        lng: 77,
        recordedAt: started.add(Duration(seconds: index * 5)),
        routeBreakBefore: index == 50,
        routeMetadataPresent: true,
      );
    });

    final compacted = MovementLiveController.compactRoutePoints(
      points,
      maxPoints: 12,
      expectedIntervalS: 5,
    );

    expect(compacted, hasLength(12));
    expect(compacted.map((point) => point.id), containsAll(['49', '50']));
    final geometry = MovementRouteSegmenter.build(
      compacted,
      expectedIntervalS: 5,
    );
    expect(geometry.gaps, hasLength(1));
    expect(geometry.gaps.single.from.id, '49');
    expect(geometry.gaps.single.to.id, '50');
    expect(
      geometry.segments
          .map((segment) => segment.length)
          .reduce((a, b) => a + b),
      compacted.length,
      reason: 'LTTB must not manufacture uncovered spans inside either run',
    );
  });

  test(
    'compacted IDs stay seen while the cursor advances to the true tip',
    () async {
      final changes = StreamController<String>.broadcast();
      final started = DateTime.utc(2026, 7, 10);
      final initial = List<MovementTrailPoint>.generate(3501, (index) {
        return MovementTrailPoint(
          id: '$index',
          devicePointId: '$index',
          lat: 28 + index / 100000,
          lng: 77 + index / 100000,
          recordedAt: started.add(Duration(seconds: index)),
        );
      });
      String? replayId;
      var calls = 0;
      final source = _FakeSource(
        onLive: (_) async => [_trip('1'), _trip('2')],
        onPoints: (request, after) async {
          calls++;
          if (calls == 1) {
            return _page(request, cursor: '3500', points: initial);
          }
          return _page(
            request,
            cursor: '3501',
            points: [
              MovementTrailPoint(
                id: replayId,
                devicePointId: replayId,
                lat: 89,
                lng: 77,
                recordedAt: started.add(
                  Duration(seconds: int.parse(replayId!)),
                ),
              ),
              MovementTrailPoint(
                id: '3501',
                devicePointId: '3501',
                lat: 28.04,
                lng: 77.04,
                recordedAt: started.add(const Duration(seconds: 3501)),
              ),
            ],
          );
        },
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() async {
        controller.dispose();
        await changes.close();
      });

      await controller.selectTrip(_trip('1'));
      expect(controller.historyTruncated, isTrue);
      final retained = controller.selectedPoints
          .map((point) => point.id)
          .toSet();
      replayId = initial
          .map((point) => point.id!)
          .firstWhere((id) => !retained.contains(id));
      await controller.refreshSelected();

      expect(controller.selectedPoints.length, lessThanOrEqualTo(3000));
      expect(controller.selectedPoints.first.id, '0');
      expect(controller.selectedPoints.last.id, '3501');
      expect(
        controller.selectedPoints.any((point) => point.lat == 89),
        isFalse,
      );
      expect(controller.nextAfterId, '3501');
    },
  );

  test(
    'selection epoch rejects a late page from the previous employee',
    () async {
      final changes = StreamController<String>.broadcast();
      final old = Completer<MovementPointPage>();
      final source = _FakeSource(
        onLive: (_) async => [_trip('1'), _trip('2')],
        onPoints: (request, after) {
          if (request == '1') return old.future;
          return Future.value(
            _page(
              request,
              cursor: '2',
              points: [_point('2', '2026-07-10T10:02:00Z', 28.62)],
            ),
          );
        },
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() {
        controller.dispose();
        changes.close();
      });

      final first = controller.selectTrip(_trip('1'));
      await Future<void>.delayed(Duration.zero);
      final second = controller.selectTrip(_trip('2'));
      old.complete(
        _page(
          '1',
          cursor: '1',
          points: [_point('1', '2026-07-10T10:01:00Z', 28.61)],
        ),
      );
      await Future.wait([first, second]);

      expect(controller.selectedRequestId, '2');
      expect(controller.selectedPoints.map((point) => point.id), ['2']);
    },
  );

  test(
    'selected route remains visible when lifecycle board removes an ended trip',
    () async {
      final changes = StreamController<String>.broadcast();
      var boardCall = 0;
      var pointCall = 0;
      final selected = _trip('1');
      final source = _FakeSource(
        onLive: (_) async {
          boardCall++;
          return boardCall == 1 ? [selected, _trip('2')] : [_trip('2')];
        },
        onPoints: (request, after) async {
          pointCall++;
          return _page(
            request,
            status: pointCall == 1 ? 'active' : 'completed',
            cursor: '$pointCall',
            points: [
              _point(
                '$pointCall',
                '2026-07-10T10:0$pointCall:00Z',
                28.61 + pointCall / 100,
              ),
            ],
          );
        },
      );
      final controller = _controller(source, changes.stream);
      addTearDown(() {
        controller.dispose();
        changes.close();
      });

      await controller.refreshBoard();
      await controller.selectTrip(selected);
      await controller.refreshBoard(silent: true);
      await controller.refreshSelected(silent: true);

      expect(controller.trips.map((trip) => trip.requestId), ['2']);
      expect(controller.selectedRequestId, '1');
      expect(controller.selectedEnded, isTrue);
      expect(controller.selectedPoints, hasLength(2));
    },
  );

  test(
    'movement point bursts schedule one throttled trailing selected fetch',
    () async {
      final changes = StreamController<String>.broadcast(sync: true);
      var pointCalls = 0;
      var boardCalls = 0;
      final source = _FakeSource(
        onLive: (_) async {
          boardCalls++;
          return [_trip('1'), _trip('2')];
        },
        onPoints: (request, after) async {
          pointCalls++;
          return _page(request, cursor: '$pointCalls');
        },
      );
      final controller = _controller(
        source,
        changes.stream,
        now: DateTime.now,
        throttle: const Duration(milliseconds: 40),
      );
      addTearDown(() async {
        controller.dispose();
        await changes.close();
      });

      controller.start();
      await Future<void>.delayed(Duration.zero);
      await controller.selectTrip(_trip('1'));
      expect(pointCalls, 1);
      changes.add('movement_points');
      changes.add('movement_points');
      changes.add('movement_points');
      await Future<void>.delayed(const Duration(milliseconds: 70));

      expect(pointCalls, 2);
      expect(
        boardCalls,
        1,
        reason: 'movement_points must never refresh the bounded board',
      );
    },
  );

  test(
    'ended route gets one grace refresh then ignores polling and point signals',
    () async {
      final changes = StreamController<String>.broadcast(sync: true);
      var pointCalls = 0;
      final source = _FakeSource(
        onLive: (_) async => [_trip('1'), _trip('2')],
        onPoints: (request, after) async {
          pointCalls++;
          return _page(
            request,
            status: pointCalls == 1 ? 'active' : 'completed',
            cursor: '$pointCalls',
            points: [
              _point(
                '$pointCalls',
                '2026-07-10T10:0$pointCalls:00Z',
                28.61 + pointCalls / 100,
              ),
            ],
          );
        },
      );
      final controller = _controller(
        source,
        changes.stream,
        now: DateTime.now,
        routeRecovery: const Duration(milliseconds: 20),
        endedGrace: const Duration(milliseconds: 10),
      );
      addTearDown(() async {
        controller.dispose();
        await changes.close();
      });

      controller.start();
      await Future<void>.delayed(Duration.zero);
      await controller.selectTrip(_trip('1'));
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(controller.selectedEnded, isTrue);
      expect(
        pointCalls,
        3,
        reason: 'active, ended, then one final grace fetch',
      );
      changes.add('movement_points');
      changes.add('movement_points');
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(pointCalls, 3);
      expect(controller.selectedPoints, isNotEmpty);
    },
  );

  test('background ignores push and resume reconciles immediately', () async {
    final changes = StreamController<String>.broadcast(sync: true);
    var boardCalls = 0;
    final source = _FakeSource(
      onLive: (_) async {
        boardCalls++;
        return [_trip('1'), _trip('2')];
      },
      onPoints: (request, after) async => _page(request),
    );
    final controller = _controller(source, changes.stream);
    addTearDown(() async {
      controller.dispose();
      await changes.close();
    });

    controller.start();
    await Future<void>.delayed(Duration.zero);
    expect(boardCalls, 1);
    controller.setForeground(false);
    changes.add('movement_live');
    await Future<void>.delayed(Duration.zero);
    expect(boardCalls, 1);
    controller.setForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(boardCalls, 2);
  });
}
