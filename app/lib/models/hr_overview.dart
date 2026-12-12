// GET /v1/dashboard/hr (§5.1 "Dashboard inside Organisation" · Day 4) — the HR
// overview payload: org headcount + today's present/on-leave/not-yet
// counts + a per-branch breakdown (so the owner sees WHICH branch is short, not
// just a company total). Read-only, additive — this does NOT touch the CRM
// `GET /v1/dashboard` payload.
//
// Backend shape (routes/dashboard.js `/hr`):
//   { headcount, today:{present,absent,on_leave,not_yet},
//     by_branch:[{branch_id,name,headcount,present,absent,on_leave,not_yet,
//                 on_holiday,weekly_off,late}],
//     by_shift:[{shift_id,name,headcount,present,absent,on_leave,not_yet,
//                on_holiday,weekly_off,late}],
//     today_logins:[{employee_code,employee_name,designation_name,shift_name,
//                   branch_name,late_minutes,late_fine_amount,punch_in_at,punch_out_at}],
//     pending_biometrics }            // pending_biometrics is a documented stub
//                                     // (null until §5.7 attendance-permissions)
//
// `absent` is kept for API compatibility only on this live overview. The UI folds
// any legacy same-day absent value into "Not yet in"; payroll/muster screens own
// final absent decisions after a day/period is closed.

/// One branch's today snapshot inside the HR overview (`by_branch[]`).
class BranchToday {
  final String branchId;
  final String name;
  final int headcount;
  final int present;
  final int absent;
  final int onLeave;
  final int notYet;
  final int onHoliday;
  final int weeklyOff;
  final int late;

  const BranchToday({
    this.branchId = '',
    this.name = '',
    this.headcount = 0,
    this.present = 0,
    this.absent = 0,
    this.onLeave = 0,
    this.notYet = 0,
    this.onHoliday = 0,
    this.weeklyOff = 0,
    this.late = 0,
  });

  int get liveNotYet => notYet + absent;

  // node-pg can serialise integer counts as JS numbers; guard against null and
  // the occasional String the same way attendance_month.dart does.
  static int _i(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o) ?? 0;
    return 0;
  }

  factory BranchToday.fromJson(Map<String, dynamic> j) => BranchToday(
    branchId: (j['branch_id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    headcount: _i(j['headcount']),
    present: _i(j['present']),
    absent: _i(j['absent']),
    onLeave: _i(j['on_leave']),
    notYet: _i(j['not_yet']),
    onHoliday: _i(j['on_holiday']),
    weeklyOff: _i(j['weekly_off']),
    late: _i(j['late']),
  );
}

/// One shift's today snapshot inside the HR overview (`by_shift[]`).
class ShiftToday {
  final String shiftId;
  final String name;
  final int headcount;
  final int present;
  final int absent;
  final int onLeave;
  final int notYet;
  final int onHoliday;
  final int weeklyOff;
  final int late;

  const ShiftToday({
    this.shiftId = '',
    this.name = '',
    this.headcount = 0,
    this.present = 0,
    this.absent = 0,
    this.onLeave = 0,
    this.notYet = 0,
    this.onHoliday = 0,
    this.weeklyOff = 0,
    this.late = 0,
  });

  int get liveNotYet => notYet + absent;

  static int _i(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o) ?? 0;
    return 0;
  }

  factory ShiftToday.fromJson(Map<String, dynamic> j) => ShiftToday(
    shiftId: (j['shift_id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    headcount: _i(j['headcount']),
    present: _i(j['present']),
    absent: _i(j['absent']),
    onLeave: _i(j['on_leave']),
    notYet: _i(j['not_yet']),
    onHoliday: _i(j['on_holiday']),
    weeklyOff: _i(j['weekly_off']),
    late: _i(j['late']),
  );
}

/// `GET /v1/dashboard/hr` — org headcount + today's company totals + per-branch
/// breakdown. The company `today` block carries only present/absent/on_leave/
/// not_yet (holiday/weekly_off live only on the per-branch rows), so those four
/// are flattened to the top level here; `branches` holds the full per-branch set.
/// One employee who has punched in today, returned by `today_logins[]`.
class HrTodayLogin {
  final String userId;
  final String employeeCode;
  final String employeeName;
  final String designationName;
  final String shiftName;
  final String branchName;
  final String status;
  final String attendanceStatus;
  final int lateMinutes;
  final String lateFineAmount;
  final DateTime? punchInAt;
  final DateTime? punchOutAt;

  const HrTodayLogin({
    this.userId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.designationName = '',
    this.shiftName = '',
    this.branchName = '',
    this.status = '',
    this.attendanceStatus = '',
    this.lateMinutes = 0,
    this.lateFineAmount = '0.00',
    this.punchInAt,
    this.punchOutAt,
  });

  bool get isLate =>
      lateMinutes > 0 ||
      attendanceStatus == 'late' ||
      attendanceStatus == 'late_fined';

  bool get isOpen => punchInAt != null && punchOutAt == null;

  Duration? durationUntil(DateTime now) {
    final start = punchInAt;
    if (start == null) return null;
    final end = punchOutAt ?? now;
    final d = end.difference(start);
    return d.isNegative ? Duration.zero : d;
  }

  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;

  static int _i(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o) ?? 0;
    return 0;
  }

  factory HrTodayLogin.fromJson(Map<String, dynamic> j) => HrTodayLogin(
    userId: (j['user_id'] ?? '').toString(),
    employeeCode: (j['employee_code'] ?? j['emp_code'] ?? '').toString(),
    employeeName: (j['employee_name'] ?? j['name'] ?? '').toString(),
    designationName: (j['designation_name'] ?? '').toString(),
    shiftName: (j['shift_name'] ?? '').toString(),
    branchName: (j['branch_name'] ?? '').toString(),
    status: (j['status'] ?? '').toString(),
    attendanceStatus: (j['attendance_status'] ?? '').toString(),
    lateMinutes: _i(j['late_minutes']),
    lateFineAmount: (j['late_fine_amount'] ?? '0.00').toString(),
    punchInAt: _dt(j['punch_in_at']),
    punchOutAt: _dt(j['punch_out_at']),
  );
}

class HrOverview {
  final int headcount;
  final int present;
  final int absent;
  final int onLeave;
  final int notYet;

  /// Documented stub — null until §5.7 attendance-permissions lands. The UI
  /// renders this as a dimmed "Coming soon" tile, NEVER as a fake 0.
  final int? pendingBiometrics;

  final List<BranchToday> branches;
  final List<ShiftToday> shifts;
  final List<HrTodayLogin> todayLogins;

  const HrOverview({
    this.headcount = 0,
    this.present = 0,
    this.absent = 0,
    this.onLeave = 0,
    this.notYet = 0,
    this.pendingBiometrics,
    this.branches = const [],
    this.shifts = const [],
    this.todayLogins = const [],
  });

  int get liveNotYet => notYet + absent;

  static int _i(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o) ?? 0;
    return 0;
  }

  // pending_biometrics is intentionally nullable (the stub returns null); only
  // coerce a real number, leave null/garbage as null so the "Coming soon" tile
  // stays distinct from a genuine 0.
  static int? _iNullable(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o);
    return null;
  }

  factory HrOverview.fromJson(Map<String, dynamic> j) {
    final today = (j['today'] as Map?) ?? const {};
    return HrOverview(
      headcount: _i(j['headcount']),
      present: _i(today['present']),
      absent: _i(today['absent']),
      onLeave: _i(today['on_leave']),
      notYet: _i(today['not_yet']),
      pendingBiometrics: _iNullable(j['pending_biometrics']),
      branches: ((j['by_branch'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => BranchToday.fromJson(e.cast<String, dynamic>()))
          .toList(),
      shifts: ((j['by_shift'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ShiftToday.fromJson(e.cast<String, dynamic>()))
          .toList(),
      todayLogins: ((j['today_logins'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => HrTodayLogin.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}
