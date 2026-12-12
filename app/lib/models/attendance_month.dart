// GET /v1/attendance/me — the caller's month history + summary. NO lat/lng (privacy);
// late_fine_amount / total_fine are STRINGS (node-pg NUMERIC — display verbatim).

class AttendanceRecord {
  final String
  id; // attendance_records.id (BIGSERIAL as text) — needed to request a correction
  final String date; // 'YYYY-MM-DD' (date-only text — never localize this key)
  final String status;
  final int? lateMinutes;
  final String lateFineAmount;
  final int? workedMinutes;
  final int?
  breakMinutesActual; // total break taken that day (HRMS break tracking)
  final int? overtimeMinutes;
  final DateTime? punchInAt; // timestamptz — .toLocal() for display
  final DateTime? punchOutAt;
  final int? punchInDistanceM;
  final bool? punchInWithinGeofence;
  final int? punchOutDistanceM;
  final bool? punchOutWithinGeofence;

  const AttendanceRecord({
    this.id = '',
    required this.date,
    required this.status,
    this.lateMinutes,
    this.lateFineAmount = '0.00',
    this.workedMinutes,
    this.breakMinutesActual,
    this.overtimeMinutes,
    this.punchInAt,
    this.punchOutAt,
    this.punchInDistanceM,
    this.punchInWithinGeofence,
    this.punchOutDistanceM,
    this.punchOutWithinGeofence,
  });

  bool get hasFine => lateFineAmount != '0.00' && lateFineAmount.isNotEmpty;

  static String _money(dynamic o) =>
      o is String ? o : (o is num ? o.toStringAsFixed(2) : '0.00');
  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;
  static int? _i(dynamic o) => (o as num?)?.toInt();

  factory AttendanceRecord.fromJson(Map<String, dynamic> j) => AttendanceRecord(
    id: (j['id'] ?? '').toString(),
    date: (j['attendance_date'] ?? '').toString(),
    status: (j['status'] ?? '').toString(),
    lateMinutes: _i(j['late_minutes']),
    lateFineAmount: _money(j['late_fine_amount']),
    workedMinutes: _i(j['worked_minutes']),
    breakMinutesActual: _i(j['break_minutes_actual']),
    overtimeMinutes: _i(j['overtime_minutes']),
    punchInAt: _dt(j['punch_in_at']),
    punchOutAt: _dt(j['punch_out_at']),
    punchInDistanceM: _i(j['punch_in_distance_m']),
    punchInWithinGeofence: j['punch_in_within_geofence'] as bool?,
    punchOutDistanceM: _i(j['punch_out_distance_m']),
    punchOutWithinGeofence: j['punch_out_within_geofence'] as bool?,
  );
}

class AttendanceSummary {
  final int presentDays;
  final int lateDays;
  final int halfDays;
  final int recordedDays;
  final int overtimeMinutes;
  final int
  breakMinutes; // total ACTUAL break taken across the month (HRMS break tracking)
  final String totalFine;
  final double
  leaveDays; // approved-leave working days this month (a half-day counts 0.5)
  final int holidayDays; // holiday dates this month that apply to the employee
  final int
  absentDays; // elapsed working days with no punch (not holiday/weekly-off/leave)
  // V2 Slice A — days closed as missing_punch_out (a SUBSET of absentDays: unpaid until
  // corrected). Additive server field; old servers simply omit it → 0.
  final int missingPunchOutDays;

  const AttendanceSummary({
    this.presentDays = 0,
    this.lateDays = 0,
    this.halfDays = 0,
    this.recordedDays = 0,
    this.overtimeMinutes = 0,
    this.breakMinutes = 0,
    this.totalFine = '0.00',
    this.leaveDays = 0,
    this.holidayDays = 0,
    this.absentDays = 0,
    this.missingPunchOutDays = 0,
  });

  static int _i(dynamic o) => (o as num?)?.toInt() ?? 0;

  factory AttendanceSummary.fromJson(Map<String, dynamic> j) =>
      AttendanceSummary(
        presentDays: _i(j['present_days']),
        lateDays: _i(j['late_days']),
        halfDays: _i(j['half_days']),
        recordedDays: _i(j['recorded_days']),
        overtimeMinutes: _i(j['overtime_minutes']),
        breakMinutes: _i(j['break_minutes']),
        totalFine: (j['total_fine'] is String)
            ? j['total_fine'] as String
            : '0.00',
        leaveDays: (j['leave_days'] as num?)?.toDouble() ?? 0,
        holidayDays: _i(j['holiday_days']),
        absentDays: _i(j['absent_days']),
        missingPunchOutDays: _i(j['missing_punch_out_days']),
      );
}

/// An approved leave span overlapping the month — the calendar overlays it on the covered days
/// (including FUTURE dates, which have no attendance row). A half-day counts as 0.5.
class LeaveSpan {
  final String fromDate; // YYYY-MM-DD
  final String toDate;
  final String leaveTypeKey;
  final bool isHalfDay;
  final String? halfDaySession; // AM | PM

  const LeaveSpan({
    required this.fromDate,
    required this.toDate,
    required this.leaveTypeKey,
    this.isHalfDay = false,
    this.halfDaySession,
  });

  bool covers(String ymd) =>
      ymd.compareTo(fromDate) >= 0 && ymd.compareTo(toDate) <= 0;

  factory LeaveSpan.fromJson(Map<String, dynamic> j) => LeaveSpan(
    fromDate: (j['from_date'] ?? '').toString(),
    toDate: (j['to_date'] ?? '').toString(),
    leaveTypeKey: (j['leave_type_key'] ?? '').toString(),
    isHalfDay: j['is_half_day'] == true,
    halfDaySession: j['half_day_session']?.toString(),
  );
}

/// A holiday in the month that applies to the employee (company-wide OR their branch).
class HolidayMark {
  final String date; // YYYY-MM-DD
  final String name;
  final String type; // gazetted | restricted | optional

  const HolidayMark({
    required this.date,
    required this.name,
    this.type = 'gazetted',
  });

  factory HolidayMark.fromJson(Map<String, dynamic> j) => HolidayMark(
    date: (j['date'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    type: (j['type'] ?? 'gazetted').toString(),
  );
}

class AttendanceMonth {
  final String month; // 'YYYY-MM'
  final List<AttendanceRecord> records;
  final AttendanceSummary summary;
  final List<LeaveSpan>
  leaveSpans; // approved leave overlapping the month (read-time overlay)
  final List<HolidayMark> holidays; // holidays in the month for this employee

  const AttendanceMonth({
    required this.month,
    required this.records,
    required this.summary,
    this.leaveSpans = const [],
    this.holidays = const [],
  });

  /// Calendar lookup: 'YYYY-MM-DD' → record (for the dayBuilder + tap-to-detail).
  Map<String, AttendanceRecord> get byDate => {
    for (final r in records) r.date: r,
  };

  /// 'YYYY-MM-DD' → the holiday on that day (if any).
  Map<String, HolidayMark> get holidayByDate => {
    for (final h in holidays) h.date: h,
  };

  /// The approved leave covering 'YYYY-MM-DD' (if any) — lets the calendar overlay leave on a cell
  /// that has NO attendance row (e.g. a future approved day).
  LeaveSpan? leaveOn(String ymd) {
    for (final s in leaveSpans) {
      if (s.covers(ymd)) return s;
    }
    return null;
  }

  factory AttendanceMonth.fromJson(Map<String, dynamic> j) => AttendanceMonth(
    month: (j['month'] ?? '').toString(),
    records: ((j['records'] as List?) ?? [])
        .map((e) => AttendanceRecord.fromJson(e as Map<String, dynamic>))
        .toList(),
    summary: AttendanceSummary.fromJson(
      (j['summary'] as Map<String, dynamic>?) ?? const {},
    ),
    leaveSpans: ((j['leave_spans'] as List?) ?? [])
        .map((e) => LeaveSpan.fromJson(e as Map<String, dynamic>))
        .toList(),
    holidays: ((j['holidays'] as List?) ?? [])
        .map((e) => HolidayMark.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// GET /v1/attendance/branch-today — the manager roster.
class RosterEntry {
  final String userId;
  final String name;

  /// Employee identity — the employee's stable code
  /// (e.g. `EMP-0421`), when assigned. Null when absent (older servers / no code).
  final String? empCode;

  final String
  status; // punched_in | on_break | punched_out | not_yet | on_leave | on_holiday | weekly_off
  final DateTime? punchInAt;
  final DateTime? punchOutAt;
  final DateTime?
  onBreakStartedAt; // when the current break started (status == on_break)
  final bool hasStaleOpen;
  final String? branchName;

  const RosterEntry({
    required this.userId,
    required this.name,
    required this.status,
    this.empCode,
    this.punchInAt,
    this.punchOutAt,
    this.onBreakStartedAt,
    this.hasStaleOpen = false,
    this.branchName,
  });

  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;

  factory RosterEntry.fromJson(Map<String, dynamic> j) => RosterEntry(
    userId: (j['user_id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    empCode: (j['emp_code']?.toString().trim().isNotEmpty ?? false)
        ? j['emp_code'].toString()
        : null,
    status: (j['status'] ?? 'not_yet').toString(),
    punchInAt: _dt(j['punch_in_at']),
    punchOutAt: _dt(j['punch_out_at']),
    onBreakStartedAt: _dt(j['on_break_started_at']),
    hasStaleOpen: j['has_stale_open'] == true,
    branchName: (j['branch_name'] as String?)?.trim().isEmpty == false
        ? (j['branch_name'] as String).trim()
        : null,
  );

  RosterEntry withBranchName(String branch) => RosterEntry(
    userId: userId,
    name: name,
    empCode: empCode,
    status: status,
    punchInAt: punchInAt,
    punchOutAt: punchOutAt,
    onBreakStartedAt: onBreakStartedAt,
    hasStaleOpen: hasStaleOpen,
    branchName: branch,
  );
}

class BranchRoster {
  final String branchName;
  final String date; // 'YYYY-MM-DD' (branch-local today)
  final List<RosterEntry> roster;
  final int inCount;
  final int onBreakCount;
  final int notYetCount;
  final int doneCount;
  final int onLeaveCount;
  final int onHolidayCount;
  final int weeklyOffCount;

  const BranchRoster({
    required this.branchName,
    required this.date,
    required this.roster,
    this.inCount = 0,
    this.onBreakCount = 0,
    this.notYetCount = 0,
    this.doneCount = 0,
    this.onLeaveCount = 0,
    this.onHolidayCount = 0,
    this.weeklyOffCount = 0,
  });

  factory BranchRoster.fromJson(Map<String, dynamic> j) {
    final c = (j['counts'] as Map<String, dynamic>?) ?? const {};
    final b = (j['branch'] as Map<String, dynamic>?) ?? const {};
    int ci(String k) => (c[k] as num?)?.toInt() ?? 0;
    return BranchRoster(
      branchName: (b['name'] ?? '').toString(),
      date: (j['date'] ?? '').toString(),
      roster: ((j['roster'] as List?) ?? [])
          .map((e) => RosterEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      inCount: ci('in'),
      onBreakCount: ci('on_break'),
      notYetCount: ci('not_yet'),
      doneCount: ci('done'),
      onLeaveCount: ci('on_leave'),
      onHolidayCount: ci('on_holiday'),
      weeklyOffCount: ci('weekly_off'),
    );
  }
}
