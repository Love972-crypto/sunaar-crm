class CompensationVersion {
  const CompensationVersion({
    required this.id,
    required this.userId,
    required this.version,
    required this.effectiveFrom,
    required this.payBasis,
    required this.rateAmount,
    required this.reason,
    required this.source,
    required this.createdAt,
    this.effectiveTo,
    this.payrollGroupId,
    this.createdBy,
    this.activeNow,
  });

  final String id;
  final String userId;
  final int version;
  final String effectiveFrom;
  final String? effectiveTo;
  final String payBasis;
  final double rateAmount;
  final String? payrollGroupId;
  final String reason;
  final String source;
  final String createdAt;
  final String? createdBy;
  final bool? activeNow;

  bool get isCurrent =>
      activeNow ?? (effectiveTo == null || effectiveTo!.isEmpty);

  bool get isUpcoming {
    final date = DateTime.tryParse(effectiveFrom);
    if (date == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return date.isAfter(today);
  }

  factory CompensationVersion.fromJson(Map<String, dynamic> json) {
    final rate = json['rate_amount'];
    return CompensationVersion(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      version: (json['version'] as num?)?.toInt() ?? 0,
      effectiveFrom: (json['effective_from'] ?? '').toString(),
      effectiveTo: json['effective_to']?.toString(),
      payBasis: (json['pay_basis'] ?? 'monthly').toString(),
      rateAmount: rate is num
          ? rate.toDouble()
          : double.tryParse(rate?.toString() ?? '') ?? 0,
      payrollGroupId: json['payroll_group_id']?.toString(),
      reason: (json['reason'] ?? '').toString(),
      source: (json['source'] ?? 'manual').toString(),
      createdBy: json['created_by']?.toString(),
      createdAt: (json['created_at'] ?? '').toString(),
      activeNow: json['is_current'] as bool?,
    );
  }
}

class CompensationHistory {
  const CompensationHistory({
    required this.versions,
    this.current,
    this.resolvedPayrollGroup,
    this.payrollGroupResolutionSource = 'unresolved',
  });

  final CompensationVersion? current;
  final List<CompensationVersion> versions;
  final ResolvedPayrollGroup? resolvedPayrollGroup;
  final String payrollGroupResolutionSource;
}

class ResolvedPayrollGroup {
  const ResolvedPayrollGroup({
    required this.id,
    required this.name,
    required this.isActive,
  });

  final String id;
  final String name;
  final bool isActive;

  factory ResolvedPayrollGroup.fromJson(Map<String, dynamic> json) =>
      ResolvedPayrollGroup(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'Payroll group').toString(),
        isActive: json['is_active'] == true,
      );
}
