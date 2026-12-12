// HRMS Phase-4 Day-6 — the typed payloads for the five HR reports backed by
// `GET /v1/reports/hr/*` (backend `routes/reports.js`). Each report is a flat list of
// rows (some carry a `totals` footer); the OT report additionally carries a `costAvailable`
// flag that stays FALSE until Day-9 OT payout wires real money — so the UI labels the cost
// column "available once OT payout configured" instead of rendering a fake ₹0.
//
// Every `fromJson` is DEFENSIVE on purpose (mirrors attendance_register.dart): a missing /
// null / numeric-as-string field parses to an empty/zero value rather than throwing — the
// backend returns SUM/COUNT as STRINGS, so numbers are coerced via [num.tryParse]/`as num?`.

double _d(dynamic o) {
  if (o is num) return o.toDouble();
  return double.tryParse((o ?? '').toString()) ?? 0;
}

int _i(dynamic o) {
  if (o is num) return o.toInt();
  return int.tryParse((o ?? '').toString()) ?? 0;
}

String _s(dynamic o) => (o ?? '').toString();

bool _b(dynamic o) => o == true || o == 't' || o == 'true';

/// One exact server-filtered page from an HR report endpoint.
///
/// [metadata] retains report-specific summary fields (`totals`,
/// `cost_available`, ...), while every report shares the same truthful paging
/// envelope. The table and compact card list therefore consume the same rows,
/// count, search and filters instead of client-filtering a visible subset.
class HrReportPage<T> {
  const HrReportPage({
    this.rows = const [],
    this.total = 0,
    this.page = 1,
    this.limit = 50,
    this.metadata = const {},
  });

  final List<T> rows;
  final int total;
  final int page;
  final int limit;
  final Map<String, dynamic> metadata;

  factory HrReportPage.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) parse,
  ) {
    final rows = ((json['rows'] as List?) ?? const [])
        .map((entry) => parse(entry as Map<String, dynamic>))
        .toList();
    return HrReportPage<T>(
      rows: rows,
      total: _i(json['total'] ?? rows.length),
      page: _i(json['page']) == 0 ? 1 : _i(json['page']),
      limit: _i(json['limit']) == 0 ? 50 : _i(json['limit']),
      metadata: Map<String, dynamic>.unmodifiable(json),
    );
  }
}

/// Daily Punch — one row per (employee, day) that has an attendance record.
class DailyPunchRow {
  const DailyPunchRow({
    this.userId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.branch = '',
    this.department = '',
    this.designation = '',
    this.date = '',
    this.status = '',
    this.punchInAt,
    this.punchOutAt,
    this.workedHours = 0,
    this.overtimeHours = 0,
    this.lateMinutes = 0,
  });

  final String userId;
  final String employeeCode;
  final String employeeName;
  final String branch;
  final String department;
  final String designation;
  final String date; // 'YYYY-MM-DD'
  final String status;
  final String? punchInAt; // ISO-8601 (UTC) or null
  final String? punchOutAt;
  final double workedHours;
  final double overtimeHours;
  final int lateMinutes;

  factory DailyPunchRow.fromJson(Map<String, dynamic> j) => DailyPunchRow(
    userId: _s(j['user_id']),
    employeeCode: _s(j['employee_code']),
    employeeName: _s(j['employee_name']),
    branch: _s(j['branch']),
    department: _s(j['department']),
    designation: _s(j['designation']),
    date: _s(j['date']),
    status: _s(j['status']),
    punchInAt: j['punch_in_at'] == null ? null : _s(j['punch_in_at']),
    punchOutAt: j['punch_out_at'] == null ? null : _s(j['punch_out_at']),
    workedHours: _d(j['worked_hours']),
    overtimeHours: _d(j['overtime_hours']),
    lateMinutes: _i(j['late_minutes']),
  );
}

/// Working Hours — worked + OT hours rolled up per employee, with a totals footer.
class WorkingHoursRow {
  const WorkingHoursRow({
    this.userId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.branch = '',
    this.department = '',
    this.designation = '',
    this.daysPresent = 0,
    this.workedHours = 0,
    this.overtimeHours = 0,
  });

  final String userId;
  final String employeeCode;
  final String employeeName;
  final String branch;
  final String department;
  final String designation;
  final int daysPresent;
  final double workedHours;
  final double overtimeHours;

  factory WorkingHoursRow.fromJson(Map<String, dynamic> j) => WorkingHoursRow(
    userId: _s(j['user_id']),
    employeeCode: _s(j['employee_code']),
    employeeName: _s(j['employee_name']),
    branch: _s(j['branch']),
    department: _s(j['department']),
    designation: _s(j['designation']),
    daysPresent: _i(j['days_present']),
    workedHours: _d(j['worked_hours']),
    overtimeHours: _d(j['overtime_hours']),
  );
}

class WorkingHoursTotals {
  const WorkingHoursTotals({
    this.daysPresent = 0,
    this.workedHours = 0,
    this.overtimeHours = 0,
  });
  final int daysPresent;
  final double workedHours;
  final double overtimeHours;

  factory WorkingHoursTotals.fromJson(Map<String, dynamic>? j) =>
      WorkingHoursTotals(
        daysPresent: _i(j?['days_present']),
        workedHours: _d(j?['worked_hours']),
        overtimeHours: _d(j?['overtime_hours']),
      );
}

class WorkingHoursReport {
  const WorkingHoursReport({
    this.rows = const [],
    this.totals = const WorkingHoursTotals(),
  });
  final List<WorkingHoursRow> rows;
  final WorkingHoursTotals totals;

  factory WorkingHoursReport.fromJson(Map<String, dynamic> j) =>
      WorkingHoursReport(
        rows: ((j['rows'] as List?) ?? const [])
            .map((e) => WorkingHoursRow.fromJson(e as Map<String, dynamic>))
            .toList(),
        totals: WorkingHoursTotals.fromJson(
          j['totals'] as Map<String, dynamic>?,
        ),
      );
}

/// Leave Taken — approved leave grouped per (employee, leave type).
class LeaveTakenRow {
  const LeaveTakenRow({
    this.userId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.branch = '',
    this.leaveType = '',
    this.isPaid = false,
    this.totalDays = 0,
    this.requestCount = 0,
  });

  final String userId;
  final String employeeCode;
  final String employeeName;
  final String branch;
  final String leaveType;
  final bool isPaid;
  final double totalDays;
  final int requestCount;

  factory LeaveTakenRow.fromJson(Map<String, dynamic> j) => LeaveTakenRow(
    userId: _s(j['user_id']),
    employeeCode: _s(j['employee_code']),
    employeeName: _s(j['employee_name']),
    branch: _s(j['branch']),
    leaveType: _s(j['leave_type']),
    isPaid: _b(j['is_paid']),
    totalDays: _d(j['total_days']),
    requestCount: _i(j['request_count']),
  );
}

/// Correction report (C1) — one row per reason_category with its outcome breakdown.
class CorrectionReportRow {
  const CorrectionReportRow({
    this.reasonCategory = 'other',
    this.reasonCategoryLabel = 'Other',
    this.total = 0,
    this.applied = 0,
    this.pending = 0,
    this.rejected = 0,
  });

  final String reasonCategory;
  final String reasonCategoryLabel;
  final int total;
  final int applied;
  final int pending;
  final int rejected;

  factory CorrectionReportRow.fromJson(Map<String, dynamic> j) =>
      CorrectionReportRow(
        reasonCategory: _s(j['reason_category']).isEmpty
            ? 'other'
            : _s(j['reason_category']),
        reasonCategoryLabel: _s(j['reason_category_label']).isEmpty
            ? 'Other'
            : _s(j['reason_category_label']),
        total: _i(j['total']),
        applied: _i(j['applied']),
        pending: _i(j['pending']),
        rejected: _i(j['rejected']),
      );
}

class CorrectionReportTotals {
  const CorrectionReportTotals({
    this.total = 0,
    this.applied = 0,
    this.pending = 0,
    this.rejected = 0,
  });
  final int total;
  final int applied;
  final int pending;
  final int rejected;

  factory CorrectionReportTotals.fromJson(Map<String, dynamic>? j) =>
      CorrectionReportTotals(
        total: _i(j?['total']),
        applied: _i(j?['applied']),
        pending: _i(j?['pending']),
        rejected: _i(j?['rejected']),
      );
}

class CorrectionReport {
  const CorrectionReport({
    this.rows = const [],
    this.totals = const CorrectionReportTotals(),
  });
  final List<CorrectionReportRow> rows;
  final CorrectionReportTotals totals;

  factory CorrectionReport.fromJson(Map<String, dynamic> j) => CorrectionReport(
    rows: ((j['rows'] as List?) ?? const [])
        .map((e) => CorrectionReportRow.fromJson(e as Map<String, dynamic>))
        .toList(),
    totals: CorrectionReportTotals.fromJson(
      j['totals'] as Map<String, dynamic>?,
    ),
  );
}

/// OT-hours report (C2) — OT hours per employee. `cost` is GATED (null) until Day-9 OT
/// payout; [OvertimeReport.costAvailable] stays false so the UI labels the column.
class OvertimeRow {
  const OvertimeRow({
    this.userId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.branch = '',
    this.overtimeHours = 0,
    this.daysWithOvertime = 0,
    this.cost,
  });

  final String userId;
  final String employeeCode;
  final String employeeName;
  final String branch;
  final double overtimeHours;
  final int daysWithOvertime;
  final double? cost; // null until Day-9 OT payout

  factory OvertimeRow.fromJson(Map<String, dynamic> j) => OvertimeRow(
    userId: _s(j['user_id']),
    employeeCode: _s(j['employee_code']),
    employeeName: _s(j['employee_name']),
    branch: _s(j['branch']),
    overtimeHours: _d(j['overtime_hours']),
    daysWithOvertime: _i(j['days_with_overtime']),
    cost: j['cost'] == null ? null : _d(j['cost']),
  );
}

class OvertimeReport {
  const OvertimeReport({
    this.rows = const [],
    this.overtimeHours = 0,
    this.costAvailable = false,
  });

  final List<OvertimeRow> rows;
  final double overtimeHours; // totals.overtime_hours
  final bool costAvailable;

  factory OvertimeReport.fromJson(Map<String, dynamic> j) {
    final totals = (j['totals'] as Map?)?.cast<String, dynamic>();
    return OvertimeReport(
      rows: ((j['rows'] as List?) ?? const [])
          .map((e) => OvertimeRow.fromJson(e as Map<String, dynamic>))
          .toList(),
      overtimeHours: _d(totals?['overtime_hours']),
      costAvailable: _b(j['cost_available']),
    );
  }
}
