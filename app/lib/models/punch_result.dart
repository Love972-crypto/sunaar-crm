/// The 201/200 result of a punch action (punch-in / punch-out→break / break-start / end-day).
/// `lateFineAmount` is kept as a STRING (node-pg returns NUMERIC as '100.00') — NEVER double-parse
/// a money value; display verbatim. `state` is the punch FSM state AFTER the action
/// (punched_in | on_break | punched_out) so the page can flip without re-fetching.
class PunchResult {
  final String id;
  final String status; // present | late | late_fined | half_day | absent
  final String? state; // punched_in | on_break | punched_out (the FSM state after this action)
  final String? source; // on_break only: 'explicit' (Break button) | 'auto_punch_out' (punch-out)
  final int? lateMinutes;
  final String lateFineAmount;
  final int? workedMinutes;
  final int? overtimeMinutes;
  final int? breakMinutesActual; // total break taken so far (today)
  final int? lastBreakMinutes; // the break that just ended on a resume punch-in
  final DateTime? onBreakStartedAt; // when the current break started (on_break responses)
  final DateTime? punchInAt;
  final DateTime? punchOutAt;
  final int? distanceM;
  final bool withinGeofence;
  final String? branchName;
  final bool resumed; // true when a punch-in RESUMED work from a break (not a fresh punch-in)
  final bool isFlaggedImpossibleSpeed;

  /// D192 — the device was OFFLINE: the punch was persisted to the local queue and
  /// will sync automatically on reconnect (server Idempotency-Key dedups). The page
  /// shows a "saved offline" state, not a confirmed punch.
  final bool queued;

  const PunchResult({
    required this.id,
    required this.status,
    this.state,
    this.source,
    this.lateMinutes,
    this.lateFineAmount = '0.00',
    this.workedMinutes,
    this.overtimeMinutes,
    this.breakMinutesActual,
    this.lastBreakMinutes,
    this.onBreakStartedAt,
    this.punchInAt,
    this.punchOutAt,
    this.distanceM,
    this.withinGeofence = false,
    this.branchName,
    this.resumed = false,
    this.isFlaggedImpossibleSpeed = false,
    this.queued = false,
  });

  /// Sentinel returned when a punch was queued offline (see [queued]).
  factory PunchResult.queued() => const PunchResult(id: '', status: '', queued: true);

  bool get isOnBreak => state == 'on_break';
  bool get isEnded => state == 'punched_out';

  /// Celebrate ONLY a clean, on-time FRESH punch-in — never a resume, fine, half-day, absent, or
  /// spoof-flagged one.
  bool get isCelebration =>
      status == 'present' && !resumed && !isFlaggedImpossibleSpeed;
  bool get hasFine => lateFineAmount != '0.00' && lateFineAmount.isNotEmpty;

  static String _money(dynamic o) =>
      o is String ? o : (o is num ? o.toStringAsFixed(2) : '0.00');
  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;
  static int? _i(dynamic o) => (o as num?)?.toInt();
  static String? _s(dynamic o) => o?.toString();

  factory PunchResult.fromJson(Map<String, dynamic> j) => PunchResult(
        id: (j['id'] ?? '').toString(),
        status: (j['status'] ?? 'present').toString(),
        state: _s(j['state']),
        source: _s(j['source']),
        lateMinutes: _i(j['late_minutes']),
        lateFineAmount: _money(j['late_fine_amount']),
        workedMinutes: _i(j['worked_minutes']),
        overtimeMinutes: _i(j['overtime_minutes']),
        breakMinutesActual: _i(j['break_minutes_actual']),
        lastBreakMinutes: _i(j['last_break_minutes']),
        onBreakStartedAt: _dt(j['on_break_started_at']),
        punchInAt: _dt(j['punch_in_at']),
        punchOutAt: _dt(j['punch_out_at']),
        distanceM: _i(j['distance_m']),
        withinGeofence: j['within_geofence'] == true,
        branchName: j['branch_name'] as String?,
        resumed: j['resumed'] == true,
        isFlaggedImpossibleSpeed: j['is_flagged_impossible_speed'] == true,
      );
}

/// GET /v1/attendance/today — the hero page's load snapshot: punch STATE + branch geo
/// (for the live distance card) + shift times. One call drives the whole page.
class TodayStatus {
  final String state; // not_punched_in | punched_in | on_break | punched_out
  final String? branchName;
  final double? branchLat;
  final double? branchLng;
  final int? geofenceRadiusM;
  final String? shiftStart; // 'HH:MM'
  final String? shiftEnd;
  final String? todayStatus;
  final DateTime? punchInAt;
  final DateTime? onBreakStartedAt; // when the current break started (state == on_break)
  final int breakMinutesActual; // total break minutes taken so far today

  const TodayStatus({
    required this.state,
    this.branchName,
    this.branchLat,
    this.branchLng,
    this.geofenceRadiusM,
    this.shiftStart,
    this.shiftEnd,
    this.todayStatus,
    this.punchInAt,
    this.onBreakStartedAt,
    this.breakMinutesActual = 0,
  });

  bool get hasBranch => branchLat != null && branchLng != null;
  bool get hasShift => shiftStart != null;
  // 'punched_in' (working) AND 'on_break' both mean the day is OPEN (clock running / paused).
  bool get isPunchedIn => state == 'punched_in';
  bool get isOnBreak => state == 'on_break';
  bool get isWorkingOrOnBreak => isPunchedIn || isOnBreak;
  bool get isPunchedOut => state == 'punched_out';

  // Tolerant parsers: node-pg returns NUMERIC columns as STRINGS, so latitude / longitude /
  // radius can arrive as a number OR a string — accept both (and null) instead of a hard
  // `as num?` cast that throws and blanks the whole page.
  static double? _d(dynamic o) =>
      o is num ? o.toDouble() : (o is String ? double.tryParse(o) : null);
  static int? _i(dynamic o) =>
      o is num ? o.toInt() : (o is String ? int.tryParse(o) : null);
  static String? _s(dynamic o) => o?.toString();

  factory TodayStatus.fromJson(Map<String, dynamic> j) {
    final b = j['branch'] as Map<String, dynamic>?;
    final s = j['shift'] as Map<String, dynamic>?;
    final t = j['today'] as Map<String, dynamic>?;
    return TodayStatus(
      state: (j['state'] ?? 'not_punched_in').toString(),
      branchName: _s(b?['name']),
      branchLat: _d(b?['latitude']),
      branchLng: _d(b?['longitude']),
      geofenceRadiusM: _i(b?['geofence_radius_m']),
      shiftStart: _s(s?['start_time']),
      shiftEnd: _s(s?['end_time']),
      todayStatus: _s(t?['status']),
      punchInAt: t?['punch_in_at'] != null
          ? DateTime.tryParse(t!['punch_in_at'].toString())
          : null,
      onBreakStartedAt: t?['on_break_started_at'] != null
          ? DateTime.tryParse(t!['on_break_started_at'].toString())
          : null,
      breakMinutesActual: _i(t?['break_minutes_actual']) ?? 0,
    );
  }
}
