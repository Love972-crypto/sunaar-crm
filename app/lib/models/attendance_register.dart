// GET /v1/attendance/register — the all-team Attendance Register / Muster matrix
// (employee rows × calendar-day cells, Day-1 backend, HRMS Phase 2 §5.5).
//
// The payload is an employee × day grid: a `days` axis (YYYY-MM-DD strings) and one
// `MusterRow` per active employee carrying a `cells` map (date → 2-letter code) plus
// summary totals. Codes: FD (full day), HD (half day), A (absent),
// WO (weekly off), LWP (approved leave on a working day), H (holiday); a future /
// non-elapsed day is simply ABSENT from `cells` (blank).
//
// Every `fromJson` here is DEFENSIVE on purpose: a sparse month (an employee with no
// cells, or a `summary`/`cells`/string field missing or null) must parse to empty maps
// + zero totals WITHOUT throwing — a blind `as Map<String,String>` would crash on a
// null/numeric cell value, and a wall of `?? default` keeps a key mismatch a visible
// empty parse rather than an exception. Mirrors the null-safe idioms in
// `attendance_month.dart` / `correction.dart`.

import '../core/attendance_status.dart';

/// One employee's row in the muster: identity + the per-day code map + totals.
class MusterRow {
  final String userId;
  final String name;
  final String empCode;
  // The employee's branch NAME (merged company-wide matrix).
  final String branch;
  final String department;
  final String designation;
  final String shiftName;
  final String shiftId;

  /// 'YYYY-MM-DD' → code (FD|HD|A|WO|LWP|H). A blank/future day is simply absent.
  final Map<String, String> cells;
  final Map<String, String> shiftIds;
  final Map<String, String> shiftNames;
  final Map<String, String> shiftStartTimes;
  final Map<String, String> shiftEndTimes;
  final Map<String, DateTime> punchInTimes;
  final Map<String, DateTime> punchOutTimes;
  final Map<String, int> workedMinutes;
  final Map<String, int> breakMinutesActual;
  final Map<String, String> fineAmounts;

  // Work/off cells remain whole counts. Payroll accounting can split an approved
  // half-day leave into 0.5 leave + 0.5 absence, so those two totals are numeric.
  final int fullDays;
  final int halfDays;
  final num absentDays;
  final int weekOff;
  final num leaves;
  final int holidays;

  const MusterRow({
    this.userId = '',
    this.name = '',
    this.empCode = '',
    this.branch = '',
    this.department = '',
    this.designation = '',
    this.shiftName = '',
    this.shiftId = '',
    this.cells = const {},
    this.shiftIds = const {},
    this.shiftNames = const {},
    this.shiftStartTimes = const {},
    this.shiftEndTimes = const {},
    this.punchInTimes = const {},
    this.punchOutTimes = const {},
    this.workedMinutes = const {},
    this.breakMinutesActual = const {},
    this.fineAmounts = const {},
    this.fullDays = 0,
    this.halfDays = 0,
    this.absentDays = 0,
    this.weekOff = 0,
    this.leaves = 0,
    this.holidays = 0,
  });

  /// The code for one calendar day (for the Day-3 grid); null if the cell is blank.
  String? codeOn(String ymd) => cells[ymd];
  String shiftIdOn(String ymd) => shiftIds[ymd] ?? shiftId;
  String shiftNameOn(String ymd) => shiftNames[ymd] ?? shiftName;
  String shiftStartTimeOn(String ymd) => shiftStartTimes[ymd] ?? '';
  String shiftEndTimeOn(String ymd) => shiftEndTimes[ymd] ?? '';
  DateTime? punchInOn(String ymd) => punchInTimes[ymd];
  DateTime? punchOutOn(String ymd) => punchOutTimes[ymd];
  int? workedMinutesOn(String ymd) => workedMinutes[ymd];
  int? breakMinutesOn(String ymd) => breakMinutesActual[ymd];
  String fineAmountOn(String ymd) => fineAmounts[ymd] ?? '';

  static int _i(dynamic o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o) ?? 0;
    return 0;
  }

  static num _n(dynamic o) {
    if (o is num) return o;
    if (o is String) return num.tryParse(o) ?? 0;
    return 0;
  }

  static DateTime? _dt(dynamic o) {
    if (o is DateTime) return o;
    if (o is String && o.isNotEmpty) return DateTime.tryParse(o);
    return null;
  }

  // The backend row carries `branch: {id, name}`; tolerate a plain-string branch too.
  static String _branchName(dynamic o) {
    if (o is Map) return (o['name'] ?? '').toString();
    return (o ?? '').toString();
  }

  static String _shiftName(Map<String, dynamic> j) {
    final direct = j['shift_name'] ?? j['shiftName'];
    if (direct != null) return direct.toString();
    final shift = j['shift'];
    if (shift is Map) return (shift['name'] ?? '').toString();
    return (shift ?? '').toString();
  }

  static Map<String, DateTime> _timeMap(dynamic o) {
    if (o is! Map) return const <String, DateTime>{};
    final out = <String, DateTime>{};
    for (final entry in o.entries) {
      final parsed = _dt(entry.value);
      if (parsed != null) out[entry.key.toString()] = parsed;
    }
    return out;
  }

  static Map<String, int> _intMap(dynamic o) {
    if (o is! Map) return const <String, int>{};
    final out = <String, int>{};
    for (final entry in o.entries) {
      final value = entry.value;
      final parsed = value is num
          ? value.toInt()
          : int.tryParse((value ?? '').toString());
      if (parsed != null) out[entry.key.toString()] = parsed;
    }
    return out;
  }

  static Map<String, String> _moneyMap(dynamic o) {
    if (o is! Map) return const <String, String>{};
    final out = <String, String>{};
    final moneyNumber = RegExp(r'-?\d+(?:\.\d+)?');
    for (final entry in o.entries) {
      final value = entry.value;
      final parsed = value is num
          ? value.toDouble()
          : double.tryParse(
              moneyNumber.firstMatch((value ?? '').toString())?.group(0) ?? '',
            );
      if (parsed != null && parsed > 0) {
        out[entry.key.toString()] = parsed.toStringAsFixed(2);
      }
    }
    return out;
  }

  static Map<String, String> _stringMap(dynamic o) {
    if (o is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final entry in o.entries) {
      final value = (entry.value ?? '').toString();
      if (value.isNotEmpty) out[entry.key.toString()] = value;
    }
    return out;
  }

  factory MusterRow.fromJson(Map<String, dynamic> j) {
    final summary = (j['summary'] as Map?) ?? const {};
    final shiftNames = _stringMap(j['shift_names'] ?? j['shiftNames']);
    final directShiftName = _shiftName(j);
    return MusterRow(
      userId: (j['user_id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      empCode: (j['emp_code'] ?? '').toString(),
      branch: _branchName(j['branch']),
      department: (j['department'] ?? '').toString(),
      designation: (j['designation'] ?? '').toString(),
      shiftName: directShiftName.isNotEmpty
          ? directShiftName
          : (shiftNames.isEmpty ? '' : shiftNames.values.first),
      shiftId: (j['shift_id'] ?? j['shiftId'] ?? '').toString(),
      // A blind `as Map<String,String>` throws on a null/numeric value — coerce per entry.
      cells:
          (j['cells'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
          ) ??
          const {},
      shiftIds: _stringMap(j['shift_ids'] ?? j['shiftIds']),
      shiftNames: shiftNames,
      shiftStartTimes: _stringMap(
        j['shift_start_times'] ?? j['shiftStartTimes'],
      ),
      shiftEndTimes: _stringMap(j['shift_end_times'] ?? j['shiftEndTimes']),
      punchInTimes: _timeMap(j['punch_in_times'] ?? j['punchInTimes']),
      punchOutTimes: _timeMap(j['punch_out_times'] ?? j['punchOutTimes']),
      workedMinutes: _intMap(j['worked_minutes'] ?? j['workedMinutes']),
      breakMinutesActual: _intMap(
        j['break_minutes_actual'] ?? j['breakMinutesActual'],
      ),
      fineAmounts: _moneyMap(
        j['fine_amounts'] ?? j['fineAmounts'] ?? j['late_fine_amounts'],
      ),
      fullDays: _i(summary['full']),
      halfDays: _i(summary['half']),
      absentDays: _n(summary['absent']),
      weekOff: _i(summary['week_off']),
      leaves: _n(summary['leave']),
      holidays: _i(summary['holiday']),
    );
  }
}

/// The whole register: the date span, the resolved branch name (when a single branch
/// was requested), the `days` axis, and one `MusterRow` per active employee.
class AttendanceRegister {
  final String from; // 'YYYY-MM-DD'
  final String to; // 'YYYY-MM-DD'
  final String? branchName; // present only when scoped to ONE branch
  final List<String> days; // the calendar axis, in order
  final List<MusterRow> rows;

  const AttendanceRegister({
    this.from = '',
    this.to = '',
    this.branchName,
    this.days = const [],
    this.rows = const [],
  });

  // Top-level `branch: {id, name}` (single-branch scope) or `branches: [...]` (merged).
  static String? _branchName(dynamic o) {
    if (o is Map) {
      final n = (o['name'] ?? '').toString();
      return n.isEmpty ? null : n;
    }
    return null;
  }

  factory AttendanceRegister.fromJson(Map<String, dynamic> j) =>
      AttendanceRegister(
        from: (j['from'] ?? '').toString(),
        to: (j['to'] ?? '').toString(),
        branchName: _branchName(j['branch']),
        days: ((j['days'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        rows: ((j['rows'] as List?) ?? const [])
            .map((e) => MusterRow.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// The ONE canonical muster legend — the full 8-code key every muster surface renders
/// (the register and every Day-6 report). PL (paid leave) sits
/// between WO and LWP: it was split from LWP for payroll correctness, so the UI must show
/// the distinction. MP (missing punch-out) sits right after A: a forgot-punch-out day is
/// unpaid like absent but rendered distinctly so admins can correct it. A single source so
/// the surfaces can never disagree again (the shipped bug: the register key omitted PL).
const List<String> kMusterLegendCodes = [
  'FD',
  'HD',
  'A',
  'MP',
  'WO',
  'PL',
  'LWP',
  'H',
];

/// Code → existing [AttendanceStatusStyle] (colour + label + icon), so muster cells reuse
/// the canonical attendance palette — ZERO colour literals here. FD→present, HD→half_day,
/// A→absent, MP→missing_punch_out, WO→weekly_off, PL→paid_leave, LWP→leave, H→holiday; an
/// unknown/blank code → `of(null)` ('—'). Case-insensitive so a lowercased code still resolves.
/// PL maps to its OWN `paid_leave` style (distinct colour from LWP's muted 'leave') — a
/// paid-leave cell must never fall through to '—' (the shipped bug it was rendering as).
AttendanceStatusStyle musterCodeStyle(String? code) {
  switch (code?.toUpperCase()) {
    case 'FD':
      return AttendanceStatusStyle.of('present');
    case 'HD':
      return AttendanceStatusStyle.of('half_day');
    case 'A':
      return AttendanceStatusStyle.of('absent');
    case 'MP':
      // Missing punch-out (forgot to punch out) — unpaid like absent, distinct amber cell.
      return AttendanceStatusStyle.of('missing_punch_out');
    case 'WO':
      return AttendanceStatusStyle.of('weekly_off');
    case 'PL':
      return AttendanceStatusStyle.of('paid_leave');
    case 'LWP':
      return AttendanceStatusStyle.of('leave');
    case 'H':
      return AttendanceStatusStyle.of('holiday');
    default:
      return AttendanceStatusStyle.of(null);
  }
}
