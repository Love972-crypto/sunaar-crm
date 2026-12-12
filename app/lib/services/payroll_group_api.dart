import 'api_client.dart';
import '../models/payroll_group.dart';

/// One page of `GET /v1/payroll-groups` — rows + paging meta `{data, page, limit, total}`
/// (matches the salary/branch list-page shape; payrollGroups.js returns COUNT(*) OVER() → total).
class PayrollGroupPage {
  const PayrollGroupPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<PayrollGroup> items;
  final int page;
  final int limit;
  final int total;
}

/// Typed wrapper over the payroll-group endpoints (src/routes/payrollGroups.js, HRMS Phase 3 · Day 2).
/// A payroll_group is a per-tenant COMPENSATION TEMPLATE (gross-wage heads + statutory toggles +
/// rules) that branches/employees are assigned to. Mirrors [BranchApi] dio idioms: all
/// I/O flows through [ApiClient], so the bearer-token + 401→refresh + 429 interceptor applies, and
/// the caller surfaces DioException bodies (e.g. 409 `duplicate_name`/`group_in_use`, 503
/// `not_migrated` before Day-1's hand-run migration).
///
/// READS = manager-tier, WRITES = admin-tier (enforced server-side; the page also guards the UI).
class PayrollGroupApi {
  PayrollGroupApi(this._client);
  final ApiClient _client;

  /// `GET /v1/payroll-groups?is_active=&page=&limit=` — group templates, each with `employee_count`
  /// (default: active first, then by name). Returns the full page (rows + paging) so the list page
  /// can drive footer pagination.
  Future<PayrollGroupPage> list({
    bool? isActive,
    int page = 1,
    int limit = 100,
  }) => _listRequest(isActive: isActive, page: page, limit: limit);

  /// Exact server-paged registry scope. Search belongs to the group-name field;
  /// the remaining predicates mirror the only meaningful filtered table columns.
  Future<PayrollGroupPage> listRegistry({
    String? search,
    String? dailyWageBasis,
    bool? epfEnabled,
    bool? esiEnabled,
    bool? isActive,
    int page = 1,
    int limit = 50,
  }) {
    // Keep simple list fakes/consumers compatible while routing every real
    // registry constraint through the same typed request below.
    if ((search == null || search.trim().isEmpty) &&
        dailyWageBasis == null &&
        epfEnabled == null &&
        esiEnabled == null) {
      return list(isActive: isActive, page: page, limit: limit);
    }
    return _listRequest(
      search: search,
      dailyWageBasis: dailyWageBasis,
      epfEnabled: epfEnabled,
      esiEnabled: esiEnabled,
      isActive: isActive,
      page: page,
      limit: limit,
    );
  }

  Future<PayrollGroupPage> _listRequest({
    String? search,
    String? dailyWageBasis,
    bool? epfEnabled,
    bool? esiEnabled,
    bool? isActive,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/payroll-groups',
      queryParameters: {
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (dailyWageBasis != null && dailyWageBasis.isNotEmpty)
          'daily_wage_basis': dailyWageBasis,
        if (epfEnabled != null) 'epf_enabled': epfEnabled ? 'true' : 'false',
        if (esiEnabled != null) 'esi_enabled': esiEnabled ? 'true' : 'false',
        if (isActive != null) 'is_active': isActive ? 'true' : 'false',
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => PayrollGroup.fromJson(e as Map<String, dynamic>))
        .toList();
    return PayrollGroupPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// `GET /v1/payroll-groups/:id` — one group (+ `employee_count`).
  Future<PayrollGroup> get(String id) async {
    final res = await _client.dio.get('/v1/payroll-groups/$id');
    return PayrollGroup.fromJson(
      (res.data as Map<String, dynamic>)['group'] as Map<String, dynamic>,
    );
  }

  /// `POST /v1/payroll-groups` — create a template. [config] is the whole `config` JSONB document
  /// (gross_wages_heads + other_deduction_heads + statutory + rules) — build it with
  /// [PayrollGroupConfig.toJson]. 409 `duplicate_name` if `(tenant, name)` collides.
  Future<PayrollGroup> create({
    required String name,
    required Map<String, dynamic> config,
    bool? isActive,
  }) async {
    final res = await _client.dio.post(
      '/v1/payroll-groups',
      data: {'name': name.trim(), 'config': config, 'is_active': ?isActive},
    );
    return PayrollGroup.fromJson(
      (res.data as Map<String, dynamic>)['group'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/payroll-groups/:id` — partial update. Sends ONLY the supplied fields (an empty body
  /// is rejected `empty_patch` by the backend, so a caller with no changes should skip the call). A
  /// supplied [config] REPLACES the stored one wholesale (single JSONB document, no per-key merge —
  /// post the whole template). 409 `duplicate_name` on a name collision.
  Future<PayrollGroup> update(
    String id, {
    String? name,
    Map<String, dynamic>? config,
    bool? isActive,
  }) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name.trim();
    if (config != null) body['config'] = config;
    if (isActive != null) body['is_active'] = isActive;
    final res = await _client.dio.patch('/v1/payroll-groups/$id', data: body);
    return PayrollGroup.fromJson(
      (res.data as Map<String, dynamic>)['group'] as Map<String, dynamic>,
    );
  }

  /// `DELETE /v1/payroll-groups/:id` — soft DEACTIVATE (reversible, `is_active=false`). Throws a
  /// DioException with a 409 `group_in_use` body when ANY branch or employee still references the
  /// group (caller surfaces it); already-inactive → idempotent `{ok:true,id}`.
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/payroll-groups/$id');
  }

  /// `PATCH /v1/payroll-groups/:id {is_active:true}` — re-activate a deactivated group (mirrors
  /// [BranchApi.reactivate]). Convenience over [update].
  Future<PayrollGroup> reactivate(String id) async {
    final res = await _client.dio.patch(
      '/v1/payroll-groups/$id',
      data: {'is_active': true},
    );
    return PayrollGroup.fromJson(
      (res.data as Map<String, dynamic>)['group'] as Map<String, dynamic>,
    );
  }

  // ── Bulk assignment ──────────────────────────────────────────────────────────────────────────
  // Assignment writes the FK columns Day-1 adds (`branches.payroll_group_id` per-branch default,
  // `users.payroll_group_id` per-employee override). Per Risk L-NAV-1 this is an IN-PAGE action on
  // the Payroll Groups page (a side-sheet), not a separate nav route. The endpoints are sub-actions
  // on the group resource (mirroring salaryStructures' `:id/activate`); the backend handler is wired
  // in the Day-2/Day-11 backend half — this service defines the contract the page consumes.

  /// `POST /v1/payroll-groups/:id/assign-branch` — set a branch's default payroll group to this
  /// group (writes `branches.payroll_group_id`). The current endpoint requires a branch id.
  Future<void> assignBranch(String id, {required String? branchId}) async {
    await _client.dio.post(
      '/v1/payroll-groups/$id/assign-branch',
      data: {'branch_id': branchId},
    );
  }

  /// `POST /v1/payroll-groups/:id/assign-employees` — bulk-assign the given employees' override to
  /// this group (writes `users.payroll_group_id = id` for each). Returns the count assigned (the
  /// backend validates the whole batch atomically and accepts at most 500 employees).
  Future<int> assignEmployees(
    String id, {
    required List<String> userIds,
  }) async {
    final res = await _client.dio.post(
      '/v1/payroll-groups/$id/assign-employees',
      data: {'user_ids': userIds},
    );
    final data = res.data;
    if (data is Map && data['assigned'] is num) {
      return (data['assigned'] as num).toInt();
    }
    return userIds.length;
  }

  /// `POST /v1/payroll-groups/:id/unassign-employees` — bulk-remove the given employees' override
  /// from this group (writes `users.payroll_group_id = NULL` for each direct member of this group).
  /// Returns the count actually removed (ids that are not direct members are ignored).
  Future<int> unassignEmployees(
    String id, {
    required List<String> userIds,
  }) async {
    final res = await _client.dio.post(
      '/v1/payroll-groups/$id/unassign-employees',
      data: {'user_ids': userIds},
    );
    final data = res.data;
    if (data is Map && data['removed'] is num) {
      return (data['removed'] as num).toInt();
    }
    return userIds.length;
  }
}
