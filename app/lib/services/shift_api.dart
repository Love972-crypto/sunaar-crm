import 'api_client.dart';
import '../models/shift.dart';

/// One page of `GET /v1/shifts`.
class ShiftPage {
  const ShiftPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<Shift> items;
  final int page;
  final int limit;
  final int total;
}

/// Typed wrapper over the shift endpoints (src/routes/shifts.js). Day-29 T3.
class ShiftApi {
  ShiftApi(this._client);
  final ApiClient _client;

  Future<ShiftPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) => _listRequest(search: search, active: active, page: page, limit: limit);

  /// Complete role-scoped option catalogue for registry filters.
  Future<List<Shift>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async {
    final limit = pageSize < 1 ? 1 : (pageSize > 200 ? 200 : pageSize);
    final rows = <Shift>[];
    final seen = <String>{};
    for (var page = 1; page <= 1000; page++) {
      final result = await list(
        search: search,
        active: active,
        page: page,
        limit: limit,
      );
      final before = rows.length;
      for (final item in result.items) {
        if (seen.add(item.id)) rows.add(item);
      }
      if (result.items.isEmpty ||
          rows.length >= result.total ||
          result.items.length < result.limit ||
          rows.length == before) {
        break;
      }
    }
    return rows;
  }

  /// Registry list scope used by the Shifts table/card filters.
  Future<ShiftPage> listRegistry({
    String? search,
    bool? active,
    bool? overnight,
    String? weeklyOffDay,
    String? staffing,
    int page = 1,
    int limit = 200,
  }) => _listRequest(
    search: search,
    active: active,
    overnight: overnight,
    weeklyOffDay: weeklyOffDay,
    staffing: staffing,
    page: page,
    limit: limit,
  );

  Future<ShiftPage> _listRequest({
    String? search,
    bool? active,
    bool? overnight,
    String? weeklyOffDay,
    String? staffing,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/shifts',
      queryParameters: {
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (active != null) 'active': active ? 'true' : 'false',
        if (overnight != null) 'overnight': overnight ? 'true' : 'false',
        if (weeklyOffDay != null && weeklyOffDay.isNotEmpty)
          'weekly_off_day': weeklyOffDay,
        if (staffing != null && staffing.isNotEmpty) 'staffing': staffing,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Shift.fromJson(e as Map<String, dynamic>))
        .toList();
    return ShiftPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  Future<Shift> create({
    required String name,
    required String startTime,
    required String endTime,
    required int breakMinutes,
    required int lateGraceMin,
    required List<FineSlab> lateFineSlabs,
    required int halfDayAfterLateMin,
    required int absentAfterLateMin,
    required List<int> weeklyOffDays,
  }) async {
    final res = await _client.dio.post(
      '/v1/shifts',
      data: {
        'name': name.trim(),
        'start_time': startTime,
        'end_time': endTime,
        'break_minutes': breakMinutes,
        'late_grace_min': lateGraceMin,
        'late_fine_slabs': lateFineSlabs.map((s) => s.toJson()).toList(),
        'half_day_after_late_min': halfDayAfterLateMin,
        'absent_after_late_min': absentAfterLateMin,
        'weekly_off_days': weeklyOffDays,
      },
    );
    return Shift.fromJson(
      (res.data as Map<String, dynamic>)['shift'] as Map<String, dynamic>,
    );
  }

  /// Edit — sends the full set (the form holds every field). The backend PATCH is a
  /// genuine re-save of those values (not a no-op false-toast, like the settings save).
  Future<Shift> update(
    String id, {
    required String name,
    required String startTime,
    required String endTime,
    required int breakMinutes,
    required int lateGraceMin,
    required List<FineSlab> lateFineSlabs,
    required int halfDayAfterLateMin,
    required int absentAfterLateMin,
    required List<int> weeklyOffDays,
    required bool isActive,
  }) async {
    final res = await _client.dio.patch(
      '/v1/shifts/$id',
      data: {
        'name': name.trim(),
        'start_time': startTime,
        'end_time': endTime,
        'break_minutes': breakMinutes,
        'late_grace_min': lateGraceMin,
        'late_fine_slabs': lateFineSlabs.map((s) => s.toJson()).toList(),
        'half_day_after_late_min': halfDayAfterLateMin,
        'absent_after_late_min': absentAfterLateMin,
        'weekly_off_days': weeklyOffDays,
        'is_active': isActive,
      },
    );
    return Shift.fromJson(
      (res.data as Map<String, dynamic>)['shift'] as Map<String, dynamic>,
    );
  }

  /// `DELETE /v1/shifts/:id` — soft deactivate (409 `shift_has_users`).
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/shifts/$id');
  }

  /// `PATCH /v1/shifts/:id {is_active:true}` — re-activate a deactivated shift.
  Future<void> reactivate(String id) async {
    await _client.dio.patch('/v1/shifts/$id', data: {'is_active': true});
  }
}
