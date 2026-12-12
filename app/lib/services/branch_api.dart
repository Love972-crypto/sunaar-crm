import 'api_client.dart';
import '../models/branch.dart';
import '../models/managed_user.dart';

/// One page of `GET /v1/branches` — rows + paging meta `{data, page, limit, total}`.
class BranchPage {
  const BranchPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<Branch> items;
  final int page;
  final int limit;
  final int total;
}

/// `GET /v1/branches/:id` — the branch plus its active employees.
class BranchDetail {
  const BranchDetail({required this.branch, required this.employees});
  final Branch branch;
  final List<ManagedUser> employees;
}

/// Typed wrapper over the branch endpoints (src/routes/branches.js). All I/O flows
/// through [ApiClient], so the bearer-token + 401→refresh interceptor applies.
class BranchApi {
  BranchApi(this._client);
  final ApiClient _client;

  /// `GET /v1/branches?search=&active=&page=&limit=` (admin/super_admin/manager).
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) => _listRequest(search: search, active: active, page: page, limit: limit);

  /// Complete role-scoped option catalogue; registry filters must not stop at
  /// the first 200 rows of the paged endpoint.
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async {
    final limit = pageSize < 1 ? 1 : (pageSize > 200 ? 200 : pageSize);
    final rows = <Branch>[];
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

  /// Registry list scope used by the Branches table/card filters.
  Future<BranchPage> listRegistry({
    String? search,
    // The BRANCH column's header text funnel (contains-match, applied server-side).
    String? name,
    bool? active,
    String? geofence,
    String? branchType,
    int page = 1,
    int limit = 100,
  }) => _listRequest(
    search: search,
    name: name,
    active: active,
    geofence: geofence,
    branchType: branchType,
    page: page,
    limit: limit,
  );

  Future<BranchPage> _listRequest({
    String? search,
    String? name,
    bool? active,
    String? geofence,
    String? branchType,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/branches',
      queryParameters: {
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (active != null) 'active': active ? 'true' : 'false',
        if (geofence != null && geofence.isNotEmpty) 'geofence': geofence,
        if (branchType != null && branchType.isNotEmpty)
          'branch_type': branchType,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Branch.fromJson(e as Map<String, dynamic>))
        .toList();
    return BranchPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// `GET /v1/branches/:id` — branch + active employees.
  Future<BranchDetail> get(String id) async {
    final res = await _client.dio.get('/v1/branches/$id');
    final data = res.data as Map<String, dynamic>;
    return BranchDetail(
      branch: Branch.fromJson(data['branch'] as Map<String, dynamic>),
      employees: ((data['employees'] as List?) ?? const [])
          .map((e) => ManagedUser.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// `POST /v1/branches` — create. lat/lng are sent ONLY as a pair (the backend
  /// rejects a half-set point); omitted when no location is chosen.
  Future<Branch> create({
    required String name,
    String? code,
    String? address,
    String? city,
    String? state,
    String? pincode,
    String? managerUserId,
    double? latitude,
    double? longitude,
    int? geofenceRadiusM,
    String? timezone,
  }) async {
    String? t(String? v) => (v == null || v.trim().isEmpty) ? null : v.trim();
    final body = <String, dynamic>{
      'name': name.trim(),
      if (t(code) != null) 'code': t(code),
      if (t(address) != null) 'address': t(address),
      if (t(city) != null) 'city': t(city),
      if (t(state) != null) 'state': t(state),
      if (t(pincode) != null) 'pincode': t(pincode),
      if (managerUserId != null && managerUserId.isNotEmpty)
        'manager_user_id': managerUserId,
      'geofence_radius_m': ?geofenceRadiusM,
      if (t(timezone) != null) 'timezone': t(timezone),
      if (latitude != null && longitude != null) ...{
        'latitude': latitude,
        'longitude': longitude,
      },
    };
    final res = await _client.dio.post('/v1/branches', data: body);
    final data = res.data as Map<String, dynamic>;
    return Branch.fromJson(data['branch'] as Map<String, dynamic>);
  }

  /// `PATCH /v1/branches/:id` — sends ONLY changed fields vs [original]. lat/lng
  /// change as a PAIR (backend pairing rule). Returns [original] unchanged (no
  /// round-trip) when nothing differs.
  Future<Branch> update(
    String id, {
    required Branch original,
    required String name,
    String? code,
    String? address,
    String? city,
    String? state,
    String? pincode,
    String? managerUserId,
    double? latitude,
    double? longitude,
    required int geofenceRadiusM,
    required String timezone,
    bool? isActive,
  }) async {
    String? orNull(String? v) =>
        (v == null || v.trim().isEmpty) ? null : v.trim();

    final body = <String, dynamic>{};
    if (name.trim() != original.name.trim()) body['name'] = name.trim();
    if (orNull(code) != orNull(original.code)) body['code'] = orNull(code);
    if (orNull(address) != orNull(original.address)) {
      body['address'] = orNull(address);
    }
    if (orNull(city) != orNull(original.city)) body['city'] = orNull(city);
    if (orNull(state) != orNull(original.state)) body['state'] = orNull(state);
    if (orNull(pincode) != orNull(original.pincode)) {
      body['pincode'] = orNull(pincode);
    }
    if (orNull(managerUserId) != orNull(original.managerUserId)) {
      body['manager_user_id'] = orNull(managerUserId);
    }
    if (geofenceRadiusM != original.geofenceRadiusM) {
      body['geofence_radius_m'] = geofenceRadiusM;
    }
    if (timezone.trim() != original.timezone.trim()) {
      body['timezone'] = timezone.trim();
    }
    if (isActive != null && isActive != original.isActive) {
      body['is_active'] = isActive;
    }
    // Location moves as a pair: if either changed, send BOTH (or both null to clear).
    if (latitude != original.latitude || longitude != original.longitude) {
      body['latitude'] = latitude;
      body['longitude'] = longitude;
    }

    if (body.isEmpty) return original;
    final res = await _client.dio.patch('/v1/branches/$id', data: body);
    final data = res.data as Map<String, dynamic>;
    return Branch.fromJson(data['branch'] as Map<String, dynamic>);
  }

  /// `DELETE /v1/branches/:id` — soft deactivate. Throws a DioException with a 409
  /// `branch_has_users` body if active users are still assigned (caller surfaces it).
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/branches/$id');
  }

  /// `PATCH /v1/branches/:id {is_active:true}` — re-activate a deactivated branch.
  Future<Branch> reactivate(String id) async {
    final res = await _client.dio.patch(
      '/v1/branches/$id',
      data: {'is_active': true},
    );
    final data = res.data as Map<String, dynamic>;
    return Branch.fromJson(data['branch'] as Map<String, dynamic>);
  }
}
