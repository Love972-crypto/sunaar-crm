import 'package:dio/dio.dart';

import 'api_client.dart';
import '../models/branch.dart';
import '../models/department.dart';
import '../models/designation.dart';
import '../models/managed_user.dart';
import '../models/shift.dart';

/// One page of `GET /v1/users` — rows + paging meta.
class UserPage {
  const UserPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<ManagedUser> items;
  final int page;
  final int limit;
  final int total;
}

/// Complete active organisation catalogues for the Users register. The backend
/// applies the caller's role/branch boundary before returning these options.
class UserFilterOptions {
  const UserFilterOptions({
    required this.branches,
    required this.departments,
    required this.designations,
    required this.shifts,
  });

  final List<Branch> branches;
  final List<Department> departments;
  final List<Designation> designations;
  final List<Shift> shifts;

  factory UserFilterOptions.fromJson(Map<String, dynamic> json) {
    List<T> parse<T>(String key, T Function(Map<String, dynamic>) fromJson) =>
        ((json[key] as List?) ?? const [])
            .whereType<Map>()
            .map((item) => fromJson(Map<String, dynamic>.from(item)))
            .toList();

    return UserFilterOptions(
      branches: parse('branches', Branch.fromJson),
      departments: parse('departments', Department.fromJson),
      designations: parse('designations', Designation.fromJson),
      shifts: parse('shifts', Shift.fromJson),
    );
  }
}

/// Result of an invite / resend — the backend emails a set-password link, but when
/// SMTP is off (dev) it hands the link (+ a temp password on first invite) back so
/// onboarding isn't blocked. `emailed` says which path happened.
class InviteResult {
  const InviteResult({
    required this.ok,
    required this.emailed,
    this.verificationLink,
    this.defaultPassword,
    this.user,
  });
  final bool ok;
  final bool emailed;
  final String? verificationLink;
  final String? defaultPassword;
  final ManagedUser? user;

  factory InviteResult.fromJson(Map<String, dynamic> j) => InviteResult(
    ok: j['ok'] == true,
    emailed: j['emailed'] == true,
    verificationLink: j['verification_link'] as String?,
    defaultPassword: j['default_password'] as String?,
    user: j['user'] is Map<String, dynamic>
        ? ManagedUser.fromJson(j['user'] as Map<String, dynamic>)
        : null,
  );
}

/// Advisory returned after an employee is deactivated. Asset clearance must
/// never delay access revocation, so this is informational rather than an
/// error/confirmation gate.
class UserAssetDeactivationWarning {
  const UserAssetDeactivationWarning({
    required this.code,
    required this.count,
    required this.blocking,
    required this.checkCompleted,
  });

  final String code;
  final int count;
  final bool blocking;
  final bool checkCompleted;

  factory UserAssetDeactivationWarning.fromJson(Map<String, dynamic> json) =>
      UserAssetDeactivationWarning(
        code: json['code']?.toString() ?? '',
        count: (json['count'] as num?)?.toInt() ?? 0,
        blocking: json['blocking'] == true,
        checkCompleted: json['check_completed'] == true,
      );
}

class UserStatusUpdateResult {
  const UserStatusUpdateResult({required this.user, this.assetWarning});

  final ManagedUser user;
  final UserAssetDeactivationWarning? assetWarning;

  factory UserStatusUpdateResult.fromJson(Map<String, dynamic> json) {
    final warnings = json['warnings'];
    final rawAssetWarning = warnings is Map
        ? warnings['outstanding_assets']
        : null;
    return UserStatusUpdateResult(
      user: ManagedUser.fromJson(
        Map<String, dynamic>.from(json['user'] as Map),
      ),
      assetWarning: rawAssetWarning is Map
          ? UserAssetDeactivationWarning.fromJson(
              Map<String, dynamic>.from(rawAssetWarning),
            )
          : null,
    );
  }
}

/// Typed wrapper over the user endpoints (src/routes/users.js + /auth/signup).
/// Day-27 (User management) — list / detail / invite / edit / resend.
class UserApi {
  UserApi(this._client);
  final ApiClient _client;

  /// `GET /v1/users?branch_id=&role=&search=&status=&active=&page=&limit=`
  /// (admin/super_admin/manager).
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    // Per-column identity funnels (contains-match, applied server-side).
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    // Payroll-group assign pickers: unassigned=true → employees in NO group;
    // payrollGroupId=<id> → that group's current members (for remove).
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    CancelToken? cancelToken,
  }) async {
    final res = await _client.dio.get(
      '/v1/users',
      queryParameters: {
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (departmentId != null && departmentId.isNotEmpty)
          'department_id': departmentId,
        if (designationId != null && designationId.isNotEmpty)
          'designation_id': designationId,
        if (shiftId != null && shiftId.isNotEmpty) 'shift_id': shiftId,
        if (role != null && role.isNotEmpty) 'role': role,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
        if (mobile != null && mobile.trim().isNotEmpty) 'mobile': mobile.trim(),
        if (status != null && status.isNotEmpty) 'status': status,
        if (active != null) 'active': active ? 'true' : 'false',
        // The Users page is employees-only — the owner manages their account
        // from the avatar menu's "My profile" (pickers keep every account).
        if (excludeOwner) 'exclude_owner': 'true',
        if (unassigned) 'unassigned': 'true',
        if (payrollGroupId != null && payrollGroupId.isNotEmpty)
          'payroll_group_id': payrollGroupId,
        'page': page,
        'limit': limit,
      },
      cancelToken: cancelToken,
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => ManagedUser.fromJson(e as Map<String, dynamic>))
        .toList();
    return UserPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// Fetch every matching user through the backend's hard 200-row page cap.
  /// Operational assignment/payroll pickers use this instead of sending an
  /// invalid `limit=500` request or silently omitting later employees.
  Future<List<ManagedUser>> listAll({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? status,
    bool? active,
    bool excludeOwner = false,
    int maxRecords = 5000,
  }) async {
    final items = <ManagedUser>[];
    var page = 1;
    while (items.length < maxRecords) {
      final result = await list(
        branchId: branchId,
        departmentId: departmentId,
        designationId: designationId,
        shiftId: shiftId,
        role: role,
        search: search,
        status: status,
        active: active,
        excludeOwner: excludeOwner,
        page: page,
        limit: 200,
      );
      final remaining = maxRecords - items.length;
      items.addAll(result.items.take(remaining));
      if (result.items.isEmpty ||
          items.length >= result.total ||
          result.items.length < result.limit) {
        break;
      }
      page += 1;
    }
    return items;
  }

  /// Complete role-scoped filter catalogue for the Users register. This is not
  /// inferred from the current 50-row page or from unscoped organisation APIs.
  Future<UserFilterOptions> filterOptions() async {
    final response = await _client.dio.get('/v1/users/filter-options');
    return UserFilterOptions.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// `GET /v1/users/:id` — one user (+ branch_name).
  Future<ManagedUser> get(String id) async {
    final res = await _client.dio.get('/v1/users/$id');
    return ManagedUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// `GET /v1/users/me` — the caller's OWN record + org hierarchy (any role; no
  /// admin gate). Backs the "My org placement" card on Settings (Day-49 T5).
  Future<ManagedUser> me() async {
    final res = await _client.dio.get('/v1/users/me');
    return ManagedUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// Invite a new user — `POST /auth/signup`. Creates the row unverified and emails
  /// a 24h set-password link (or returns it + a temp password when SMTP is off).
  Future<InviteResult> invite({
    required String name,
    required String email,
    required String mobile,
    required String role,
    String partnerType = 'employee',
    String? empCode,
    String? branchId,
    String? departmentId,
    String? designationId,
    bool isCrmUser = false,
    String? payBasis,
    num? rateAmount,
    String? payrollGroupId,
    String? compensationEffectiveFrom,
    String compensationReason = 'Joining compensation',
    bool? pfApplicable,
    bool? esiApplicable,
  }) async {
    final res = await _client.dio.post(
      '/auth/signup',
      data: {
        'name': name.trim(),
        'email': email.trim(),
        'mobile': mobile.trim(),
        'role': role,
        'partner_type': partnerType,
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (departmentId != null && departmentId.isNotEmpty)
          'department_id': departmentId,
        if (designationId != null && designationId.isNotEmpty)
          'designation_id': designationId,
        'is_crm_user': isCrmUser,
        if (payBasis != null && rateAmount != null) 'pay_basis': payBasis,
        if (payBasis != null && rateAmount != null) 'rate_amount': rateAmount,
        if (payrollGroupId != null && payrollGroupId.isNotEmpty)
          'payroll_group_id': payrollGroupId,
        if (payBasis != null &&
            rateAmount != null &&
            compensationEffectiveFrom != null)
          'compensation_effective_from': compensationEffectiveFrom,
        if (payBasis != null && rateAmount != null)
          'compensation_reason': compensationReason,
        'pf_applicable': ?pfApplicable,
        'esi_applicable': ?esiApplicable,
      },
    );
    return InviteResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `PATCH /v1/users/:id` — diff-based edit (only changed fields are sent). Returns
  /// the updated user, or NULL when nothing actually changed (no PATCH is sent — both
  /// avoids the backend's 400 empty_update AND lets the caller skip a false "saved"
  /// toast).
  Future<ManagedUser?> update(
    String id, {
    required ManagedUser original,
    String? name,
    String? mobile,
    String? role,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? reportingToUserId,
    String? shiftId,
    String? dateOfJoining, // 'YYYY-MM-DD' or null
    bool? isCrmUser,
    bool? receivesLeads,
    bool? isActive,
    // HR / statutory / bank / personal profile (Phase-1 Day-2 columns). Text fields can
    // each be REASSIGNED or UNASSIGNED (null → clear); the two *applicable flags are plain
    // bools (sent only when non-null & changed); monthlySalary is NUMERIC-as-String on the
    // model but the backend wants a number; dob is a 'YYYY-MM-DD' string like dateOfJoining.
    String? pfAccountNo,
    String? uanNo,
    String? esicIpNo,
    String? panNo,
    bool? pfApplicable,
    bool? esiApplicable,
    String? salaryType, // 'monthly' | 'hourly' or null
    String? monthlySalary, // numeric string e.g. '25000' or null
    String? bankAccountNo,
    String? bankIfsc,
    String? bankName,
    String? bankHolderName,
    String? dob, // 'YYYY-MM-DD' or null
    String? gender, // 'male' | 'female' | 'other' or null
    String? address,
    String? emergencyContactName,
    String? emergencyContactPhone,
  }) async {
    String? t(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();
    String? ymd(DateTime? d) => d == null
        ? null
        : '${d.year.toString().padLeft(4, '0')}-'
              '${d.month.toString().padLeft(2, '0')}-'
              '${d.day.toString().padLeft(2, '0')}';
    // monthly_salary is NUMERIC (node-pg → String on the model) but the backend validates
    // z.number() — parse both sides to a num so '5000' vs '5000.00' don't false-diff, and
    // so the PATCH body carries a number (not a string).
    num? n(String? s) =>
        (s == null || s.trim().isEmpty) ? null : num.tryParse(s.trim());
    final body = <String, dynamic>{};
    if (t(name) != null && t(name) != original.name) {
      body['name'] = t(name);
    }
    if (t(mobile) != null && t(mobile) != original.mobile) {
      body['mobile'] = t(mobile);
    }
    if (role != null && role != original.role) body['role'] = role;
    // branch / dept / designation / manager / shift can each be REASSIGNED or UNASSIGNED
    // (null) — send only when the (normalised) value differs from the original.
    final normBranch = t(branchId);
    if (normBranch != original.branchId) body['branch_id'] = normBranch;
    final normDept = t(departmentId);
    if (normDept != original.departmentId) body['department_id'] = normDept;
    final normDesig = t(designationId);
    if (normDesig != original.designationId) {
      body['designation_id'] = normDesig;
    }
    final normMgr = t(reportingToUserId);
    if (normMgr != original.reportingToUserId) {
      body['reporting_to_user_id'] = normMgr;
    }
    final normShift = t(shiftId);
    if (normShift != original.shiftId) body['shift_id'] = normShift;
    final normDoj = t(dateOfJoining);
    if (normDoj != ymd(original.dateOfJoining)) {
      body['date_of_joining'] = normDoj;
    }
    if (receivesLeads != null && receivesLeads != original.receivesLeads) {
      body['receives_leads'] = receivesLeads;
    }
    if (isCrmUser != null && isCrmUser != original.isCrmUser) {
      body['is_crm_user'] = isCrmUser;
    }
    if (isActive != null && isActive != original.isActive) {
      body['is_active'] = isActive;
    }
    // ── HR / statutory / bank / personal (Phase-1 Day-2). Text fields mirror the
    // branch/shift pattern above (REASSIGN or UNASSIGN via t()); only emit when the
    // normalised value differs from the original.
    final normPfAccount = t(pfAccountNo);
    if (normPfAccount != original.pfAccountNo) {
      body['pf_account_no'] = normPfAccount;
    }
    final normUan = t(uanNo);
    if (normUan != original.uanNo) body['uan_no'] = normUan;
    final normEsicIp = t(esicIpNo);
    if (normEsicIp != original.esicIpNo) body['esic_ip_no'] = normEsicIp;
    final normPan = t(panNo);
    if (normPan != original.panNo) body['pan_no'] = normPan;
    // pf_applicable / esi_applicable are plain (non-null) booleans on the backend — send
    // only when the caller supplied one and it changed (mirrors is_crm_user/is_active).
    if (pfApplicable != null && pfApplicable != original.pfApplicable) {
      body['pf_applicable'] = pfApplicable;
    }
    if (esiApplicable != null && esiApplicable != original.esiApplicable) {
      body['esi_applicable'] = esiApplicable;
    }
    final normSalaryType = t(salaryType);
    if (normSalaryType != original.salaryType) {
      body['salary_type'] = normSalaryType;
    }
    // monthly_salary: compare parsed nums; send the num (backend z.number()).
    final normMonthly = n(monthlySalary);
    if (normMonthly != n(original.monthlySalary)) {
      body['monthly_salary'] = normMonthly;
    }
    final normBankAccount = t(bankAccountNo);
    if (normBankAccount != original.bankAccountNo) {
      body['bank_account_no'] = normBankAccount;
    }
    final normBankIfsc = t(bankIfsc);
    if (normBankIfsc != original.bankIfsc) body['bank_ifsc'] = normBankIfsc;
    final normBankName = t(bankName);
    if (normBankName != original.bankName) body['bank_name'] = normBankName;
    final normBankHolder = t(bankHolderName);
    if (normBankHolder != original.bankHolderName) {
      body['bank_holder_name'] = normBankHolder;
    }
    // dob is a 'YYYY-MM-DD' string like date_of_joining — compare against ymd(original.dob).
    final normDob = t(dob);
    if (normDob != ymd(original.dob)) body['dob'] = normDob;
    final normGender = t(gender);
    if (normGender != original.gender) body['gender'] = normGender;
    final normAddress = t(address);
    if (normAddress != original.address) body['address'] = normAddress;
    final normEmgName = t(emergencyContactName);
    if (normEmgName != original.emergencyContactName) {
      body['emergency_contact_name'] = normEmgName;
    }
    final normEmgPhone = t(emergencyContactPhone);
    if (normEmgPhone != original.emergencyContactPhone) {
      body['emergency_contact_phone'] = normEmgPhone;
    }

    if (body.isEmpty) return null; // nothing changed → no PATCH, no false toast
    final res = await _client.dio.patch('/v1/users/$id', data: body);
    return ManagedUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// Dedicated active-state mutation so the caller can retain the server's
  /// non-blocking asset-clearance warning. General profile edits continue to
  /// use [update] and keep their existing return contract.
  Future<UserStatusUpdateResult> setActive(
    ManagedUser original, {
    required bool active,
  }) async {
    if (active == original.isActive) {
      return UserStatusUpdateResult(user: original);
    }
    final response = await _client.dio.patch(
      '/v1/users/${original.id}',
      data: {'is_active': active},
    );
    return UserStatusUpdateResult.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// `POST /v1/users/:id/resend-invite` — re-issue the set-password link for an
  /// unverified user (emails it, or returns it when SMTP is off).
  Future<InviteResult> resendInvite(String id) async {
    final res = await _client.dio.post('/v1/users/$id/resend-invite');
    return InviteResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/users/import` — bulk employee onboarding from raw CSV text. Returns a
  /// summary (imported / skipped) + per-row errors + the set-password links to share
  /// (NO email is sent — the admin distributes them). (Day-49 T3.)
  Future<EmployeeImportResult> importEmployees(String csv) async {
    final res = await _client.dio.post('/v1/users/import', data: {'csv': csv});
    return EmployeeImportResult.fromJson(res.data as Map<String, dynamic>);
  }
}

/// Result of a bulk employee import (`POST /v1/users/import`).
class EmployeeImportResult {
  const EmployeeImportResult({
    required this.imported,
    required this.skipped,
    required this.errors,
    required this.links,
  });
  final int imported;
  final int skipped;
  final List<EmployeeImportError> errors;
  final List<EmployeeImportLink> links;

  factory EmployeeImportResult.fromJson(Map<String, dynamic> j) {
    final rawErrors = (j['errors'] as List?) ?? const [];
    final rawLinks = (j['links'] as List?) ?? const [];
    return EmployeeImportResult(
      imported: (j['imported'] as num?)?.toInt() ?? 0,
      skipped: (j['skipped'] as num?)?.toInt() ?? 0,
      errors: rawErrors
          .whereType<Map>()
          .map(
            (e) => EmployeeImportError(
              row: (e['row'] as num?)?.toInt() ?? 0,
              reason: (e['reason'] ?? '').toString(),
            ),
          )
          .toList(),
      links: rawLinks
          .whereType<Map>()
          .map(
            (e) => EmployeeImportLink(
              name: (e['name'] ?? '').toString(),
              email: (e['email'] ?? '').toString(),
              link: (e['link'] ?? '').toString(),
            ),
          )
          .toList(),
    );
  }
}

class EmployeeImportError {
  const EmployeeImportError({required this.row, required this.reason});
  final int row;
  final String reason;
}

class EmployeeImportLink {
  const EmployeeImportLink({
    required this.name,
    required this.email,
    required this.link,
  });
  final String name;
  final String email;
  final String link;
}
