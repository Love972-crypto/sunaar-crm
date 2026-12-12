import '../core/shift_fines.dart';

export '../core/shift_fines.dart' show FineSlab;

/// A work shift as returned by `GET /v1/shifts` (src/routes/shifts.js). Tenant-level
/// (not per branch/department). Times are "HH:MM" (24h); `endTime` may be earlier than
/// `startTime` for an overnight shift. `weeklyOffDays` uses 0=Sunday … 6=Saturday.
/// Late fines are a tiered ladder (`lateFineSlabs`) — see [FineSlab].
class Shift {
  const Shift({
    required this.id,
    required this.name,
    required this.startTime,
    required this.endTime,
    this.breakMinutes = 60,
    this.lateGraceMin = 15,
    this.lateFineSlabs = const [],
    this.halfDayAfterLateMin = 60,
    this.absentAfterLateMin = 240,
    this.weeklyOffDays = const [0],
    this.isActive = true,
    this.employeeCount = 0,
  });

  final String id;
  final String name;
  final String startTime;
  final String endTime;
  final int breakMinutes;
  final int lateGraceMin;
  final List<FineSlab> lateFineSlabs;
  final int halfDayAfterLateMin;
  final int absentAfterLateMin;
  final List<int> weeklyOffDays;
  final bool isActive;
  final int employeeCount;

  /// True for an overnight shift (ends the next calendar day).
  bool get isOvernight => endTime.compareTo(startTime) < 0;

  static int _int(Object? o, int dflt) => o is int
      ? o
      : o is num
          ? o.toInt()
          : (o is String ? int.tryParse(o) ?? dflt : dflt);

  factory Shift.fromJson(Map<String, dynamic> j) {
    final wd = (j['weekly_off_days'] as List?)
        ?.map((e) => (e as num).toInt())
        .where((d) => d >= 0 && d <= 6)
        .toList();
    final slabs = (j['late_fine_slabs'] as List?)
        ?.map((e) => FineSlab.fromJson(e as Map<String, dynamic>))
        .toList();
    return Shift(
      id: j['id'] as String,
      name: (j['name'] ?? '').toString(),
      startTime: (j['start_time'] ?? '').toString(),
      endTime: (j['end_time'] ?? '').toString(),
      breakMinutes: _int(j['break_minutes'], 60),
      lateGraceMin: _int(j['late_grace_min'], 15),
      lateFineSlabs: slabs ?? const [],
      halfDayAfterLateMin: _int(j['half_day_after_late_min'], 60),
      absentAfterLateMin: _int(j['absent_after_late_min'], 240),
      weeklyOffDays: wd ?? const [0],
      isActive: j['is_active'] != false,
      employeeCount: _int(j['employee_count'], 0),
    );
  }
}
