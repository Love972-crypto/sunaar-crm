enum LeaveAssignmentState { active, scheduled, expired, cancelled }

class LeaveAssignment {
  const LeaveAssignment({
    required this.id,
    required this.userId,
    required this.employeeName,
    required this.entitlementAmount,
    required this.effectiveFrom,
    this.accrualPattern = 'annual',
    this.isFlexibleOff = false,
    this.employeeCode,
    this.branchName,
    this.effectiveTo,
    this.cancelledAt,
  });

  final String id;
  final String userId;
  final String employeeName;
  final String? employeeCode;
  final String? branchName;
  final double entitlementAmount;
  final String effectiveFrom;
  final String? effectiveTo;
  final String accrualPattern;
  final bool isFlexibleOff;
  final String? cancelledAt;

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static DateTime? _parseDate(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(value.trim());
    return parsed == null ? null : _dateOnly(parsed);
  }

  DateTime? get effectiveFromDate => _parseDate(effectiveFrom);
  DateTime? get effectiveToDate => _parseDate(effectiveTo);

  bool endsOn(DateTime date) => effectiveToDate == _dateOnly(date);

  LeaveAssignmentState stateOn(DateTime date) {
    if (cancelledAt != null && cancelledAt!.isNotEmpty) {
      return LeaveAssignmentState.cancelled;
    }
    final on = _dateOnly(date);
    final start = _parseDate(effectiveFrom);
    final end = _parseDate(effectiveTo);
    if (start != null && start.isAfter(on)) {
      return LeaveAssignmentState.scheduled;
    }
    if (end != null && end.isBefore(on)) {
      return LeaveAssignmentState.expired;
    }
    return LeaveAssignmentState.active;
  }

  bool overlaps(DateTime from, DateTime? to) {
    if (stateOn(from) == LeaveAssignmentState.cancelled) return false;
    final start = _parseDate(effectiveFrom);
    final end = _parseDate(effectiveTo);
    final rangeFrom = _dateOnly(from);
    final rangeTo = to == null ? null : _dateOnly(to);
    if (rangeTo != null && start != null && start.isAfter(rangeTo)) {
      return false;
    }
    if (end != null && end.isBefore(rangeFrom)) return false;
    return true;
  }

  bool get isCurrent => stateOn(DateTime.now()) == LeaveAssignmentState.active;

  factory LeaveAssignment.fromJson(Map<String, dynamic> json) {
    double money(dynamic value) => value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '') ?? 0;
    return LeaveAssignment(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      employeeName: (json['employee_name'] ?? 'Employee').toString(),
      employeeCode: json['employee_code']?.toString(),
      branchName: json['branch_name']?.toString(),
      entitlementAmount: money(json['entitlement_amount']),
      effectiveFrom: (json['effective_from'] ?? '').toString(),
      effectiveTo: json['effective_to']?.toString(),
      accrualPattern: (json['accrual_pattern'] ?? 'annual').toString(),
      isFlexibleOff: json['is_flexible_off'] == true,
      cancelledAt: json['cancelled_at']?.toString(),
    );
  }
}

class LeaveAssignmentPage {
  const LeaveAssignmentPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<LeaveAssignment> items;
  final int page;
  final int limit;
  final int total;
}
