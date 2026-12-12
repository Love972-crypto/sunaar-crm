// Payroll RUN header model — `payroll_runs` (HRMS Phase 3 · Day 5/6 · §5.4/§5.9).
// Mirrors the backend RUN_COLS in src/routes/payrollRuns.js exactly:
//   id, tenant_id, period_start ('YYYY-MM-DD'), period_end ('YYYY-MM-DD'), type, status,
//   branch_id, group_id, totals (jsonb), finalized_by, finalized_at, paid_by, paid_at,
//   created_by, created_at, updated_at
//
// A run is ONE period × scope (branch_id NULL = whole-tenant ALL-BRANCH). State machine:
// draft → finalized → paid (definalize undoes finalize; a PAID run is irreversible). The
// `totals` jsonb is written on every recompute and carries the run-level money + the
// SKIP-and-FLAG `excluded[]` list (D5.1) the Day-6 register surfaces.
//
// DEFENSIVE fromJson (mirrors attendance_register.dart): every string defaults to '' / a safe
// value, money in `totals` is `num`, the excluded list parses to [] when absent. `status` is a
// plain string (never asserted against an enum on parse) so an unknown server status degrades
// gracefully rather than throwing.

/// Coerce a JSON money/number field to `num` (NUMERIC may serialize as number or quoted string).
num _num(Object? o) {
  if (o is num) return o;
  if (o is String) return num.tryParse(o.trim()) ?? 0;
  return 0;
}

int _int(Object? o) {
  if (o is num) return o.toInt();
  if (o is String) return int.tryParse(o.trim()) ?? 0;
  return 0;
}

/// Authoritative modules offered by Process Payroll and accepted by the
/// finalized-run registry filter. Legacy NULL/blank run headers resolve to the
/// standard monthly module.
const kPayrollRunModuleLabels = <String>[
  'Monthly Payroll',
  'Monthly Payroll (without Compliance)',
];

/// Authoritative visible scope categories for a run header. These keys are the
/// validated `group_scope` query values used by the history endpoint.
const kPayrollRunGroupScopeLabels = <String, String>{
  'group_scoped': 'Group-scoped',
  'all_branches': 'All branches',
  'branch': 'Branch',
};

String payrollRunModuleLabel(PayrollRun run) {
  final raw = run.type?.trim() ?? '';
  if (raw.isEmpty) return kPayrollRunModuleLabels.first;
  final normalized = raw.toLowerCase();
  for (final label in kPayrollRunModuleLabels) {
    if (label.toLowerCase() == normalized) return label;
  }
  return raw;
}

String payrollRunGroupScopeKey(PayrollRun run) {
  if ((run.groupId ?? '').isNotEmpty) return 'group_scoped';
  return run.isAllBranch ? 'all_branches' : 'branch';
}

String payrollRunGroupScopeLabel(PayrollRun run) =>
    kPayrollRunGroupScopeLabels[payrollRunGroupScopeKey(run)]!;

/// One employee SKIPPED from a run — D5.1. Surfaced in the register so the admin
/// sees who was left out and why (never a silent 0/NaN line). reason ∈
/// {'no_salary','no_compensation','legacy_hourly_unmigrated',
/// 'compensation_change_in_period','compensation_not_cover_period','no_group',
/// 'no_active_payable_span'}.
class ExcludedEmployee {
  const ExcludedEmployee({this.userId, this.name = '', this.reason = ''});

  final String? userId;
  final String name;
  final String reason;

  /// A human label for the exclusion reason (UI fallback to the raw code if unknown).
  String get reasonLabel {
    switch (reason) {
      case 'no_salary':
        return 'No monthly salary set';
      case 'no_compensation':
        return 'No effective compensation set';
      case 'legacy_hourly_unmigrated':
        return 'Legacy hourly rate needs daily-rate setup';
      case 'compensation_change_in_period':
        return 'Pay changes inside this period';
      case 'compensation_not_cover_period':
        return 'Compensation does not cover this period';
      case 'no_group':
        return 'No payroll group resolved';
      case 'no_active_payable_span':
        return 'Not active on any payable day in this period';
      default:
        return reason;
    }
  }

  factory ExcludedEmployee.fromJson(Map<String, dynamic> j) => ExcludedEmployee(
    userId: j['user_id']?.toString(),
    name: (j['name'] ?? '').toString(),
    reason: (j['reason'] ?? '').toString(),
  );
}

/// The run-level `totals` jsonb — money the admin finalizes on + the excluded list.
class RunTotals {
  const RunTotals({
    this.employeeCount = 0,
    this.netPayable = 0,
    this.grossEarnings = 0,
    this.excluded = const [],
    this.excludedCount = 0,
    this.recomputedAt,
  });

  /// Count of LINES produced (in-scope employees that were NOT excluded).
  final int employeeCount;
  final num netPayable;
  final num grossEarnings;
  final List<ExcludedEmployee> excluded;
  final int excludedCount;

  /// ISO-8601 timestamp of the last recompute, or null on a never-computed draft.
  final String? recomputedAt;

  factory RunTotals.fromJson(Map<String, dynamic> j) => RunTotals(
    employeeCount: _int(j['employee_count']),
    netPayable: _num(j['net_payable']),
    grossEarnings: _num(j['gross_earnings']),
    excluded: ((j['excluded'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ExcludedEmployee.fromJson(e.cast<String, dynamic>()))
        .toList(),
    excludedCount: _int(j['excluded_count']),
    recomputedAt: j['recomputed_at']?.toString(),
  );
}

/// A payroll run header (one period × scope) and its lifecycle state.
class PayrollRun {
  const PayrollRun({
    this.id = '',
    this.periodStart = '',
    this.periodEnd = '',
    this.type,
    this.status = 'draft',
    this.branchId,
    this.groupId,
    this.totals = const RunTotals(),
    this.finalizedBy,
    this.finalizedAt,
    this.paidBy,
    this.paidAt,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String periodStart; // 'YYYY-MM-DD'
  final String periodEnd; // 'YYYY-MM-DD'

  /// The payroll type label (e.g. 'Monthly Payroll'); nullable.
  final String? type;

  /// 'draft' | 'finalized' | 'paid' (plain string — never throws on an unknown value).
  final String status;

  /// The single branch this run is scoped to; NULL = whole-tenant ALL-BRANCH run.
  final String? branchId;

  /// An optional explicit group filter applied at create.
  final String? groupId;

  final RunTotals totals;

  final String? finalizedBy;
  final String? finalizedAt;
  final String? paidBy;
  final String? paidAt;
  final String? createdBy;
  final String? createdAt;
  final String? updatedAt;

  bool get isDraft => status == 'draft';
  bool get isFinalized => status == 'finalized';
  bool get isPaid => status == 'paid';

  /// True once the period is LOCKED (finalized OR paid) — recompute/edit are forbidden and
  /// the register must render read-only from the persisted columns + snapshot (D5.4/L-IMMUT-1).
  bool get isLocked => isFinalized || isPaid;

  /// Whole-tenant run (no single-branch scope).
  bool get isAllBranch => branchId == null;

  factory PayrollRun.fromJson(Map<String, dynamic> j) {
    final t = j['totals'];
    return PayrollRun(
      id: (j['id'] ?? '').toString(),
      periodStart: (j['period_start'] ?? '').toString(),
      periodEnd: (j['period_end'] ?? '').toString(),
      type: j['type']?.toString(),
      status: (j['status'] ?? 'draft').toString(),
      branchId: j['branch_id']?.toString(),
      groupId: j['group_id']?.toString(),
      totals: t is Map
          ? RunTotals.fromJson(t.cast<String, dynamic>())
          : const RunTotals(),
      finalizedBy: j['finalized_by']?.toString(),
      finalizedAt: j['finalized_at']?.toString(),
      paidBy: j['paid_by']?.toString(),
      paidAt: j['paid_at']?.toString(),
      createdBy: j['created_by']?.toString(),
      createdAt: j['created_at']?.toString(),
      updatedAt: j['updated_at']?.toString(),
    );
  }
}
