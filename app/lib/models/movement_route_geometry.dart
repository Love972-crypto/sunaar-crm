import 'dart:math' as math;

import 'movement_request.dart';

/// One honest discontinuity between two recorded route fixes.
///
/// The endpoints remain visible as evidence, but callers must not draw this as
/// a travelled solid line. Maps may use a warning/dashed connector to explain
/// that the path between the two fixes is unknown.
class MovementRouteGap {
  const MovementRouteGap({
    required this.from,
    required this.to,
    required this.explicit,
    this.duration,
  });

  final MovementTrailPoint from;
  final MovementTrailPoint to;
  final bool explicit;
  final Duration? duration;
}

/// Route geometry split into trustworthy continuous segments plus gap evidence.
class MovementRouteGeometry {
  const MovementRouteGeometry({
    required this.segments,
    required this.gaps,
    required this.excludedPoints,
  });

  final List<List<MovementTrailPoint>> segments;
  final List<MovementRouteGap> gaps;

  /// Points retained in the audit response but not eligible for a solid route
  /// (for example a mock, duplicate/equal-time, or server-rejected leg).
  final List<MovementTrailPoint> excludedPoints;

  Iterable<MovementTrailPoint> get routePoints => segments.expand((s) => s);
}

/// Shared, pure route segmentation used by both live and completed-trip maps.
class MovementRouteSegmenter {
  const MovementRouteSegmenter._();

  /// A missing-fix safety boundary for old payloads and incremental cursor
  /// merges. Even new server metadata can become stale for an already-fetched
  /// neighbour when an older device fix is inserted later, so elapsed time is
  /// always rechecked after honoring explicit eligibility/break flags.
  static Duration gapThreshold(int expectedIntervalS) => Duration(
    milliseconds: math.max(30000, math.max(1, expectedIntervalS) * 2500),
  );

  static bool isEligible(MovementTrailPoint point) =>
      point.routeEligible &&
      point.isMock != true &&
      (point.accuracyM == null || point.accuracyM! <= 150);

  static bool shouldBreakBetween(
    MovementTrailPoint previous,
    MovementTrailPoint current, {
    required int expectedIntervalS,
  }) {
    if (current.routeBreakBefore ||
        !isEligible(previous) ||
        !isEligible(current)) {
      return true;
    }
    final previousId = previous.id;
    if (previousId != null && current.compactedContinuityFromId == previousId) {
      return false;
    }
    final previousAt = previous.recordedAt;
    final currentAt = current.recordedAt;
    if (previousAt == null || currentAt == null) return true;
    final elapsed = currentAt.toUtc().difference(previousAt.toUtc());
    return elapsed <= Duration.zero ||
        elapsed > gapThreshold(expectedIntervalS);
  }

  static MovementRouteGeometry build(
    Iterable<MovementTrailPoint> source, {
    required int expectedIntervalS,
  }) {
    final segments = <List<MovementTrailPoint>>[];
    final gaps = <MovementRouteGap>[];
    final excluded = <MovementTrailPoint>[];
    var current = <MovementTrailPoint>[];
    MovementTrailPoint? previousEligible;
    var excludedSincePrevious = false;

    void closeCurrent() {
      if (current.isNotEmpty) {
        segments.add(List<MovementTrailPoint>.unmodifiable(current));
        current = <MovementTrailPoint>[];
      }
    }

    for (final point in source) {
      if (!isEligible(point)) {
        excluded.add(point);
        excludedSincePrevious = previousEligible != null;
        closeCurrent();
        continue;
      }

      final previous = previousEligible;
      final explicitBreak = point.routeBreakBefore || excludedSincePrevious;
      final breaks =
          previous != null &&
          (explicitBreak ||
              shouldBreakBetween(
                previous,
                point,
                expectedIntervalS: expectedIntervalS,
              ));
      if (breaks) {
        closeCurrent();
        final previousAt = previous.recordedAt;
        final currentAt = point.recordedAt;
        final duration = previousAt != null && currentAt != null
            ? currentAt.toUtc().difference(previousAt.toUtc())
            : null;
        gaps.add(
          MovementRouteGap(
            from: previous,
            to: point,
            explicit: explicitBreak || point.routeBreakBefore,
            duration: duration != null && duration > Duration.zero
                ? duration
                : null,
          ),
        );
      }
      current.add(point);
      previousEligible = point;
      excludedSincePrevious = false;
    }
    closeCurrent();

    return MovementRouteGeometry(
      segments: List<List<MovementTrailPoint>>.unmodifiable(segments),
      gaps: List<MovementRouteGap>.unmodifiable(gaps),
      excludedPoints: List<MovementTrailPoint>.unmodifiable(excluded),
    );
  }
}
