/// A department as returned by `GET /v1/departments` (src/routes/departments.js).
/// Belongs to ONE branch; `headName`/`branchName` are joined for display.
class Department {
  const Department({
    required this.id,
    required this.name,
    required this.branchId,
    this.branchName,
    this.headUserId,
    this.headName,
    this.isActive = true,
    this.employeeCount = 0,
  });

  final String id;
  final String name;
  final String branchId;
  final String? branchName;
  final String? headUserId;
  final String? headName;
  final bool isActive;
  final int employeeCount;

  static int _int(Object? o) => o is int
      ? o
      : o is num
          ? o.toInt()
          : (o is String ? int.tryParse(o) ?? 0 : 0);

  factory Department.fromJson(Map<String, dynamic> j) {
    return Department(
      id: j['id'] as String,
      name: (j['name'] ?? '').toString(),
      branchId: (j['branch_id'] ?? '').toString(),
      branchName: j['branch_name'] as String?,
      headUserId: j['head_user_id'] as String?,
      headName: j['head_name'] as String?,
      isActive: j['is_active'] != false,
      employeeCount: _int(j['employee_count']),
    );
  }
}
