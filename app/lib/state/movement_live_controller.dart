import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/movement_request.dart';
import '../models/movement_route_geometry.dart';
import '../services/movement_api.dart';

typedef MovementClock = DateTime Function();

enum MovementRouteSyncState { live, updating, delayed }

enum MovementSelectedGpsState { fresh, stale, noGps }

/// Owns the live board and one selected trip's cursor trail.
///
/// SSE is deliberately signal-only. `movement_points` and `movement_live`
/// invalidate the RBAC-scoped REST views, while independent timers guarantee
/// recovery if a proxy buffers or drops the stream.
class MovementLiveController extends ChangeNotifier {
  MovementLiveController(
    this._dataSource,
    this._realtimeChanges, {
    MovementClock? now,
    this.boardRefreshInterval = const Duration(seconds: 20),
    this.routeRecoveryInterval = const Duration(seconds: 5),
    this.pointSignalThrottle = const Duration(milliseconds: 2500),
    this.endedRouteGraceInterval = const Duration(seconds: 3),
  }) : _now = now ?? DateTime.now;

  final MovementLiveDataSource _dataSource;
  final Stream<String> _realtimeChanges;
  final MovementClock _now;
  final Duration boardRefreshInterval;
  final Duration routeRecoveryInterval;
  final Duration pointSignalThrottle;
  final Duration endedRouteGraceInterval;

  static const int maxSelectedRoutePoints = 3000;

  StreamSubscription<String>? _realtimeSubscription;
  Timer? _boardTimer;
  Timer? _routeTimer;
  Timer? _routeSignalTimer;
  Timer? _endedFinalRefreshTimer;
  bool _endedFinalRefreshPending = false;
  bool _started = false;
  bool _foreground = true;
  bool _disposed = false;

  List<MovementLiveTrip> _trips = const [];
  List<MovementLiveTrip> get trips => _trips;
  String? _branchId;
  String? get branchId => _branchId;
  bool _initialLoading = true;
  bool get initialLoading => _initialLoading;
  bool _boardRefreshing = false;
  bool get boardRefreshing => _boardRefreshing;
  bool _boardDelayed = false;
  bool get boardDelayed => _boardDelayed;
  String? _boardError;
  String? get boardError => _boardError;
  DateTime? _lastBoardSuccessAt;
  DateTime? get lastBoardSuccessAt => _lastBoardSuccessAt;

  MovementLiveTrip? _selectedTrip;
  MovementLiveTrip? get selectedTrip => _selectedTrip;
  String? get selectedRequestId => _selectedTrip?.requestId;
  String? _selectedSessionId;
  String? get selectedSessionId => _selectedSessionId;
  String? _selectedStatus;
  String? get selectedStatus => _selectedStatus;
  bool get selectedEnded =>
      _selectedStatus != null && _selectedStatus != 'active';
  bool _followSelected = false;
  bool get followSelected => _followSelected;

  final Map<String, MovementTrailPoint> _pointsById = {};
  final Set<String> _seenPointIds = {};
  List<MovementTrailPoint> _selectedPoints = const [];
  List<MovementTrailPoint> get selectedPoints => _selectedPoints;
  String? _nextAfterId;
  String? get nextAfterId => _nextAfterId;
  bool _routeLoading = false;
  bool get routeLoading => _routeLoading;
  bool _routeRefreshing = false;
  bool get routeRefreshing => _routeRefreshing;
  bool _routeInFlight = false;
  bool get routeInFlight => _routeInFlight;
  bool _routeDelayed = false;
  bool get routeDelayed => _routeDelayed;
  String? _routeError;
  String? get routeError => _routeError;
  bool _historyTruncated = false;
  bool get historyTruncated => _historyTruncated;
  int _rawPointCount = 0;
  int get rawPointCount => _rawPointCount;
  int _expectedIntervalS = 5;
  int get expectedIntervalS => _expectedIntervalS;
  DateTime? _serverTime;
  DateTime? get serverTime => _serverTime;
  Duration? _serverClockOffset;
  Duration? get serverClockOffset => _serverClockOffset;
  DateTime get currentTime =>
      _now().toUtc().add(_serverClockOffset ?? Duration.zero);
  DateTime? _lastRouteSuccessAt;
  DateTime? get lastRouteSuccessAt => _lastRouteSuccessAt;
  DateTime? _lastRouteRequestAt;

  MovementRouteSyncState get routeSyncState {
    if (_routeError != null || _routeDelayed) {
      return MovementRouteSyncState.delayed;
    }
    if (_routeInFlight || _lastRouteSuccessAt == null) {
      return MovementRouteSyncState.updating;
    }
    final elapsed = currentTime.difference(_lastRouteSuccessAt!);
    final seconds = (_expectedIntervalS * 3).clamp(15, 300);
    if (!selectedEnded && elapsed > Duration(seconds: seconds)) {
      return MovementRouteSyncState.delayed;
    }
    return MovementRouteSyncState.live;
  }

  MovementSelectedGpsState get selectedGpsState => gpsStateFor(
    selectedLatestRecordedAt,
    now: currentTime,
    expectedIntervalS: _expectedIntervalS,
  );

  @visibleForTesting
  static MovementSelectedGpsState gpsStateFor(
    DateTime? recordedAt, {
    required DateTime now,
    required int expectedIntervalS,
  }) {
    if (recordedAt == null) return MovementSelectedGpsState.noGps;
    final staleAfterSeconds = (expectedIntervalS * 3).clamp(120, 1800);
    final age = now.toUtc().difference(recordedAt.toUtc());
    return age <= Duration(seconds: staleAfterSeconds)
        ? MovementSelectedGpsState.fresh
        : MovementSelectedGpsState.stale;
  }

  int _scopeEpoch = 0;
  int _selectionEpoch = 0;
  Future<void>? _boardDrain;
  Future<void>? _routeDrain;
  bool _boardDirty = false;
  bool _routeDirty = false;
  bool _boardQueuedVisible = false;
  bool _routeQueuedVisible = false;
  bool _autoSelectAllowed = true;

  /// Begin push + fallback recovery and perform the first board load.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _realtimeSubscription = _realtimeChanges.listen(_onRealtime);
    _armTimers();
    unawaited(refreshBoard());
  }

  /// Page lifecycle hook. No timer wakes the server while the page/app is not
  /// foregrounded; resume immediately reconciles both board and selected route.
  void setForeground(bool foreground) {
    if (_foreground == foreground || _disposed) return;
    _foreground = foreground;
    if (!foreground) {
      _boardTimer?.cancel();
      _boardTimer = null;
      _routeTimer?.cancel();
      _routeTimer = null;
      _routeSignalTimer?.cancel();
      _routeSignalTimer = null;
      _endedFinalRefreshTimer?.cancel();
      _endedFinalRefreshTimer = null;
      return;
    }
    _armTimers();
    unawaited(refreshBoard(silent: true));
    if (_selectedTrip != null && !selectedEnded) {
      unawaited(refreshSelected(silent: true));
    } else {
      _scheduleEndedFinalRefresh();
    }
  }

  void _armTimers() {
    if (!_started || !_foreground || _disposed) return;
    _boardTimer ??= Timer.periodic(
      boardRefreshInterval,
      (_) => unawaited(refreshBoard(silent: true)),
    );
    _armRouteTimer();
    _scheduleEndedFinalRefresh();
  }

  void _armRouteTimer() {
    if (!_started || !_foreground || _disposed) return;
    if (_selectedTrip == null || selectedEnded) return;
    _routeTimer ??= Timer.periodic(
      routeRecoveryInterval,
      (_) => unawaited(refreshSelected(silent: true)),
    );
  }

  void _onRealtime(String resource) {
    if (!_foreground || _disposed) return;
    if (resource == 'movement_points') {
      // Point fan-out is tenant-wide and can be noisy. Only the deliberately
      // selected cursor recovers here; the bounded board uses lifecycle push,
      // manual refresh, and its 20-second fallback.
      _scheduleSelectedPointSignal();
    } else if (resource == 'movement_live') {
      // Start/complete/force-stop/consent lifecycle.
      unawaited(refreshBoard(silent: true));
      if (_selectedTrip != null && !selectedEnded) {
        unawaited(refreshSelected(silent: true));
      }
    }
  }

  void _scheduleSelectedPointSignal() {
    if (_selectedTrip == null || selectedEnded || _disposed || !_foreground) {
      return;
    }
    final last = _lastRouteRequestAt;
    final elapsed = last == null
        ? pointSignalThrottle
        : _now().difference(last);
    if (last == null || elapsed >= pointSignalThrottle) {
      unawaited(refreshSelected(silent: true));
      return;
    }
    if (_routeSignalTimer != null) return;
    final remaining = pointSignalThrottle - elapsed;
    _routeSignalTimer = Timer(remaining, () {
      _routeSignalTimer = null;
      if (_foreground &&
          _selectedTrip != null &&
          !selectedEnded &&
          !_disposed) {
        unawaited(refreshSelected(silent: true));
      }
    });
  }

  /// Switches the server scope. Old-scope positions are cleared immediately;
  /// last-good retention applies only to refresh failures in the same scope.
  Future<void> setBranch(String? branchId) {
    if (_branchId == branchId || _disposed) return Future.value();
    _branchId = branchId;
    _scopeEpoch++;
    _autoSelectAllowed = true;
    _trips = const [];
    _initialLoading = true;
    _boardRefreshing = false;
    _boardDelayed = false;
    _boardError = null;
    _lastBoardSuccessAt = null;
    _clearSelection(notify: false, userInitiated: false);
    _notify();
    return refreshBoard();
  }

  Future<void> refreshBoard({bool silent = false}) {
    if (_disposed) return Future.value();
    final active = _boardDrain;
    if (active != null) {
      _boardDirty = true;
      _boardQueuedVisible = _boardQueuedVisible || !silent;
      return active;
    }
    final drain = _runBoardDrain(silent);
    _boardDrain = drain;
    return drain;
  }

  Future<void> _runBoardDrain(bool firstSilent) async {
    var silent = firstSilent;
    try {
      do {
        _boardDirty = false;
        _boardQueuedVisible = false;
        await _loadBoardOnce(silent: silent);
        silent = !_boardQueuedVisible;
      } while (_boardDirty && !_disposed);
    } finally {
      _boardDrain = null;
    }
  }

  Future<void> _loadBoardOnce({required bool silent}) async {
    final epoch = _scopeEpoch;
    final requestedBranch = _branchId;
    if (!silent) {
      _initialLoading = _trips.isEmpty;
      _boardRefreshing = _trips.isNotEmpty;
      _boardError = null;
      _notify();
    }
    try {
      final board = await _dataSource.live(branchId: requestedBranch);
      if (_disposed || epoch != _scopeEpoch || requestedBranch != _branchId) {
        return;
      }
      final trips = board.active;
      _syncServerClock(board.serverTime);
      _trips = List.unmodifiable(trips);
      _initialLoading = false;
      _boardRefreshing = false;
      _boardDelayed = false;
      _boardError = null;
      _lastBoardSuccessAt = currentTime;

      final selected = _selectedTrip;
      MovementLiveTrip? replacement;
      if (selected != null) {
        for (final trip in trips) {
          if (trip.requestId == selected.requestId) {
            replacement = trip;
            break;
          }
        }
        if (replacement != null) {
          if (replacement.sessionId == selected.sessionId) {
            _selectedTrip = replacement;
          } else {
            unawaited(selectTrip(replacement));
          }
        }
      }
      _notify();

      if (_selectedTrip == null && _autoSelectAllowed && trips.length == 1) {
        _autoSelectAllowed = false;
        unawaited(selectTrip(trips.first));
      }
    } catch (error) {
      if (_disposed || epoch != _scopeEpoch || requestedBranch != _branchId) {
        return;
      }
      _initialLoading = false;
      _boardRefreshing = false;
      if (_trips.isNotEmpty) {
        _boardDelayed = true;
      } else {
        _boardError = _friendlyBoardError(error);
      }
      _notify();
    }
  }

  /// Select one route. The same request/session is idempotent and simply turns
  /// follow back on; a new selection invalidates every outstanding cursor page.
  Future<void> selectTrip(MovementLiveTrip trip) {
    if (_disposed) return Future.value();
    if (_selectedTrip?.requestId == trip.requestId &&
        _selectedTrip?.sessionId == trip.sessionId) {
      _selectedTrip = trip;
      setFollowSelected(true);
      _armRouteTimer();
      return _selectedPoints.isEmpty ? refreshSelected() : Future.value();
    }
    _selectionEpoch++;
    _autoSelectAllowed = false;
    _selectedTrip = trip;
    _selectedSessionId = trip.sessionId;
    _selectedStatus = 'active';
    _followSelected = true;
    _pointsById.clear();
    _seenPointIds.clear();
    _selectedPoints = const [];
    _nextAfterId = null;
    _routeLoading = true;
    _routeRefreshing = false;
    _routeInFlight = false;
    _routeDelayed = false;
    _routeError = null;
    _historyTruncated = false;
    _rawPointCount = 0;
    _expectedIntervalS = 5;
    _lastRouteSuccessAt = null;
    _lastRouteRequestAt = null;
    _routeSignalTimer?.cancel();
    _routeSignalTimer = null;
    _endedFinalRefreshTimer?.cancel();
    _endedFinalRefreshTimer = null;
    _endedFinalRefreshPending = false;
    _armRouteTimer();
    _notify();
    return refreshSelected();
  }

  void clearSelection() => _clearSelection(notify: true, userInitiated: true);

  void _clearSelection({required bool notify, required bool userInitiated}) {
    _selectionEpoch++;
    if (userInitiated) _autoSelectAllowed = false;
    _selectedTrip = null;
    _selectedSessionId = null;
    _selectedStatus = null;
    _followSelected = false;
    _pointsById.clear();
    _seenPointIds.clear();
    _selectedPoints = const [];
    _nextAfterId = null;
    _routeLoading = false;
    _routeRefreshing = false;
    _routeInFlight = false;
    _routeDelayed = false;
    _routeError = null;
    _historyTruncated = false;
    _rawPointCount = 0;
    _expectedIntervalS = 5;
    _lastRouteSuccessAt = null;
    _lastRouteRequestAt = null;
    _routeSignalTimer?.cancel();
    _routeSignalTimer = null;
    _routeTimer?.cancel();
    _routeTimer = null;
    _endedFinalRefreshTimer?.cancel();
    _endedFinalRefreshTimer = null;
    _endedFinalRefreshPending = false;
    if (notify) _notify();
  }

  void setFollowSelected(bool value) {
    if (_selectedTrip == null || _followSelected == value || _disposed) return;
    _followSelected = value;
    _notify();
  }

  Future<void> refreshSelected({bool silent = false}) {
    if (_disposed || _selectedTrip == null) return Future.value();
    final active = _routeDrain;
    if (active != null) {
      _routeDirty = true;
      _routeQueuedVisible = _routeQueuedVisible || !silent;
      return active;
    }
    final drain = _runRouteDrain(silent);
    _routeDrain = drain;
    return drain;
  }

  Future<void> _runRouteDrain(bool firstSilent) async {
    var silent = firstSilent;
    try {
      do {
        _routeDirty = false;
        _routeQueuedVisible = false;
        final hasMore = await _loadRouteOnce(silent: silent);
        if (hasMore) _routeDirty = true;
        silent = !_routeQueuedVisible;
      } while (_routeDirty && _selectedTrip != null && !_disposed);
    } finally {
      _routeDrain = null;
    }
  }

  Future<bool> _loadRouteOnce({required bool silent}) async {
    final epoch = _selectionEpoch;
    final requestId = _selectedTrip?.requestId;
    final afterId = _nextAfterId;
    if (requestId == null) return false;
    _routeInFlight = true;
    _routeLoading = _selectedPoints.isEmpty;
    _routeRefreshing = _selectedPoints.isNotEmpty;
    if (!silent) _routeError = null;
    _notify();
    _lastRouteRequestAt = _now();
    try {
      final page = await _dataSource.livePoints(requestId, afterId: afterId);
      if (_disposed ||
          epoch != _selectionEpoch ||
          requestId != _selectedTrip?.requestId) {
        return false;
      }
      if (page.requestId.isNotEmpty && page.requestId != requestId) {
        throw const FormatException('Movement point page request mismatch');
      }

      final pageSessionId = page.sessionId;
      final expectedSessionId = _selectedSessionId;
      if (pageSessionId != null &&
          expectedSessionId != null &&
          pageSessionId != expectedSessionId) {
        // A lifecycle rollover raced an old cursor request. Never merge two
        // sessions: discard all route state and immediately restart with an
        // absent after_id against the newly authoritative session.
        _pointsById.clear();
        _seenPointIds.clear();
        _selectedPoints = const [];
        _nextAfterId = null;
        _selectedSessionId = pageSessionId;
        _selectedTrip = _selectedTrip?.withSessionId(pageSessionId);
        _selectedStatus = page.status;
        _historyTruncated = false;
        _rawPointCount = 0;
        _expectedIntervalS = page.expectedIntervalS;
        _serverTime = page.serverTime;
        _syncServerClock(page.serverTime);
        _routeLoading = true;
        _routeRefreshing = false;
        _routeInFlight = false;
        _routeDelayed = false;
        _routeError = null;
        _lastRouteSuccessAt = null;
        _notify();
        return true;
      }

      final wasEnded = selectedEnded;
      for (final point in page.points) {
        final id = point.id;
        if (id != null && id.isNotEmpty && _seenPointIds.add(id)) {
          _pointsById[id] = point;
        }
      }
      final merged = _pointsById.values.toList()..sort(compareTrailPoints);
      final display = compactRoutePoints(
        merged,
        expectedIntervalS: page.expectedIntervalS,
      );
      final clientCompacted = display.length != _pointsById.length;
      if (clientCompacted) {
        _pointsById
          ..clear()
          ..addEntries(display.map((point) => MapEntry(point.id!, point)));
      }
      _selectedPoints = List.unmodifiable(display);
      _selectedSessionId = page.sessionId ?? _selectedSessionId;
      _selectedStatus = page.status ?? _selectedStatus;
      _historyTruncated =
          _historyTruncated || page.historyTruncated || clientCompacted;
      _rawPointCount = page.rawPointCount;
      _expectedIntervalS = page.expectedIntervalS;
      _serverTime = page.serverTime;
      _syncServerClock(page.serverTime);
      _routeLoading = false;
      _routeRefreshing = false;
      _routeInFlight = false;
      _routeDelayed = false;
      _routeError = null;
      _lastRouteSuccessAt = currentTime;
      _updateEndedRouteRecovery(wasEnded: wasEnded);

      final next = page.nextAfterId;
      final cursorAdvanced = next.isNotEmpty && next != afterId;
      if (cursorAdvanced || _nextAfterId == null) _nextAfterId = next;
      _notify();
      // Never spin forever if a malformed server page says has_more without
      // advancing its insertion cursor.
      return page.hasMore && cursorAdvanced;
    } catch (error) {
      if (_disposed ||
          epoch != _selectionEpoch ||
          requestId != _selectedTrip?.requestId) {
        return false;
      }
      _routeLoading = false;
      _routeRefreshing = false;
      _routeInFlight = false;
      if (_selectedPoints.isNotEmpty) {
        _routeDelayed = true;
      } else {
        _routeError = _friendlyRouteError(error);
      }
      _notify();
      return false;
    }
  }

  void _updateEndedRouteRecovery({required bool wasEnded}) {
    if (!selectedEnded) {
      _endedFinalRefreshTimer?.cancel();
      _endedFinalRefreshTimer = null;
      _endedFinalRefreshPending = false;
      _armRouteTimer();
      return;
    }

    _routeTimer?.cancel();
    _routeTimer = null;
    _routeSignalTimer?.cancel();
    _routeSignalTimer = null;
    if (!wasEnded) _endedFinalRefreshPending = true;
    _scheduleEndedFinalRefresh();
  }

  void _scheduleEndedFinalRefresh() {
    if (!_endedFinalRefreshPending ||
        _endedFinalRefreshTimer != null ||
        !_started ||
        !_foreground ||
        _disposed ||
        _selectedTrip == null ||
        !selectedEnded) {
      return;
    }
    final epoch = _selectionEpoch;
    final requestId = _selectedTrip!.requestId;
    final sessionId = _selectedSessionId;
    _endedFinalRefreshTimer = Timer(endedRouteGraceInterval, () {
      _endedFinalRefreshTimer = null;
      if (_disposed ||
          !_foreground ||
          epoch != _selectionEpoch ||
          requestId != _selectedTrip?.requestId ||
          sessionId != _selectedSessionId ||
          !selectedEnded) {
        return;
      }
      _endedFinalRefreshPending = false;
      unawaited(refreshSelected(silent: true));
    });
  }

  DateTime? get selectedLatestRecordedAt {
    DateTime? latest = _selectedPoints.isEmpty
        ? null
        : _selectedPoints.last.recordedAt;
    final board = _selectedTrip?.lastRecordedAt ?? _selectedTrip?.lastPointAt;
    if (board != null && (latest == null || board.isAfter(latest))) {
      latest = board;
    }
    return latest;
  }

  /// Chronological order with the DB id as the deterministic tie-breaker.
  @visibleForTesting
  static int compareTrailPoints(
    MovementTrailPoint left,
    MovementTrailPoint right,
  ) {
    final byTime = left.recordedAt!.compareTo(right.recordedAt!);
    if (byTime != 0) return byTime;
    return compareDecimalIds(left.id!, right.id!);
  }

  @visibleForTesting
  static int compareDecimalIds(String left, String right) {
    final l = BigInt.tryParse(left);
    final r = BigInt.tryParse(right);
    if (l != null && r != null) return l.compareTo(r);
    return left.compareTo(right);
  }

  /// Bounds map/polyline work while preserving the first fix, the true newest
  /// tip, and high-area turns. IDs already seen remain tracked separately, so a
  /// replay cannot re-inflate a compacted route and the insertion cursor stays
  /// wholly server-authoritative.
  @visibleForTesting
  static List<MovementTrailPoint> compactRoutePoints(
    List<MovementTrailPoint> points, {
    int maxPoints = maxSelectedRoutePoints,
    int expectedIntervalS = 5,
  }) {
    if (maxPoints <= 0 || points.isEmpty) return const [];
    if (points.length <= maxPoints) return List.of(points);
    if (maxPoints == 1) return [points.last];
    if (maxPoints == 2) return [points.first, points.last];

    final sampled = <MovementTrailPoint>[points.first];
    final bucketWidth = (points.length - 2) / (maxPoints - 2);
    var anchorIndex = 0;

    for (var bucket = 0; bucket < maxPoints - 2; bucket++) {
      final averageStart = (((bucket + 1) * bucketWidth).floor() + 1)
          .clamp(1, points.length - 1)
          .toInt();
      final averageEnd = (((bucket + 2) * bucketWidth).floor() + 1)
          .clamp(averageStart + 1, points.length)
          .toInt();
      var averageLat = 0.0;
      var averageLng = 0.0;
      for (var index = averageStart; index < averageEnd; index++) {
        averageLat += points[index].lat;
        averageLng += points[index].lng;
      }
      final averageCount = averageEnd - averageStart;
      averageLat /= averageCount;
      averageLng /= averageCount;

      final rangeStart = ((bucket * bucketWidth).floor() + 1)
          .clamp(1, points.length - 2)
          .toInt();
      final rangeEnd = (((bucket + 1) * bucketWidth).floor() + 1)
          .clamp(rangeStart + 1, points.length - 1)
          .toInt();
      final anchor = points[anchorIndex];
      var selectedIndex = rangeStart;
      var largestArea = -1.0;
      for (var index = rangeStart; index < rangeEnd; index++) {
        final candidate = points[index];
        final area =
            ((anchor.lat - averageLat) * (candidate.lng - anchor.lng) -
                    (anchor.lat - candidate.lat) * (averageLng - anchor.lng))
                .abs();
        if (area > largestArea) {
          largestArea = area;
          selectedIndex = index;
        }
      }
      sampled.add(points[selectedIndex]);
      anchorIndex = selectedIndex;
    }
    sampled.add(points.last);

    // LTTB protects shape, while this union protects forensic boundaries. A
    // simplification must never remove both sides of a server-declared or
    // legacy timestamp-derived gap and leave one convincing solid chord.
    final protected = <String, MovementTrailPoint>{
      points.first.id!: points.first,
      points.last.id!: points.last,
    };
    for (var index = 1; index < points.length; index++) {
      final previous = points[index - 1];
      final current = points[index];
      if (MovementRouteSegmenter.shouldBreakBetween(
            previous,
            current,
            expectedIntervalS: expectedIntervalS,
          ) ||
          !MovementRouteSegmenter.isEligible(previous) ||
          !MovementRouteSegmenter.isEligible(current)) {
        protected[previous.id!] = previous;
        protected[current.id!] = current;
      }
    }
    final retained = <String, MovementTrailPoint>{
      for (final point in sampled) point.id!: point,
      ...protected,
    };
    if (retained.length > maxPoints && protected.length <= maxPoints) {
      for (final point in sampled) {
        if (retained.length <= maxPoints) break;
        if (!protected.containsKey(point.id)) retained.remove(point.id);
      }
    }
    final result = retained.values.toList()..sort(compareTrailPoints);
    return _annotateCompactedContinuity(
      source: points,
      retained: result,
      expectedIntervalS: expectedIntervalS,
    );
  }

  /// Marks only those retained adjacencies that look like time gaps *because*
  /// continuous intermediate fixes were removed by simplification.
  ///
  /// Each proof names its exact retained predecessor. A later cursor insertion
  /// changes that adjacency, so [MovementRouteSegmenter.shouldBreakBetween]
  /// ignores the stale proof and re-applies its timestamp safety check.
  static List<MovementTrailPoint> _annotateCompactedContinuity({
    required List<MovementTrailPoint> source,
    required List<MovementTrailPoint> retained,
    required int expectedIntervalS,
  }) {
    if (retained.length < 2) return retained;
    final sourceIndexById = <String, int>{
      for (var index = 0; index < source.length; index++)
        if (source[index].id case final String id) id: index,
    };
    final annotated = <MovementTrailPoint>[retained.first];

    for (
      var retainedIndex = 1;
      retainedIndex < retained.length;
      retainedIndex++
    ) {
      final previous = annotated.last;
      final current = retained[retainedIndex];
      final previousSourceIndex = previous.id == null
          ? null
          : sourceIndexById[previous.id!];
      final currentSourceIndex = current.id == null
          ? null
          : sourceIndexById[current.id!];
      var sourcePathContinuous =
          previousSourceIndex != null &&
          currentSourceIndex != null &&
          previousSourceIndex < currentSourceIndex;
      if (sourcePathContinuous) {
        for (
          var sourceIndex = previousSourceIndex + 1;
          sourceIndex <= currentSourceIndex;
          sourceIndex++
        ) {
          if (MovementRouteSegmenter.shouldBreakBetween(
            source[sourceIndex - 1],
            source[sourceIndex],
            expectedIntervalS: expectedIntervalS,
          )) {
            sourcePathContinuous = false;
            break;
          }
        }
      }

      final retainedLooksBroken = MovementRouteSegmenter.shouldBreakBetween(
        previous,
        current,
        expectedIntervalS: expectedIntervalS,
      );
      if (sourcePathContinuous && retainedLooksBroken) {
        annotated.add(current.withCompactedContinuityFrom(previous.id));
      } else if (!sourcePathContinuous &&
          current.compactedContinuityFromId == previous.id) {
        // Never leave an old proof attached to an adjacency that the latest
        // source stream no longer proves continuous.
        annotated.add(current.withCompactedContinuityFrom(null));
      } else {
        annotated.add(current);
      }
    }
    return annotated;
  }

  void _syncServerClock(DateTime? serverTime) {
    if (serverTime == null) return;
    final utc = serverTime.toUtc();
    _serverTime = utc;
    _serverClockOffset = utc.difference(_now().toUtc());
  }

  String _friendlyBoardError(Object error) {
    if (error is DioException &&
        (error.type == DioExceptionType.connectionError ||
            error.type == DioExceptionType.connectionTimeout)) {
      return 'Could not reach the server. Check your connection and retry.';
    }
    return 'Could not load the live map. Please try again.';
  }

  String _friendlyRouteError(Object error) {
    if (error is DioException && error.response?.statusCode == 404) {
      return 'This trip is no longer available in your current scope.';
    }
    if (error is DioException &&
        (error.type == DioExceptionType.connectionError ||
            error.type == DioExceptionType.connectionTimeout)) {
      return 'Could not reach the server for this route.';
    }
    return 'Could not load this employee route. Retry to continue.';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _scopeEpoch++;
    _selectionEpoch++;
    _boardTimer?.cancel();
    _routeTimer?.cancel();
    _routeSignalTimer?.cancel();
    _endedFinalRefreshTimer?.cancel();
    _realtimeSubscription?.cancel();
    super.dispose();
  }
}
