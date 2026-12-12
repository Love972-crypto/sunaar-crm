import 'leave_request.dart' show leaveNum;

/// A per-leave-type balance for the current FY (Day 63) — the GET /v1/leave/balance row.
/// `available` IS the GENERATED closing (opening + accrued − used − …); `opening` is always 0 in
/// V1 (carry-forward is a Phase-4 payroll concern) so the card shows Accrued / Used / Available.
/// All four numeric fields are NUMERIC strings → parse via [leaveNum].
class LeaveBalance {
  const LeaveBalance({
    required this.leaveTypeId,
    required this.key,
    required this.name,
    required this.accrualPattern,
    this.genderRestriction,
    required this.defaultAnnualQuota,
    required this.accrued,
    required this.used,
    required this.available,
    this.isPaid = true,
    this.accrualEveryNPresentDays,
  });

  final String leaveTypeId; // for POST /requests (GET /balance is the only type source for an employee)
  final String key; // EL/CL/SL/ML/PtL/UL
  final String name;
  final String accrualPattern; // monthly | annual | on_join | per_present_days
  final String? genderRestriction; // 'female' | 'male' | null
  final double defaultAnnualQuota;
  final double accrued;
  final double used;
  final double available;

  /// false ⇒ unpaid (LWP): never balance-capped — the server skips the insufficient_balance
  /// gate; payroll docks the approved days instead. Drives the "no limit" chip label.
  final bool isPaid;

  /// Earned-mode divisor (accrual_pattern = 'per_present_days'): every N present-day-credits
  /// earn 1 leave, settled month-end. Null for every other pattern (and pre-migration).
  final int? accrualEveryNPresentDays;

  /// Hidden from the apply dropdown until a gender-capture field ships (Vipin decision, Day 62).
  bool get isGenderRestricted => genderRestriction != null;

  /// Monthly types (EL) accrue over the year — a 0 early in the FY is "accrues monthly", not empty.
  bool get isMonthly => accrualPattern == 'monthly';

  /// Attendance-earned types — a 0 early on is "earns 1 per N present days", not empty.
  bool get isEarned => accrualPattern == 'per_present_days';

  factory LeaveBalance.fromJson(Map<String, dynamic> j) => LeaveBalance(
    leaveTypeId: (j['leave_type_id'] ?? '').toString(),
    key: (j['key'] ?? '').toString(),
    name: (j['name'] ?? j['key'] ?? 'Leave').toString(),
    accrualPattern: (j['accrual_pattern'] ?? 'annual').toString(),
    genderRestriction: j['gender_restriction']?.toString(),
    defaultAnnualQuota: leaveNum(j['default_annual_quota']),
    accrued: leaveNum(j['accrued']),
    used: leaveNum(j['used']),
    available: leaveNum(j['available']),
    isPaid: j['is_paid'] != false, // absent (older server) → paid
    accrualEveryNPresentDays: (j['accrual_every_n_present_days'] as num?)
        ?.toInt(),
  );
}
