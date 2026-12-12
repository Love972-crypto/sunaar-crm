import 'api_client.dart';
import '../models/department.dart';

/// One page of `GET /v1/departments`.
class DepartmentPage {
  const DepartmentPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<Department> items;
  final int page;
  final int limit;
  final int total;
}

/// Typed wrapper over the department endpoints (src/routes/departments.js).
/// Day-29 T1 — list / create / edit (diff) / deactivate.
class DepartmentApi {
  DepartmentApi(this._client);
  final ApiClient _client;

  Future<DepartmentPage> list({
    String? branchId,
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) => _listRequest(
    branchId: branchId,
    search: search,
    active: active,
    page: page,
    limit: limit,
  );

  /// Complete role-scoped option catalogue for registry filters.
  Future<List<Department>> listAll({
    String? branchId,
    String? search,
    bool? active,
    int pageSize = 200,
  }) async {
    final limit = pageSize < 1 ? 1 : (pageSize > 200 ? 200 : pageSize);
    final rows = <Department>[];
    final seen = <String>{};
    for (var page = 1; page <= 1000; page++) {
      final result = await list(
        branchId: branchId,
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

  /// Registry list scope used by the Departments table/card filters.
  Future<DepartmentPage> listRegistry({
    String? branchId,
    String? search,
    bool? active,
    String? headState,
    int page = 1,
    int limit = 200,
  }) => _listRequest(
    branchId: branchId,
    search: search,
    active: active,
    headState: headState,
    page: page,
    limit: limit,
  );

  Future<DepartmentPage> _listRequest({
    String? branchId,
    String? search,
    bool? active,
    String? headState,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/departments',
      queryParameters: {
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (active != null) 'active': active ? 'true' : 'false',
        if (headState != null && headState.isNotEmpty) 'head_state': headState,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Department.fromJson(e as Map<String, dynamic>))
        .toList();
    return DepartmentPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  Future<Department> create({
    required String name,
    required String branchId,
    String? headUserId,
  }) async {
    final res = await _client.dio.post(
      '/v1/departments',
      data: {
        'name': name.trim(),
        'branch_id': branchId,
        if (headUserId != null && headUserId.isNotEmpty)
          'head_user_id': headUserId,
      },
    );
    return Department.fromJson(
      (res.data as Map<String, dynamic>)['department'] as Map<String, dynamic>,
    );
  }

  /// Diff-based edit — only changed fields are sent. Returns null when nothing
  /// changed (no PATCH, so the caller skips a false "saved" toast).
  Future<Department?> update(
    String id, {
    required Department original,
    String? name,
    String? branchId,
    String? headUserId,
    bool? isActive,
  }) async {
    final body = <String, dynamic>{};
    final n = (name ?? '').trim();
    if (n.isNotEmpty && n != original.name) body['name'] = n;
    if (branchId != null &&
        branchId.isNotEmpty &&
        branchId != original.branchId) {
      body['branch_id'] = branchId;
    }
    final normHead = (headUserId != null && headUserId.isNotEmpty)
        ? headUserId
        : null;
    if (normHead != original.headUserId) body['head_user_id'] = normHead;
    if (isActive != null && isActive != original.isActive) {
      body['is_active'] = isActive;
    }

    if (body.isEmpty) return null;
    final res = await _client.dio.patch('/v1/departments/$id', data: body);
    return Department.fromJson(
      (res.data as Map<String, dynamic>)['department'] as Map<String, dynamic>,
    );
  }

  /// `DELETE /v1/departments/:id` — soft deactivate (409 `department_has_users` if
  /// active employees are still assigned).
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/departments/$id');
  }

  /// `PATCH /v1/departments/:id {is_active:true}` — re-activate a deactivated one.
  Future<void> reactivate(String id) async {
    await _client.dio.patch('/v1/departments/$id', data: {'is_active': true});
  }
}
