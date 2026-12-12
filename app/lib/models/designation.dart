/// A designation (job title) as returned by `GET /v1/designations`
/// (src/routes/designations.js). Belongs to ONE department; `departmentName` /
/// `branchName` are joined for display. `level` is an optional seniority rank.
class Designation {
  const Designation({
    required this.id,
    required this.name,
    required this.departmentId,
    this.departmentName,
    this.branchName,
    this.level,
    this.isActive = true,
    this.employeeCount = 0,
  });

  final String id;
  final String name;
  final String departmentId;
  final String? departmentName;
  final String? branchName;
  final int? level;
  final bool isActive;
  final int employeeCount;

  static int _int(Object? o) => o is int
      ? o
      : o is num
          ? o.toInt()
          : (o is String ? int.tryParse(o) ?? 0 : 0);

  static int? _intOrNull(Object? o) => o is int
      ? o
      : o is num
          ? o.toInt()
          : (o is String && o.isNotEmpty ? int.tryParse(o) : null);

  factory Designation.fromJson(Map<String, dynamic> j) {
    return Designation(
      id: j['id'] as String,
      name: (j['name'] ?? '').toString(),
      departmentId: (j['department_id'] ?? '').toString(),
      departmentName: j['department_name'] as String?,
      branchName: j['branch_name'] as String?,
      level: _intOrNull(j['level']),
      isActive: j['is_active'] != false,
      employeeCount: _int(j['employee_count']),
    );
  }
}
