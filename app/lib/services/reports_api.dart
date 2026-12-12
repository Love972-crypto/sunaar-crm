import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/hr_report.dart';
import 'api_client.dart';

/// HRMS Phase-4 Day-6 — typed wrapper over the HR reports surface
/// (`GET /v1/reports/hr/*`, backend `routes/reports.js`). Each report has a JSON read
/// (the on-screen list) + a `/export` CSV read (download ALL matching, never page-limited).
///
/// Every read takes the same window+scope: [from]/[to] ('YYYY-MM-DD'), an optional
/// [branchId] (admin/super_admin pick a branch; a manager is server-forced to their
/// own and the param is ignored), and an optional [employeeId]. The 62-day cap is a clean
/// 400 `range_too_large` the caller renders as an inline hint (NOT an error view); the
/// param contract mirrors [AttendanceApi.register]/[AttendanceApi.exportRegisterCsv].
class ReportsApi {
  ReportsApi(this._client);
  final ApiClient _client;

  Map<String, dynamic> _query({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int? page,
    int? limit,
    Map<String, String?> filters = const {},
  }) => {
    'from': from,
    'to': to,
    if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
    if (employeeId != null && employeeId.isNotEmpty) 'employee_id': employeeId,
    if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
    'page': ?page,
    'limit': ?limit,
    for (final entry in filters.entries)
      if (entry.value != null && entry.value!.isNotEmpty)
        entry.key: entry.value,
  };

  Future<HrReportPage<T>> _page<T>(
    String surface,
    T Function(Map<String, dynamic>) parse, {
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    final res = await _client.dio.get(
      '/v1/reports/hr/$surface',
      queryParameters: _query(
        from: from,
        to: to,
        branchId: branchId,
        employeeId: employeeId,
        search: search,
        page: page,
        limit: limit,
        filters: filters,
      ),
    );
    final data = res.data as Map<String, dynamic>;
    return HrReportPage<T>.fromJson(data, parse);
  }

  Future<Uint8List> _export(
    String surface, {
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/reports/hr/$surface/export',
      queryParameters: _query(
        from: from,
        to: to,
        branchId: branchId,
        employeeId: employeeId,
        search: search,
        filters: filters,
      ),
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  // ── Daily Punch ────────────────────────────────────────────────────────────────
  Future<HrReportPage<DailyPunchRow>> dailyPunch({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) => _page(
    'daily-punch',
    DailyPunchRow.fromJson,
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    page: page,
    limit: limit,
    filters: filters,
  );

  Future<Uint8List> dailyPunchCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) => _export(
    'daily-punch',
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    filters: filters,
  );

  // ── Working Hours (carries a totals footer) ──────────────────────────────────────
  Future<HrReportPage<WorkingHoursRow>> workingHours({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) => _page(
    'working-hours',
    WorkingHoursRow.fromJson,
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    page: page,
    limit: limit,
    filters: filters,
  );

  Future<Uint8List> workingHoursCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) => _export(
    'working-hours',
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    filters: filters,
  );

  // ── Leave Taken ──────────────────────────────────────────────────────────────────
  Future<HrReportPage<LeaveTakenRow>> leaveTaken({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) => _page(
    'leave-taken',
    LeaveTakenRow.fromJson,
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    page: page,
    limit: limit,
    filters: filters,
  );

  Future<Uint8List> leaveTakenCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) => _export(
    'leave-taken',
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    filters: filters,
  );

  /// Complete scoped leave-type catalogue for the header/FAB filter. It is
  /// independent of the visible 50-row page, so later-page types never vanish.
  Future<List<String>> leaveTakenTypes({
    required String from,
    required String to,
    String? branchId,
  }) async {
    final res = await _client.dio.get(
      '/v1/reports/hr/leave-taken/options',
      queryParameters: _query(from: from, to: to, branchId: branchId),
    );
    final data = res.data as Map<String, dynamic>;
    return ((data['leave_types'] as List?) ?? const [])
        .map((value) => value.toString())
        .where((value) => value.isNotEmpty)
        .toList();
  }

  // ── Correction report (C1) — grouped by reason_category, with a totals footer ──────
  Future<HrReportPage<CorrectionReportRow>> corrections({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) => _page(
    'corrections',
    CorrectionReportRow.fromJson,
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    page: page,
    limit: limit,
    filters: filters,
  );

  Future<Uint8List> correctionsCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) => _export(
    'corrections',
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    filters: filters,
  );

  // ── OT-hours report (C2) — cost column GATED until Day-9 OT payout ──────────────────
  Future<HrReportPage<OvertimeRow>> overtime({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) => _page(
    'overtime',
    OvertimeRow.fromJson,
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    page: page,
    limit: limit,
    filters: filters,
  );

  Future<Uint8List> overtimeCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) => _export(
    'overtime',
    from: from,
    to: to,
    branchId: branchId,
    employeeId: employeeId,
    search: search,
    filters: filters,
  );
}
