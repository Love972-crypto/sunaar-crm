import 'api_client.dart';
import '../models/designation.dart';

/// One page of `GET /v1/designations`.
class DesignationPage {
  const DesignationPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<Designation> items;
  final int page;
  final int limit;
  final int total;
}

/// Typed wrapper over the designation endpoints (src/routes/designations.js).
/// Day-29 T2 — list / create / edit (diff) / deactivate.
class DesignationApi {
  DesignationApi(this._client);
  final ApiClient _client;

  Future<DesignationPage> list({
    String? departmentId,
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) => _listRequest(
    departmentId: departmentId,
    search: search,
    active: active,
    page: page,
    limit: limit,
  );

  /// Complete role-scoped option catalogue for registry filters.
  Future<List<Designation>> listAll({
    String? departmentId,
    String? search,
    bool? active,
    int pageSize = 200,
  }) async {
    final limit = pageSize < 1 ? 1 : (pageSize > 200 ? 200 : pageSize);
    final rows = <Designation>[];
    final seen = <String>{};
    for (var page = 1; page <= 1000; page++) {
      final result = await list(
        departmentId: departmentId,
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

  /// Registry list scope used by the Designations table/card filters.
  Future<DesignationPage> listRegistry({
    String? departmentId,
    String? branchId,
    String? search,
    bool? active,
    String? levelBand,
    int page = 1,
    int limit = 200,
  }) => _listRequest(
    departmentId: departmentId,
    branchId: branchId,
    search: search,
    active: active,
    levelBand: levelBand,
    page: page,
    limit: limit,
  );

  Future<DesignationPage> _listRequest({
    String? departmentId,
    String? branchId,
    String? search,
    bool? active,
    String? levelBand,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/designations',
      queryParameters: {
        if (departmentId != null && departmentId.isNotEmpty)
          'department_id': departmentId,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (active != null) 'active': active ? 'true' : 'false',
        if (levelBand != null && levelBand.isNotEmpty) 'level_band': levelBand,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Designation.fromJson(e as Map<String, dynamic>))
        .toList();
    return DesignationPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  Future<Designation> create({
    required String name,
    required String departmentId,
    int? level,
  }) async {
    final res = await _client.dio.post(
      '/v1/designations',
      data: {
        'name': name.trim(),
        'department_id': departmentId,
        'level': level, // null = no level (the column is nullable)
      },
    );
    return Designation.fromJson(
      (res.data as Map<String, dynamic>)['designation'] as Map<String, dynamic>,
    );
  }

  /// Diff-based edit — only changed fields sent. Returns null on a no-op (no PATCH).
  Future<Designation?> update(
    String id, {
    required Designation original,
    String? name,
    String? departmentId,
    int? level,
    bool? isActive,
  }) async {
    final body = <String, dynamic>{};
    final n = (name ?? '').trim();
    if (n.isNotEmpty && n != original.name) body['name'] = n;
    if (departmentId != null &&
        departmentId.isNotEmpty &&
        departmentId != original.departmentId) {
      body['department_id'] = departmentId;
    }
    if (level != original.level) body['level'] = level;
    if (isActive != null && isActive != original.isActive) {
      body['is_active'] = isActive;
    }

    if (body.isEmpty) return null;
    final res = await _client.dio.patch('/v1/designations/$id', data: body);
    return Designation.fromJson(
      (res.data as Map<String, dynamic>)['designation'] as Map<String, dynamic>,
    );
  }

  /// `DELETE /v1/designations/:id` — soft deactivate (409 `designation_has_users`).
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/designations/$id');
  }

  /// `PATCH /v1/designations/:id {is_active:true}` — re-activate a deactivated one.
  Future<void> reactivate(String id) async {
    await _client.dio.patch('/v1/designations/$id', data: {'is_active': true});
  }
}
