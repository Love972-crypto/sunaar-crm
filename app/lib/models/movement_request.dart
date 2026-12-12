/// A movement request (GPStacking Phase 1) — the GET /v1/movement/requests + /requests/:id row.
///
/// The APPROVAL artifact for an out-of-branch field trip. `status` is the single source of truth
/// (pending → approved ; terminals rejected/cancelled); the trip EXECUTION (start/points/complete)
/// is Phase 2 on movement_sessions. Timestamps arrive as ISO strings and are parsed leniently.
class MovementRequest {
  const MovementRequest({
    required this.id,
    required this.requestedByUserId,
    required this.branchId,
    required this.status,
    required this.purpose,
    this.plannedDestination,
    this.plannedStartAt,
    this.plannedEndAt,
    this.decidedByUserId,
    this.decidedAt,
    this.decisionNote,
    this.createdAt,
    this.employeeName,
    this.employeeCode,
    this.branchName,
    this.departmentName,
    this.designationName,
    this.sessionId,
    this.sessionStatus,
    this.sessionStartedAt,
    this.sessionEndedAt,
    this.sessionEndReason,
    this.sessionReviewedAt,
    this.collectorState,
    this.collectorFailureCode,
    this.collectorStartedAt,
    this.collectorLastHeartbeatAt,
  });

  final String id;
  final String requestedByUserId;
  final String branchId;
  final String status; // pending | approved | rejected | cancelled
  final String purpose;
  final String? plannedDestination;
  final DateTime? plannedStartAt;
  final DateTime? plannedEndAt;
  final String? decidedByUserId;
  final DateTime? decidedAt;
  final String? decisionNote; // reject reason too
  final DateTime? createdAt;
  final String? employeeName;
  final String? employeeCode;
  final String? branchName;
  final String? departmentName;
  final String? designationName;
  final String? sessionId;
  final String? sessionStatus;
  final DateTime? sessionStartedAt;
  final DateTime? sessionEndedAt;
  final String? sessionEndReason;
  final DateTime? sessionReviewedAt;
  final String? collectorState;
  final String? collectorFailureCode;
  final DateTime? collectorStartedAt;
  final DateTime? collectorLastHeartbeatAt;

  bool get completionReviewRequired =>
      sessionEndReason == 'employee_completed_review_required' &&
      sessionReviewedAt == null;

  bool get isPending => status == 'pending';
  bool get isApproved => status == 'approved';
  bool get isTerminal => status != 'pending';

  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory MovementRequest.fromJson(Map<String, dynamic> j) => MovementRequest(
    id: j['id'].toString(),
    requestedByUserId: (j['requested_by_user_id'] ?? '').toString(),
    branchId: (j['branch_id'] ?? '').toString(),
    status: (j['status'] ?? 'pending').toString(),
    purpose: (j['purpose'] ?? '').toString(),
    plannedDestination: j['planned_destination']?.toString(),
    plannedStartAt: _dt(j['planned_start_at']),
    plannedEndAt: _dt(j['planned_end_at']),
    decidedByUserId: j['decided_by_user_id']?.toString(),
    decidedAt: _dt(j['decided_at']),
    decisionNote: j['decision_note']?.toString(),
    createdAt: _dt(j['created_at']),
    employeeName: j['employee_name']?.toString(),
    employeeCode: j['employee_code']?.toString(),
    branchName: j['branch_name']?.toString(),
    departmentName: j['department_name']?.toString(),
    designationName: j['designation_name']?.toString(),
    sessionId: j['session_id']?.toString(),
    sessionStatus: j['session_status']?.toString(),
    sessionStartedAt: _dt(j['session_started_at']),
    sessionEndedAt: _dt(j['session_ended_at']),
    sessionEndReason: j['session_end_reason']?.toString(),
    sessionReviewedAt: _dt(j['session_reviewed_at']),
    collectorState: j['collector_state']?.toString(),
    collectorFailureCode: j['collector_failure_code']?.toString(),
    collectorStartedAt: _dt(j['collector_started_at']),
    collectorLastHeartbeatAt: _dt(j['collector_last_heartbeat_at']),
  );
}

/// One breadcrumb GPS fix on a trip's trail (GET /requests/:id/trail → points[]).
class MovementTrailPoint {
  const MovementTrailPoint({
    required this.lat,
    required this.lng,
    this.id,
    this.devicePointId,
    this.recordedAt,
    this.distanceFromBranchM,
    this.speedKmh,
    this.accuracyM,
    this.segmentDistanceM,
    this.routeEligible = true,
    this.routeBreakBefore = false,
    this.routeMetadataPresent = false,
    this.compactedContinuityFromId,
    this.isMock,
  });

  /// Database insertion cursor. It is deliberately a String because Postgres
  /// BIGINT values are not losslessly representable by JavaScript numbers.
  final String? id;
  final String? devicePointId;
  final double lat;
  final double lng;
  final DateTime? recordedAt;
  final int? distanceFromBranchM;
  final double? speedKmh;
  final int? accuracyM;
  final int? segmentDistanceM;

  /// Server-authoritative route eligibility. Ineligible points remain visible
  /// to audit/quality UI but are never connected as a travelled solid line.
  final bool routeEligible;

  /// Starts a new trustworthy route segment at this fix.
  final bool routeBreakBefore;

  /// Distinguishes a new server decision from a legacy payload where route
  /// flags were absent and the client must apply timestamp-gap fallback.
  final bool routeMetadataPresent;

  /// Client-only proof that this retained point follows the identified point
  /// through a continuous run that was simplified for display.
  ///
  /// The predecessor ID is deliberately part of the proof. If a late point is
  /// inserted between the two retained fixes, the IDs no longer match and the
  /// normal timestamp-gap check runs again. This keeps compaction from
  /// inventing gaps without letting stale simplification metadata hide a real
  /// delayed-insertion gap.
  final String? compactedContinuityFromId;

  /// Null means an older payload did not report mock-provider evidence.
  final bool? isMock;

  MovementTrailPoint withCompactedContinuityFrom(String? previousPointId) =>
      MovementTrailPoint(
        id: id,
        devicePointId: devicePointId,
        lat: lat,
        lng: lng,
        recordedAt: recordedAt,
        distanceFromBranchM: distanceFromBranchM,
        speedKmh: speedKmh,
        accuracyM: accuracyM,
        segmentDistanceM: segmentDistanceM,
        routeEligible: routeEligible,
        routeBreakBefore: routeBreakBefore,
        routeMetadataPresent: routeMetadataPresent,
        compactedContinuityFromId: previousPointId,
        isMock: isMock,
      );

  static double? _dn(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
  static int? _iv(dynamic v) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}');

  static bool _validCoordinate(double? lat, double? lng) =>
      lat != null &&
      lng != null &&
      lat.isFinite &&
      lng.isFinite &&
      lat >= -90 &&
      lat <= 90 &&
      lng >= -180 &&
      lng <= 180;

  /// Strict parser used by live maps. Invalid coordinates are dropped instead
  /// of silently becoming (0, 0) and drawing a route across the ocean.
  static MovementTrailPoint? tryFromJson(Map<String, dynamic> j) {
    final lat = _dn(j['lat']);
    final lng = _dn(j['lng']);
    if (!_validCoordinate(lat, lng)) return null;
    return MovementTrailPoint(
      id: j['id']?.toString(),
      devicePointId: j['device_point_id']?.toString(),
      lat: lat!,
      lng: lng!,
      recordedAt: j['recorded_at'] != null
          ? DateTime.tryParse(j['recorded_at'].toString())
          : null,
      distanceFromBranchM: _iv(j['distance_from_branch_m']),
      speedKmh: _dn(j['speed_kmh']),
      accuracyM: _iv(j['gps_accuracy_m']),
      segmentDistanceM: _iv(j['segment_distance_m']),
      routeEligible: j['route_eligible'] != false,
      routeBreakBefore: j['route_break_before'] == true,
      routeMetadataPresent:
          j.containsKey('route_eligible') ||
          j.containsKey('route_break_before'),
      isMock: j.containsKey('is_mock') ? j['is_mock'] == true : null,
    );
  }

  factory MovementTrailPoint.fromJson(Map<String, dynamic> j) =>
      tryFromJson(j) ??
      (throw const FormatException('Invalid movement trail coordinates'));
}

/// The trip EXECUTION row (GET /requests/:id/trail → session). NULL until the request is started.
class MovementSession {
  const MovementSession({
    required this.id,
    required this.status,
    this.branchLat,
    this.branchLng,
    this.startedAt,
    this.endedAt,
    this.endReason,
    this.completionNote,
    this.reviewNote,
    this.reviewedAt,
    this.pointCount = 0,
    this.distanceM = 0,
    this.maxDistanceFromBranchM,
    this.lastPointAt,
    this.collectorState = 'collector_pending',
    this.collectorFailureCode,
    this.collectorStartedAt,
    this.collectorLastHeartbeatAt,
  });

  final String id;
  final String status; // active | completed | force_stopped | auto_completed
  final double? branchLat;
  final double? branchLng;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final String? endReason;
  final String? completionNote;
  final String? reviewNote;
  final DateTime? reviewedAt;
  final int pointCount;
  final int distanceM; // cumulative travelled metres
  final int? maxDistanceFromBranchM;

  bool get completionReviewRequired =>
      endReason == 'employee_completed_review_required' && reviewedAt == null;
  final DateTime? lastPointAt;
  final String collectorState;
  final String? collectorFailureCode;
  final DateTime? collectorStartedAt;
  final DateTime? collectorLastHeartbeatAt;

  bool get isActive => status == 'active';

  static double? _dn(dynamic v) =>
      v == null ? null : (v is num ? v.toDouble() : double.tryParse('$v'));
  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory MovementSession.fromJson(Map<String, dynamic> j) => MovementSession(
    id: (j['id'] ?? '').toString(),
    status: (j['status'] ?? '').toString(),
    branchLat: _dn(j['branch_lat']),
    branchLng: _dn(j['branch_lng']),
    startedAt: _dt(j['started_at']),
    endedAt: _dt(j['ended_at']),
    endReason: j['end_reason']?.toString(),
    completionNote: j['completion_note']?.toString(),
    reviewNote: j['review_note']?.toString(),
    reviewedAt: _dt(j['reviewed_at']),
    pointCount: (j['point_count'] as num?)?.toInt() ?? 0,
    distanceM: (j['distance_m'] as num?)?.toInt() ?? 0,
    maxDistanceFromBranchM: (j['max_distance_from_branch_m'] as num?)?.toInt(),
    lastPointAt: _dt(j['last_point_at']),
    collectorState:
        (j['collector_state'] ??
                ((j['status'] ?? '').toString() == 'active'
                    ? 'collector_pending'
                    : 'stopped'))
            .toString(),
    collectorFailureCode: j['collector_failure_code']?.toString(),
    collectorStartedAt: _dt(j['collector_started_at']),
    collectorLastHeartbeatAt: _dt(j['collector_last_heartbeat_at']),
  );
}

/// One derived timeline entry (GET /requests/:id/trail → activity[]) — a REAL movement event
/// (start / move-tier / stop / GPS lost-restored / end). Transport mode + device-state events are a
/// deferred phase, so this never carries a fabricated "driving" / "battery-saver" entry.
class MovementActivityEvent {
  const MovementActivityEvent({
    required this.type,
    this.at,
    this.endAt,
    this.durationS,
    this.lat,
    this.lng,
    this.distanceM,
    this.distanceFromBranchM,
    this.avgSpeedKmh,
    this.maxSpeedKmh,
    this.accuracyM,
    this.lowAccuracy = false,
    this.isLong = false,
    this.activity,
    this.label = '',
    this.detail,
    this.address,
  });

  final String type; // started | move | stop | gps_lost | gps_restored | ended
  final DateTime? at;
  final DateTime? endAt;
  final int? durationS;
  final double? lat;
  final double? lng;
  final int? distanceM;
  final int? distanceFromBranchM;
  final double? avgSpeedKmh;
  final double? maxSpeedKmh;
  final int? accuracyM;
  final bool lowAccuracy;
  final bool isLong;
  final String? activity; // walk | move | fast (only for type=move)
  final String label;
  final String? detail;
  final String? address; // reverse-geocoded (stops) — a short human address

  static double? _dn(dynamic v) =>
      v == null ? null : (v is num ? v.toDouble() : double.tryParse('$v'));
  static int? _iv(dynamic v) =>
      v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory MovementActivityEvent.fromJson(Map<String, dynamic> j) =>
      MovementActivityEvent(
        type: (j['type'] ?? '').toString(),
        at: _dt(j['at']),
        endAt: _dt(j['end_at']),
        durationS: _iv(j['duration_s']),
        lat: _dn(j['lat']),
        lng: _dn(j['lng']),
        distanceM: _iv(j['distance_m']),
        distanceFromBranchM: _iv(j['distance_from_branch_m']),
        avgSpeedKmh: _dn(j['avg_speed_kmh']),
        maxSpeedKmh: _dn(j['max_speed_kmh']),
        accuracyM: _iv(j['accuracy_m']),
        lowAccuracy: j['low_accuracy'] == true,
        isLong: j['is_long'] == true,
        activity: j['activity']?.toString(),
        label: (j['label'] ?? '').toString(),
        detail: j['detail']?.toString(),
        address: j['address']?.toString(),
      );
}

/// The full GET /requests/:id/trail payload: the session (if started) + its ordered breadcrumb points.
class MovementTrail {
  const MovementTrail({
    this.session,
    this.points = const [],
    this.routePoints = const [],
    this.routeSegments = const [],
    this.activity = const [],
    this.serverTime,
    this.durationS,
    this.expectedIntervalS = 5,
    this.gapCount,
    this.coveragePercent,
    this.gpsCoveredDurationS,
    this.routeDistanceM,
    this.integrity = const MovementRouteIntegrity(),
  });
  final MovementSession? session;
  final List<MovementTrailPoint> points;

  /// The derived, ordered movement timeline (real events). Empty until the trip has started.
  final List<MovementActivityEvent> activity;

  /// Server snapshot used to correct the active-duration clock on the client.
  final DateTime? serverTime;

  /// Authoritative non-negative elapsed seconds at response time. Completed
  /// sessions keep this frozen; active sessions continue from [serverTime].
  final int? durationS;

  /// Session-snapshotted collection cadence used for honest gap fallback.
  final int expectedIntervalS;
  final int? gapCount;
  final double? coveragePercent;
  final int? gpsCoveredDurationS;
  final int? routeDistanceM;
  final MovementRouteIntegrity integrity;

  /// Road-snapped path (Google Roads API), as (lat, lng) pairs — the server sends this only once a
  /// COMPLETED trip has been snapped. The map draws this smooth, road-hugging line in preference to the
  /// raw breadcrumb points; empty → the map falls back to connecting the raw points.
  final List<({double lat, double lng})> routePoints;

  /// Road-snapped continuous runs. Unlike legacy [routePoints], this shape
  /// preserves GPS gaps and can never imply travel through an uncovered span.
  final List<List<({double lat, double lng})>> routeSegments;

  factory MovementTrail.fromJson(Map<String, dynamic> j) {
    final sessionJson = j['session'] is Map
        ? Map<String, dynamic>.from(j['session'] as Map)
        : null;
    final duration = _parseInt(j['duration_s'] ?? sessionJson?['duration_s']);
    final interval = _parseInt(
      j['expected_interval_s'] ?? sessionJson?['effective_tracking_interval_s'],
    );
    final coverage = j['coverage'] is Map
        ? Map<String, dynamic>.from(j['coverage'] as Map)
        : const <String, dynamic>{};
    final integrity = coverage['integrity'] is Map
        ? Map<String, dynamic>.from(coverage['integrity'] as Map)
        : const <String, dynamic>{};
    return MovementTrail(
      session: sessionJson == null
          ? null
          : MovementSession.fromJson(sessionJson),
      points: (j['points'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (e) => MovementTrailPoint.tryFromJson(Map<String, dynamic>.from(e)),
          )
          .whereType<MovementTrailPoint>()
          .toList(),
      routePoints: _parseRoute(j['route_points']),
      routeSegments: _parseRouteSegments(j['route_segments']),
      activity: (j['activity'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (e) => MovementActivityEvent.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      serverTime: j['server_time'] == null
          ? null
          : DateTime.tryParse(j['server_time'].toString()),
      durationS: duration?.clamp(0, 1 << 31),
      expectedIntervalS: (interval ?? 5).clamp(1, 600),
      gapCount: _parseInt(j['gap_count'] ?? coverage['gap_count']),
      coveragePercent: _parseDouble(
        j['coverage_percent'] ?? coverage['coverage_percent'],
      ),
      gpsCoveredDurationS: _parseInt(
        j['gps_covered_duration_s'] ?? coverage['gps_covered_duration_s'],
      ),
      routeDistanceM: _parseInt(j['route_distance_m']),
      integrity: MovementRouteIntegrity.fromJson(integrity),
    );
  }

  static int? _parseInt(dynamic value) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}');

  static double? _parseDouble(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

  static List<({double lat, double lng})> _parseRoute(dynamic v) {
    if (v is! List) return const [];
    final out = <({double lat, double lng})>[];
    for (final e in v) {
      if (e is List && e.length >= 2) {
        final lat = e[0] is num
            ? (e[0] as num).toDouble()
            : double.tryParse('${e[0]}');
        final lng = e[1] is num
            ? (e[1] as num).toDouble()
            : double.tryParse('${e[1]}');
        if (lat != null && lng != null) out.add((lat: lat, lng: lng));
      }
    }
    return out;
  }

  static List<List<({double lat, double lng})>> _parseRouteSegments(dynamic v) {
    if (v is! List) return const [];
    final out = <List<({double lat, double lng})>>[];
    for (final value in v) {
      final segment = _parseRoute(value);
      if (segment.isNotEmpty) out.add(List.unmodifiable(segment));
    }
    return List.unmodifiable(out);
  }
}

class MovementRouteIntegrity {
  const MovementRouteIntegrity({
    this.mockPointCount = 0,
    this.lowAccuracyPointCount = 0,
    this.impossibleJumpCount = 0,
  });

  final int mockPointCount;
  final int lowAccuracyPointCount;
  final int impossibleJumpCount;

  bool get needsReview =>
      mockPointCount > 0 ||
      lowAccuracyPointCount > 0 ||
      impossibleJumpCount > 0;

  factory MovementRouteIntegrity.fromJson(Map<String, dynamic> json) {
    int value(String key) {
      final raw = json[key];
      return (raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 0)
          .clamp(0, 1 << 31);
    }

    return MovementRouteIntegrity(
      mockPointCount: value('mock_point_count'),
      lowAccuracyPointCount: value('low_accuracy_point_count'),
      impossibleJumpCount: value('impossible_jump_count'),
    );
  }
}

/// One cursor page from GET /v1/movement/requests/:id/points.
///
/// The first request (no after_id) is a chronological display snapshot. Later
/// pages are exact DB insertion pages. [nextAfterId] therefore remains the only
/// recovery cursor even when [historyTruncated] is true.
class MovementPointPage {
  const MovementPointPage({
    required this.requestId,
    required this.nextAfterId,
    required this.hasMore,
    required this.serverTime,
    this.sessionId,
    this.status,
    this.points = const [],
    this.historyTruncated = false,
    this.rawPointCount = 0,
    this.expectedIntervalS = 5,
  });

  final String requestId;
  final String? sessionId;
  final String? status;
  final List<MovementTrailPoint> points;
  final String nextAfterId;
  final bool hasMore;
  final bool historyTruncated;
  final int rawPointCount;
  final DateTime? serverTime;
  final int expectedIntervalS;

  bool get isEnded => status != null && status != 'active';

  static int _int(dynamic value, int fallback) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? fallback;

  factory MovementPointPage.fromJson(Map<String, dynamic> j) {
    final points = <MovementTrailPoint>[];
    for (final value in j['points'] as List? ?? const []) {
      if (value is! Map) continue;
      final point = MovementTrailPoint.tryFromJson(
        Map<String, dynamic>.from(value),
      );
      // Live cursor merging needs both stable identity and device time.
      if (point != null &&
          (point.id ?? '').isNotEmpty &&
          point.recordedAt != null) {
        points.add(point);
      }
    }
    return MovementPointPage(
      requestId: (j['request_id'] ?? '').toString(),
      sessionId: j['session_id']?.toString(),
      status: j['status']?.toString(),
      points: points,
      nextAfterId: (j['next_after_id'] ?? '0').toString(),
      hasMore: j['has_more'] == true,
      historyTruncated: j['history_truncated'] == true,
      rawPointCount: _int(j['raw_point_count'], points.length),
      serverTime: j['server_time'] == null
          ? null
          : DateTime.tryParse(j['server_time'].toString()),
      expectedIntervalS: _int(j['expected_interval_s'], 5).clamp(1, 600),
    );
  }
}

/// One ACTIVE trip on the live board (GET /v1/movement/live → active[]). Carries the latest fix
/// (last_lat/lng) for the map marker + the anchor branch + rollup stats.
class MovementLiveBoard {
  const MovementLiveBoard({required this.active, this.serverTime});

  final List<MovementLiveTrip> active;
  final DateTime? serverTime;

  factory MovementLiveBoard.fromJson(Map<String, dynamic> json) {
    final rows = json['active'] as List? ?? const [];
    return MovementLiveBoard(
      active: List.unmodifiable(
        rows.whereType<Map>().map(
          (row) => MovementLiveTrip.fromJson(Map<String, dynamic>.from(row)),
        ),
      ),
      serverTime: json['server_time'] == null
          ? null
          : DateTime.tryParse(json['server_time'].toString()),
    );
  }
}

class MovementLiveTrip {
  const MovementLiveTrip({
    required this.requestId,
    required this.sessionId,
    required this.userId,
    this.employeeName,
    this.employeeCode,
    this.purpose,
    this.branchName,
    this.branchLat,
    this.branchLng,
    this.lastLat,
    this.lastLng,
    this.lastRecordedAt,
    this.startedAt,
    this.lastPointAt,
    this.lastIsMock,
    this.lastAccuracyM,
    this.lastIntegrityStatus,
    this.pointCount = 0,
    this.distanceM = 0,
    this.maxDistanceFromBranchM,
    this.collectorState = 'collector_pending',
    this.collectorFailureCode,
    this.collectorStartedAt,
    this.collectorLastHeartbeatAt,
  });

  final String requestId;
  final String sessionId;
  final String userId;
  final String? employeeName;
  final String? employeeCode;
  final String? purpose;
  final String? branchName;
  final double? branchLat;
  final double? branchLng;
  final double? lastLat;
  final double? lastLng;
  final DateTime? lastRecordedAt;
  final DateTime? startedAt;
  final DateTime? lastPointAt;
  final bool? lastIsMock;
  final int? lastAccuracyM;
  final String? lastIntegrityStatus;
  final int pointCount;
  final int distanceM;
  final int? maxDistanceFromBranchM;
  final String collectorState;
  final String? collectorFailureCode;
  final DateTime? collectorStartedAt;
  final DateTime? collectorLastHeartbeatAt;

  MovementLiveTrip withSessionId(String value) => MovementLiveTrip(
    requestId: requestId,
    sessionId: value,
    userId: userId,
    employeeName: employeeName,
    employeeCode: employeeCode,
    purpose: purpose,
    branchName: branchName,
    branchLat: branchLat,
    branchLng: branchLng,
    lastLat: lastLat,
    lastLng: lastLng,
    lastRecordedAt: lastRecordedAt,
    startedAt: startedAt,
    lastPointAt: lastPointAt,
    lastIsMock: lastIsMock,
    lastAccuracyM: lastAccuracyM,
    lastIntegrityStatus: lastIntegrityStatus,
    pointCount: pointCount,
    distanceM: distanceM,
    maxDistanceFromBranchM: maxDistanceFromBranchM,
    collectorState: collectorState,
    collectorFailureCode: collectorFailureCode,
    collectorStartedAt: collectorStartedAt,
    collectorLastHeartbeatAt: collectorLastHeartbeatAt,
  );

  static double? _dn(dynamic v) =>
      v == null ? null : (v is num ? v.toDouble() : double.tryParse('$v'));
  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory MovementLiveTrip.fromJson(Map<String, dynamic> j) => MovementLiveTrip(
    requestId: (j['request_id'] ?? '').toString(),
    sessionId: (j['session_id'] ?? '').toString(),
    userId: (j['user_id'] ?? '').toString(),
    employeeName: j['employee_name']?.toString(),
    employeeCode: j['employee_code']?.toString(),
    purpose: j['purpose']?.toString(),
    branchName: j['branch_name']?.toString(),
    branchLat: _dn(j['branch_lat']),
    branchLng: _dn(j['branch_lng']),
    lastLat: _dn(j['last_lat']),
    lastLng: _dn(j['last_lng']),
    lastRecordedAt: _dt(j['last_recorded_at']),
    startedAt: _dt(j['started_at']),
    lastPointAt: _dt(j['last_point_at']),
    lastIsMock: j.containsKey('last_is_mock')
        ? j['last_is_mock'] == true
        : null,
    lastAccuracyM: j['last_accuracy_m'] is num
        ? (j['last_accuracy_m'] as num).toInt()
        : int.tryParse('${j['last_accuracy_m'] ?? ''}'),
    lastIntegrityStatus: j['last_integrity_status']?.toString(),
    pointCount: (j['point_count'] as num?)?.toInt() ?? 0,
    distanceM: (j['distance_m'] as num?)?.toInt() ?? 0,
    maxDistanceFromBranchM: (j['max_distance_from_branch_m'] as num?)?.toInt(),
    collectorState: (j['collector_state'] ?? 'collector_pending').toString(),
    collectorFailureCode: j['collector_failure_code']?.toString(),
    collectorStartedAt: _dt(j['collector_started_at']),
    collectorLastHeartbeatAt: _dt(j['collector_last_heartbeat_at']),
  );
}

/// One history row (GET /v1/movement/reports → rows[]) — a request joined to its latest trip session.
class MovementReportRow {
  const MovementReportRow({
    required this.requestId,
    required this.requestStatus,
    required this.purpose,
    this.employeeName,
    this.employeeCode,
    this.branchName,
    this.sessionStatus,
    this.createdAt,
    this.startedAt,
    this.endedAt,
    this.pointCount,
    this.distanceM,
    this.maxDistanceFromBranchM,
    this.endReason,
    this.reviewedAt,
  });

  final String requestId;
  final String requestStatus;
  final String purpose;
  final String? employeeName;
  final String? employeeCode;
  final String? branchName;
  final String?
  sessionStatus; // active | completed | force_stopped | auto_completed | null (never started)
  final DateTime? createdAt;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final int? pointCount;
  final int? distanceM;
  final int? maxDistanceFromBranchM;
  final String? endReason;
  final DateTime? reviewedAt;

  bool get completionReviewRequired =>
      endReason == 'employee_completed_review_required' && reviewedAt == null;

  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory MovementReportRow.fromJson(Map<String, dynamic> j) =>
      MovementReportRow(
        requestId: (j['request_id'] ?? '').toString(),
        requestStatus: (j['request_status'] ?? '').toString(),
        purpose: (j['purpose'] ?? '').toString(),
        employeeName: j['employee_name']?.toString(),
        employeeCode: j['employee_code']?.toString(),
        branchName: j['branch_name']?.toString(),
        sessionStatus: j['session_status']?.toString(),
        createdAt: _dt(j['created_at']),
        startedAt: _dt(j['started_at']),
        endedAt: _dt(j['ended_at']),
        pointCount: (j['point_count'] as num?)?.toInt(),
        distanceM: (j['distance_m'] as num?)?.toInt(),
        maxDistanceFromBranchM: (j['max_distance_from_branch_m'] as num?)
            ?.toInt(),
        endReason: j['end_reason']?.toString(),
        reviewedAt: _dt(j['reviewed_at']),
      );
}

/// Per-tenant movement config (GET/PATCH /v1/movement/settings, admin-only).
class MovementSettings {
  const MovementSettings({
    required this.trackingIntervalS,
    required this.stopThresholdM,
    required this.longHaltMinutes,
    required this.offlineAlertMinutes,
    required this.pointRetentionDays,
    required this.batchMaxPoints,
    required this.requireCompletionApproval,
  });

  final int trackingIntervalS;
  final int stopThresholdM;
  final int longHaltMinutes;
  final int offlineAlertMinutes;
  final int pointRetentionDays;
  final int batchMaxPoints;
  final bool requireCompletionApproval;

  static int _i(dynamic v, int d) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? d;

  factory MovementSettings.fromJson(Map<String, dynamic> j) => MovementSettings(
    trackingIntervalS: _i(j['tracking_interval_s'], 5),
    stopThresholdM: _i(j['stop_threshold_m'], 5),
    longHaltMinutes: _i(j['long_halt_minutes'], 15),
    offlineAlertMinutes: _i(j['offline_alert_minutes'], 10),
    pointRetentionDays: _i(j['point_retention_days'], 180),
    batchMaxPoints: _i(j['batch_max_points'], 100),
    requireCompletionApproval: j['require_completion_approval'] == true,
  );
}
