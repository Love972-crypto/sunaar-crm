import '../models/attendance_permission.dart';
import 'api_client.dart';

/// Per-employee Attendance Permissions API (HRMS Phase 4 · Day 1 · §5.7).
///
/// Wraps `backend/src/routes/attendancePermissions.js` — the admin matrix of
/// effective punch flags (Mobile Attendance / Geofencing) plus
/// the biometric-registered state and attendance method, per employee. The
/// ABSENCE of an override row is the baseline (today's behaviour): the backend
/// LEFT JOINs users → settings and COALESCEs each flag to the migration default,
/// so a never-touched employee reads the baseline without a row ever existing.
///
///  • [list]  — `GET /v1/attendance/permissions?branch_id=` → a row per in-scope
///    employee (effective flags) + the global `defaults` block. admin = all (or a
///    branch); manager is server-forced to their own branch.
///  • [patch] — `PATCH /v1/attendance/permissions/:userId` — CHANGED FIELDS ONLY
///    (every arg defaults to null = "don't touch"); returns the persisted row.
///  • [bulk]  — `POST /v1/attendance/permissions/bulk` — the 207 partial-result
///    contract (`{applied, failed, results:[{index,user_id,ok,error}]}`), for a
///    future "Save matrix" affordance.
///
/// Plain dio — no Idempotency-Key. Each write is a deterministic upsert (the same
/// body re-applied changes nothing), and the UI busy-gates the in-flight toggle.
class AttendancePermissionsApi {
  AttendancePermissionsApi(this._client);
  final ApiClient _client;

  /// The matrix for [branchId] (admin may omit → all in-scope branches, merged;
  /// a manager is server-forced to own branch regardless). Sends
  /// `branch_id` ONLY when non-null/non-empty.
  Future<AttendancePermissionMatrix> list({String? branchId}) async {
    final res = await _client.dio.get(
      '/v1/attendance/permissions',
      queryParameters: {
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
      },
    );
    return AttendancePermissionMatrix.fromJson(
      res.data as Map<String, dynamic>,
    );
  }

  /// Changed-fields-only upsert for ONE employee. Pass ONLY the flag(s) that
  /// changed; a null arg is omitted from the body (so the server leaves it at its
  /// current value / baseline). At least one non-null arg is required (the backend
  /// 400s an empty patch). Returns the persisted effective row.
  Future<AttendancePermissionRow> patch(
    String userId, {
    bool? mobileAttendance,
    bool? geofencing,
    bool? biometricRegistered,
    String? attendanceMethod,
  }) async {
    final body = <String, dynamic>{
      'mobile_attendance': ?mobileAttendance,
      'geofencing': ?geofencing,
      'biometric_registered': ?biometricRegistered,
      if (attendanceMethod != null && attendanceMethod.isNotEmpty)
        'attendance_method': attendanceMethod,
    };
    final res = await _client.dio.patch(
      '/v1/attendance/permissions/$userId',
      data: body,
    );
    final data = res.data as Map<String, dynamic>;
    return AttendancePermissionRow.fromJson(
      (data['settings'] as Map<String, dynamic>?) ?? const {},
    );
  }

  /// Batch upsert (the 207 partial-result contract). [items] each = a
  /// [PermissionPatchItem] (user_id + the changed fields). Reply is a 200 (all
  /// applied) or 207 (mixed) `{applied, failed, results[]}` — per-id business
  /// failures live in `results`, never as a thrown 5xx.
  Future<PermissionBulkResult> bulk(List<PermissionPatchItem> items) async {
    final res = await _client.dio.post(
      '/v1/attendance/permissions/bulk',
      data: {
        'items': [for (final it in items) it.toJson()],
      },
    );
    return PermissionBulkResult.fromJson(res.data as Map<String, dynamic>);
  }
}
