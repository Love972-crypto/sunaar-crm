/// Models for the per-employee Attendance Permissions matrix (HRMS Phase 4 ·
/// Day 1 · §5.7) — the typed shape of `GET /v1/attendance/permissions`
/// (`backend/src/routes/attendancePermissions.js`).
///
/// Parsing is deliberately TOLERANT: node-pg can serialise a PG `bool` as a real
/// `bool` OR (in some adapters) the strings `'t'`/`'f'`/`'true'`/`'false'`. A bare
/// `as bool` would throw and crash the whole matrix parse (the "Could not load"
/// class of bug), so each flag goes through [_bool].
library;

/// The global baseline flags (the `defaults` block) — the values an employee with
/// NO override row reads. Reproduces today's behaviour: mobile on, geofencing on,
/// auto-punch-out off, biometric not-registered, method 'mobile'.
class AttendanceDefaults {
  const AttendanceDefaults({
    this.mobileAttendance = true,
    this.geofencing = true,
    this.autoPunchOut = false,
    this.biometricRegistered = false,
    this.attendanceMethod = 'mobile',
  });

  final bool mobileAttendance;
  final bool geofencing;
  final bool autoPunchOut;
  final bool biometricRegistered;
  final String attendanceMethod;

  factory AttendanceDefaults.fromJson(Map<String, dynamic> j) =>
      AttendanceDefaults(
        mobileAttendance: _bool(j['mobile_attendance'], true),
        geofencing: _bool(j['geofencing'], true),
        autoPunchOut: _bool(j['auto_punch_out'], false),
        biometricRegistered: _bool(j['biometric_registered'], false),
        attendanceMethod: (j['attendance_method'] ?? 'mobile').toString(),
      );
}

/// One matrix row: an in-scope employee + their EFFECTIVE punch flags (override
/// row OR baseline). [hasOverride] is true once a settings row exists for them.
class AttendancePermissionRow {
  const AttendancePermissionRow({
    required this.userId,
    this.name = '',
    this.empCode = '',
    this.branchId,
    this.branchName = '',
    this.mobileAttendance = true,
    this.geofencing = true,
    this.autoPunchOut = false,
    this.biometricRegistered = false,
    this.attendanceMethod = 'mobile',
    this.hasOverride = false,
  });

  final String userId;
  final String name;
  final String empCode;
  final String? branchId;
  final String branchName;
  final bool mobileAttendance;
  final bool geofencing;
  final bool autoPunchOut;
  final bool biometricRegistered;
  final String attendanceMethod;
  final bool hasOverride;

  factory AttendancePermissionRow.fromJson(Map<String, dynamic> j) =>
      AttendancePermissionRow(
        userId: (j['user_id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        empCode: (j['emp_code'] ?? '').toString(),
        branchId: (j['branch_id'] as String?),
        branchName: (j['branch_name'] ?? '').toString(),
        mobileAttendance: _bool(j['mobile_attendance'], true),
        geofencing: _bool(j['geofencing'], true),
        autoPunchOut: _bool(j['auto_punch_out'], false),
        biometricRegistered: _bool(j['biometric_registered'], false),
        attendanceMethod: (j['attendance_method'] ?? 'mobile').toString(),
        hasOverride: _bool(j['has_override'], false),
      );

  /// A copy with the PATCH reply's persisted flags folded in. The PATCH endpoint
  /// returns only the settings columns (no name/branch), so the page merges them
  /// onto the existing row and marks it overridden.
  AttendancePermissionRow merge(AttendancePermissionRow settings) =>
      AttendancePermissionRow(
        userId: userId,
        name: name,
        empCode: empCode,
        branchId: branchId,
        branchName: branchName,
        mobileAttendance: settings.mobileAttendance,
        geofencing: settings.geofencing,
        autoPunchOut: settings.autoPunchOut,
        biometricRegistered: settings.biometricRegistered,
        attendanceMethod: settings.attendanceMethod,
        hasOverride: true,
      );
}

/// The full `GET /v1/attendance/permissions` reply: the matrix [rows] + the
/// global [defaults] shown as the separated top section.
class AttendancePermissionMatrix {
  const AttendancePermissionMatrix({
    required this.rows,
    required this.defaults,
  });

  final List<AttendancePermissionRow> rows;
  final AttendanceDefaults defaults;

  factory AttendancePermissionMatrix.fromJson(Map<String, dynamic> j) =>
      AttendancePermissionMatrix(
        rows: ((j['data'] as List?) ?? const [])
            .map(
              (e) =>
                  AttendancePermissionRow.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
        defaults: AttendanceDefaults.fromJson(
          (j['defaults'] as Map<String, dynamic>?) ?? const {},
        ),
      );
}

/// One item in a [PermissionBulkResult] save: a user + the changed flags. Only
/// the non-null fields are emitted (mirrors the changed-fields-only PATCH body).
class PermissionPatchItem {
  const PermissionPatchItem({
    required this.userId,
    this.mobileAttendance,
    this.geofencing,
    this.autoPunchOut,
    this.biometricRegistered,
    this.attendanceMethod,
  });

  final String userId;
  final bool? mobileAttendance;
  final bool? geofencing;
  final bool? autoPunchOut;
  final bool? biometricRegistered;
  final String? attendanceMethod;

  Map<String, dynamic> toJson() => {
    'user_id': userId,
    if (mobileAttendance != null) 'mobile_attendance': mobileAttendance,
    if (geofencing != null) 'geofencing': geofencing,
    if (autoPunchOut != null) 'auto_punch_out': autoPunchOut,
    if (biometricRegistered != null)
      'biometric_registered': biometricRegistered,
    if (attendanceMethod != null && attendanceMethod!.isNotEmpty)
      'attendance_method': attendanceMethod,
  };
}

/// Per-id outcome of a bulk row (the 207 partial-result contract). `ok` ids
/// committed; a failed id carries an [error] code (out_of_scope / user_not_found /
/// empty_patch / write_failed) so the page can flag exactly which rows were rejected.
class PermissionPatchResult {
  const PermissionPatchResult({
    this.index = -1,
    this.userId = '',
    this.ok = false,
    this.error,
  });

  final int index;
  final String userId;
  final bool ok;
  final String? error;

  factory PermissionPatchResult.fromJson(Map<String, dynamic> j) =>
      PermissionPatchResult(
        index: (j['index'] as num?)?.toInt() ?? -1,
        userId: (j['user_id'] ?? '').toString(),
        ok: j['ok'] == true,
        error: j['error']?.toString(),
      );
}

/// The bulk reply: how many rows [applied] / [failed] + the per-id [results].
/// Defensive parse — a missing field is a visible zero/empty, never a throw.
class PermissionBulkResult {
  const PermissionBulkResult({
    this.applied = 0,
    this.failed = 0,
    this.results = const [],
  });

  final int applied;
  final int failed;
  final List<PermissionPatchResult> results;

  bool get allOk => failed == 0;

  factory PermissionBulkResult.fromJson(Map<String, dynamic> j) =>
      PermissionBulkResult(
        applied: (j['applied'] as num?)?.toInt() ?? 0,
        failed: (j['failed'] as num?)?.toInt() ?? 0,
        results: ((j['results'] as List?) ?? const [])
            .map(
              (e) => PermissionPatchResult.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      );
}

/// Tolerant PG-bool parse: real bool, or `'t'/'true'/'1'` strings, else [fallback].
bool _bool(Object? o, bool fallback) {
  if (o is bool) return o;
  if (o is num) return o != 0;
  if (o is String) {
    final s = o.trim().toLowerCase();
    if (s == 't' || s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'f' || s == 'false' || s == '0' || s == 'no') return false;
  }
  return fallback;
}
