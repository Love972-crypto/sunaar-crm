import 'api_client.dart';
import '../models/dashboard_data.dart';
import '../models/hr_overview.dart';

/// Typed wrapper over `GET /v1/dashboard` (Day-24). One round-trip → all the
/// home-screen numbers (RLS-scoped server-side).
class DashboardApi {
  DashboardApi(this._client);

  final ApiClient _client;

  Future<DashboardData> load() async {
    final res = await _client.dio.get('/v1/dashboard');
    return DashboardData.fromJson(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/dashboard/hr` (§5.1 · Day 4) — the HR overview: headcount +
  /// today's present/absent/on-leave/not-yet + a per-branch breakdown. A SIBLING
  /// of [load] (the CRM payload above is untouched). Role-scoped server-side:
  /// super_admin/admin → all branches, manager → own branch only.
  Future<HrOverview> hrOverview() async {
    final res = await _client.dio.get('/v1/dashboard/hr');
    return HrOverview.fromJson(res.data as Map<String, dynamic>);
  }
}
