import 'leave_request.dart' show leaveNum;

/// A tenant leave-policy row — the /v1/leave/types CRUD payload (Leave Policy, 2026-07-03).
/// NUMERIC columns arrive as strings (node-pg) → parse via [leaveNum]. `requestsCount` /
/// `pendingCount` are the list endpoint's usage counters (informational — deactivation is
/// never blocked; they just tell the admin what a toggle touches).
class LeaveType {
  const LeaveType({
    required this.id,
    required this.key,
    required this.name,
    required this.isPaid,
    required this.isActive,
    required this.defaultAnnualQuota,
    required this.accrualPattern,
    double? defaultEntitlementAmount,
    this.isFlexibleOff = false,
    this.assignedCount = 0,
    this.accrualEveryNPresentDays,
    this.requiresDocAboveDays,
    this.genderRestriction,
    this.minServiceMonths = 0,
    this.requestsCount = 0,
    this.pendingCount = 0,
    this.canDelete = false,
  }) : defaultEntitlementAmount =
           defaultEntitlementAmount ??
           (accrualPattern == 'monthly'
               ? defaultAnnualQuota / 12
               : defaultAnnualQuota);

  final String id;
  final String
  key; // immutable identity (EL/CL/UL/custom); `name` is the relabel path
  final String name;
  final bool isPaid; // false ⇒ LWP: no balance cap, payroll docks the day
  final bool
  isActive; // false ⇒ hidden from apply/balances/accrual; history unaffected
  final double defaultAnnualQuota;

  /// Direct amount for one accrual cycle. Monthly policies display/edit this
  /// value (for example 4 days/month), never the legacy annualized value 48.
  final double defaultEntitlementAmount;
  final String
  accrualPattern; // monthly | annual | on_join | per_present_days | on_earn (comp-off, legacy)
  final bool isFlexibleOff;
  final int assignedCount;
  final int? accrualEveryNPresentDays; // earned-mode N (per_present_days only)
  final double? requiresDocAboveDays;
  final String? genderRestriction; // null | 'male' | 'female'
  final int minServiceMonths;
  final int requestsCount;
  final int pendingCount;

  /// Server-authoritative permanent-delete gate. Missing on an older server is
  /// deliberately false so a rolling deployment fails closed.
  final bool canDelete;

  bool get isEarned => accrualPattern == 'per_present_days';

  factory LeaveType.fromJson(Map<String, dynamic> j) => LeaveType(
    id: (j['id'] ?? '').toString(),
    key: (j['key'] ?? '').toString(),
    name: (j['name'] ?? j['key'] ?? 'Leave').toString(),
    isPaid: j['is_paid'] != false,
    isActive: j['is_active'] != false,
    defaultAnnualQuota: leaveNum(j['default_annual_quota']),
    defaultEntitlementAmount: j['default_entitlement_amount'] == null
        ? null
        : leaveNum(j['default_entitlement_amount']),
    accrualPattern: (j['accrual_pattern'] ?? 'annual').toString(),
    isFlexibleOff: j['is_flexible_off'] == true,
    assignedCount: (j['assigned_count'] as num?)?.toInt() ?? 0,
    accrualEveryNPresentDays: (j['accrual_every_n_present_days'] as num?)
        ?.toInt(),
    requiresDocAboveDays: j['requires_doc_above_days'] == null
        ? null
        : leaveNum(j['requires_doc_above_days']),
    genderRestriction: j['gender_restriction']?.toString(),
    minServiceMonths: (j['min_service_months'] as num?)?.toInt() ?? 0,
    requestsCount: (j['requests_count'] as num?)?.toInt() ?? 0,
    pendingCount: (j['pending_count'] as num?)?.toInt() ?? 0,
    canDelete: j['can_delete'] == true,
  );
}
