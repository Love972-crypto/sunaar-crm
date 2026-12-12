/// A tenant user/employee as returned by `GET /v1/users` (src/routes/users.js)
/// and inside `GET /v1/branches/:id`'s `employees[]`. Used by the branch manager
/// picker and the branch-detail employee list. Day-27 (User management) reuses
/// this same model for the UserManagementPage.
///
/// Only non-sensitive columns are modelled — the backend never returns
/// password_hash / totp_secret.
class ManagedUser {
  final String id;
  final String name;
  final String? email;
  final String? mobile;
  final String role;
  final String? branchId;
  final String? branchName;
  final String? departmentId;
  final String? departmentName;
  final String? designationId;
  final String? designationName;
  final int?
  designationLevel; // seniority rank 1-99 (lower = more senior); null if unset
  final String? shiftId;
  final String? shiftName;
  final String? reportingToUserId;
  final String? reportingToName;
  final DateTime? dateOfJoining;
  final bool isActive;
  final bool isEmailVerified;
  final bool isCrmUser;

  /// OFF = holds a CRM login but is never handed a NEW lead (manager / accounts / owner).
  final bool receivesLeads;
  final String? partnerType;
  final String? empCode;
  final DateTime? lastLoginAt;
  final DateTime? createdAt;

  // HRMS Phase-1 employee fields (Day 1 columns; all nullable / dormant until set).
  // Statutory.
  final String? pfAccountNo;
  final String? uanNo;
  final String? esicIpNo;
  final String? panNo;
  final bool? pfApplicable;
  final bool? esiApplicable;
  // Compensation (flat pay). monthlySalary is a String? because node-pg returns
  // NUMERIC as a string — mirror AttendanceRecord.lateFineAmount; do NOT use double.
  final String? salaryType;
  final String? monthlySalary;
  // Bank.
  final String? bankAccountNo;
  final String? bankIfsc;
  final String? bankName;
  final String? bankHolderName;
  // Personal.
  final DateTime? dob;
  final String? gender;
  final String? address;
  final String? emergencyContactName;
  final String? emergencyContactPhone;

  const ManagedUser({
    required this.id,
    required this.name,
    this.email,
    this.mobile,
    this.role = 'user',
    this.branchId,
    this.branchName,
    this.departmentId,
    this.departmentName,
    this.designationId,
    this.designationName,
    this.designationLevel,
    this.shiftId,
    this.shiftName,
    this.reportingToUserId,
    this.reportingToName,
    this.dateOfJoining,
    this.isActive = true,
    this.isEmailVerified = false,
    this.isCrmUser = false,
    this.receivesLeads = true,
    this.partnerType,
    this.empCode,
    this.lastLoginAt,
    this.createdAt,
    this.pfAccountNo,
    this.uanNo,
    this.esicIpNo,
    this.panNo,
    this.pfApplicable,
    this.esiApplicable,
    this.salaryType,
    this.monthlySalary,
    this.bankAccountNo,
    this.bankIfsc,
    this.bankName,
    this.bankHolderName,
    this.dob,
    this.gender,
    this.address,
    this.emergencyContactName,
    this.emergencyContactPhone,
  });

  /// Human label for the role (e.g. 'manager' → 'Manager').
  String get roleLabel {
    final words = role.split('_');
    if (words.isEmpty) return role;
    final first = words.first;
    final head = first.isEmpty
        ? first
        : first[0].toUpperCase() + first.substring(1);
    return [head, ...words.skip(1)].join(' ');
  }

  /// Identity label for a searchable picker: `emp code · name · branch`
  /// (employee identity = code + name + branch wherever a person appears). Code/branch are
  /// omitted when the backend hasn't set them; pass [roleLabel] as the picker's `searchText`
  /// so a role query still matches without cluttering the visible label.
  String get pickerLabel {
    final parts = <String>[
      if ((empCode ?? '').trim().isNotEmpty) empCode!.trim(),
      name,
      if ((branchName ?? '').trim().isNotEmpty) branchName!.trim(),
    ];
    return parts.join(' · ');
  }

  static DateTime? _dt(Object? v) =>
      v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

  // node-pg returns NUMERIC as a String; keep it as-is, but coerce a num to a
  // 2-decimal String for safety (mirrors AttendanceRecord._money, but nullable).
  static String? _money(Object? v) =>
      v == null ? null : (v is num ? v.toStringAsFixed(2) : v.toString());

  static bool? _boolOrNull(Object? v) => v is bool ? v : null;

  factory ManagedUser.fromJson(Map<String, dynamic> j) {
    return ManagedUser(
      id: j['id'] as String,
      name: (j['name'] ?? '').toString(),
      email: j['email'] as String?,
      mobile: j['mobile'] as String?,
      role: (j['role'] ?? 'user').toString(),
      branchId: j['branch_id'] as String?,
      branchName: j['branch_name'] as String?,
      departmentId: j['department_id'] as String?,
      departmentName: j['department_name'] as String?,
      designationId: j['designation_id'] as String?,
      designationName: j['designation_name'] as String?,
      designationLevel: (j['designation_level'] as num?)?.toInt(),
      shiftId: j['shift_id'] as String?,
      shiftName: j['shift_name'] as String?,
      reportingToUserId: j['reporting_to_user_id'] as String?,
      reportingToName: j['reporting_to_name'] as String?,
      dateOfJoining: _dt(j['date_of_joining']),
      isActive: j['is_active'] != false,
      isEmailVerified: j['is_email_verified'] == true,
      isCrmUser: j['is_crm_user'] == true,
      receivesLeads: j['receives_leads'] != false,
      partnerType: j['partner_type'] as String?,
      empCode: j['emp_code'] as String?,
      lastLoginAt: _dt(j['last_login_at']),
      createdAt: _dt(j['created_at']),
      pfAccountNo: j['pf_account_no'] as String?,
      uanNo: j['uan_no'] as String?,
      esicIpNo: j['esic_ip_no'] as String?,
      panNo: j['pan_no'] as String?,
      pfApplicable: _boolOrNull(j['pf_applicable']),
      esiApplicable: _boolOrNull(j['esi_applicable']),
      salaryType: j['salary_type'] as String?,
      monthlySalary: _money(j['monthly_salary']),
      bankAccountNo: j['bank_account_no'] as String?,
      bankIfsc: j['bank_ifsc'] as String?,
      bankName: j['bank_name'] as String?,
      bankHolderName: j['bank_holder_name'] as String?,
      dob: _dt(j['dob']),
      gender: j['gender'] as String?,
      address: j['address'] as String?,
      emergencyContactName: j['emergency_contact_name'] as String?,
      emergencyContactPhone: j['emergency_contact_phone'] as String?,
    );
  }
}
