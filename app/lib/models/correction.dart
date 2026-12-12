/// Attendance-correction models (Day 58) — parse the backend CORR_COLS shape.
///
/// `attendanceDate` is the server 'YYYY-MM-DD' STRING (never localize the key — format
/// for DISPLAY only). `employeeName` is present ONLY on the admin queue (GET /corrections),
/// never on the employee's own /me list, so it is nullable. The 5 reachable `finalStatus`
/// values are pending | branch_approved | branch_rejected | company_rejected | applied.
library;

DateTime? _dt(dynamic v) => v == null ? null : DateTime.tryParse(v.toString());

int _i(dynamic v) => v is int ? v : int.tryParse('${v ?? ''}') ?? 0;

/// Day-5 (Phase 4 / Epic B5): the additive correction reason-category enum + its labels.
/// Mirrors the CHECK in `migrate-corrections-reason-category.sql` and the keys in
/// `attendance.js` (CORR_REASON_CATEGORIES / CORR_REASON_CATEGORY_LABEL) — keys↔labels live
/// in ONE place per side. 'other' is the catch-all legacy free-text rows are backfilled to
/// and the only category that still REQUIRES a free-text note. A legacy row with a null/blank
/// `reason_category` is treated as 'other' so it still renders a chip + its original note.
const List<String> kCorrectionReasonCategories = [
  'forgot_punch',
  'wrong_time',
  'on_duty',
  'network_issue',
  'other',
];

const Map<String, String> kCorrectionReasonCategoryLabels = {
  'forgot_punch': 'Forgot to punch',
  'wrong_time': 'Wrong time recorded',
  'on_duty': 'On duty / field work',
  'network_issue': 'Network issue',
  'other': 'Other',
};

/// The human label for a reason-category key (or for a legacy null/blank → 'Other').
String correctionReasonCategoryLabel(String? key) {
  final k = (key == null || key.trim().isEmpty) ? 'other' : key.trim();
  return kCorrectionReasonCategoryLabels[k] ?? kCorrectionReasonCategoryLabels['other']!;
}

class Correction {
  Correction({
    required this.id,
    required this.attendanceRecordId,
    required this.branchId,
    required this.finalStatus,
    required this.reason,
    required this.attendanceDate,
    this.reasonCategory,
    this.requestedPunchInAt,
    this.requestedPunchOutAt,
    this.currentPunchInAt,
    this.currentPunchOutAt,
    this.branchAdminNote,
    this.companyAdminNote,
    this.createdAt,
    this.employeeName,
    this.employeeCode,
    this.branchName,
    this.departmentName,
    this.designationName,
    this.employeeCorrectionCount = 0,
    this.patternWeekCount = 0,
  });

  final String id; // correction UUID
  final String attendanceRecordId; // BIGINT as text
  final String branchId; // UUID
  final String finalStatus;
  final String reason;

  /// Day-5 additive enum (nullable). Legacy rows are null/blank → treat as 'other'
  /// via [reasonCategoryKey] / [correctionReasonCategoryLabel].
  final String? reasonCategory;
  final String attendanceDate; // 'YYYY-MM-DD'
  final DateTime? requestedPunchInAt;
  final DateTime? requestedPunchOutAt;
  final DateTime?
  currentPunchInAt; // the record's CURRENT punch-in (mutates after apply)
  final DateTime? currentPunchOutAt;
  final String? branchAdminNote;
  final String? companyAdminNote;
  final DateTime? createdAt;
  final String? employeeName; // admin queue only
  final String? employeeCode;
  final String? branchName;
  final String? departmentName;
  final String? designationName;

  /// Window-fn "this requester's corrections in the SAME filter range" — present ONLY on the
  /// un-paginated CSV export path (the paginated queue uses [patternWeekCount] instead).
  final int employeeCorrectionCount;

  /// Day-5 (B7) pattern flag — the server rolling-7-day COUNT per employee (`pattern_week_count`),
  /// correct regardless of which page is viewed. Drives the amber ">N corrections this week" chip.
  final int patternWeekCount;

  factory Correction.fromJson(Map<String, dynamic> j) => Correction(
    id: (j['id'] ?? '').toString(),
    attendanceRecordId: (j['attendance_record_id'] ?? '').toString(),
    branchId: (j['branch_id'] ?? '').toString(),
    finalStatus: (j['final_status'] ?? 'pending').toString(),
    reason: (j['reason'] ?? '').toString(),
    reasonCategory: (j['reason_category'])?.toString(),
    attendanceDate: (j['attendance_date'] ?? '').toString(),
    requestedPunchInAt: _dt(j['requested_punch_in_at']),
    requestedPunchOutAt: _dt(j['requested_punch_out_at']),
    currentPunchInAt: _dt(j['current_punch_in_at']),
    currentPunchOutAt: _dt(j['current_punch_out_at']),
    branchAdminNote: (j['branch_admin_note'])?.toString(),
    companyAdminNote: (j['company_admin_note'])?.toString(),
    createdAt: _dt(j['created_at']),
    employeeName: (j['employee_name'])?.toString(),
    employeeCode: (j['employee_code'])?.toString(),
    branchName: (j['branch_name'])?.toString(),
    departmentName: (j['department_name'])?.toString(),
    designationName: (j['designation_name'])?.toString(),
    employeeCorrectionCount: _i(j['employee_correction_count']),
    patternWeekCount: _i(j['pattern_week_count']),
  );

  /// The effective category key — a legacy null/blank collapses to 'other'.
  String get reasonCategoryKey =>
      (reasonCategory == null || reasonCategory!.trim().isEmpty)
      ? 'other'
      : reasonCategory!.trim();

  /// The display label for this row's category (legacy → 'Other').
  String get reasonCategoryLabel => correctionReasonCategoryLabel(reasonCategory);

  bool get isPending => finalStatus == 'pending';
  bool get isBranchApproved => finalStatus == 'branch_approved';
  bool get isApplied => finalStatus == 'applied';
  bool get isRejected =>
      finalStatus == 'branch_rejected' || finalStatus == 'company_rejected';
  bool get isTerminal => isApplied || isRejected;

  /// The note shown to the employee on a rejected correction — whichever tier rejected.
  String? get rejectionNote => finalStatus == 'company_rejected'
      ? companyAdminNote
      : (finalStatus == 'branch_rejected' ? branchAdminNote : null);
}

/// The employee's monthly correction-request cap. Counts ALL requests this month,
/// INCLUDING rejected ones (so the UI must say so to avoid a "why am I penalised" moment).
class CorrectionCap {
  const CorrectionCap({required this.used, required this.max});

  final int used;
  final int max;

  bool get atLimit => max > 0 && used >= max;

  factory CorrectionCap.fromJson(Map<String, dynamic> j) =>
      CorrectionCap(used: _i(j['used']), max: _i(j['max']));
}

/// GET /corrections/me — the employee's own corrections plus their live cap, in one call.
class MyCorrections {
  const MyCorrections({required this.corrections, required this.cap});

  final List<Correction> corrections;
  final CorrectionCap cap;
}
