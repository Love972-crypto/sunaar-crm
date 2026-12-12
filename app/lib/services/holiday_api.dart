import 'api_client.dart';

/// A holiday row from `GET /v1/holidays` (src/routes/holidays.js).
///
/// [branchId] is `null` for a COMPANY-WIDE holiday (visible to every branch); a non-null
/// value scopes it to that one branch. [date] is a plain `YYYY-MM-DD` string (the backend
/// `to_char`s it, so node-pg's Date object never leaks into JSON). [type] ∈ gazetted /
/// restricted / optional — recorded for reference only in V1 (quota rules arrive with payroll).
class Holiday {
  const Holiday({
    required this.id,
    required this.branchId,
    required this.date,
    required this.name,
    required this.type,
    required this.isPaid,
  });

  final String id;
  final String? branchId;
  final String date; // YYYY-MM-DD
  final String name;
  final String type; // gazetted | restricted | optional
  final bool isPaid;

  /// `branch_id IS NULL` → a company-wide holiday.
  bool get isCompanyWide => branchId == null;

  factory Holiday.fromJson(Map<String, dynamic> j) {
    return Holiday(
      id: j['id'].toString(),
      branchId: j['branch_id'] as String?,
      date: (j['date'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      type: (j['type'] ?? 'gazetted').toString(),
      // Defensive: node-pg serialises a boolean as a real bool, but tolerate a string too.
      isPaid: j['is_paid'] == true || j['is_paid'] == 'true',
    );
  }
}

/// Typed wrapper over the holiday endpoints (src/routes/holidays.js). All I/O flows through
/// [ApiClient], so the bearer-token + 401→refresh interceptor applies. Standalone — it never
/// imports another api file (mirrors [BranchApi]).
class HolidayApi {
  HolidayApi(this._client);
  final ApiClient _client;

  /// `GET /v1/holidays?branch_id=&year=` (admin/super_admin/manager). A manager
  /// is FORCE-scoped to their own branch server-side (a client [branchId] is ignored for them).
  /// When a branch is in scope the server ORs in company-wide rows, so Diwali stays visible.
  Future<List<Holiday>> list({String? branchId, int? year}) async {
    final res = await _client.dio.get(
      '/v1/holidays',
      queryParameters: {
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (year != null) 'year': year.toString(),
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['holidays'] as List?) ?? const [];
    return raw
        .map((e) => Holiday.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/holidays` — create (admin/super_admin). [branchId] `null` → company-wide; we
  /// send `branch_id: null` explicitly so the backend folds it into the company-wide slot.
  /// Throws a DioException with a 409 `holiday_already_exists` body if a holiday already exists
  /// for that (date, scope) — the caller surfaces it inline.
  Future<Holiday> create({
    required String date,
    required String name,
    String type = 'gazetted',
    bool isPaid = true,
    String? branchId,
  }) async {
    final res = await _client.dio.post(
      '/v1/holidays',
      data: {
        'date': date,
        'name': name.trim(),
        'type': type,
        'is_paid': isPaid,
        'branch_id': branchId, // null = company-wide (sent explicitly)
      },
    );
    final data = res.data as Map<String, dynamic>;
    return Holiday.fromJson(data['holiday'] as Map<String, dynamic>);
  }

  /// `PATCH /v1/holidays/:id` — name / type / is_paid only. `date` and `branch_id` are
  /// IMMUTABLE (a date change is a delete + recreate); only the changed fields are sent.
  Future<Holiday> update(
    String id, {
    String? name,
    String? type,
    bool? isPaid,
  }) async {
    final body = <String, dynamic>{
      if (name != null) 'name': name.trim(),
      'type': ?type,
      'is_paid': ?isPaid,
    };
    final res = await _client.dio.patch('/v1/holidays/$id', data: body);
    final data = res.data as Map<String, dynamic>;
    return Holiday.fromJson(data['holiday'] as Map<String, dynamic>);
  }

  /// `DELETE /v1/holidays/:id` — a pure config delete (no attendance-row cleanup server-side).
  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/holidays/$id');
  }
}
