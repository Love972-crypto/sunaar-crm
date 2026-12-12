import '../models/compensation_version.dart';
import 'api_client.dart';

class CompensationApi {
  CompensationApi(this._client);
  final ApiClient _client;

  Future<CompensationHistory> list(String userId) async {
    final res = await _client.dio.get('/v1/users/$userId/compensations');
    final data = res.data as Map<String, dynamic>;
    final raw = data['versions'] as List? ?? const [];
    final resolved = data['resolved_payroll_group'];
    return CompensationHistory(
      current: data['current'] is Map<String, dynamic>
          ? CompensationVersion.fromJson(
              data['current'] as Map<String, dynamic>,
            )
          : null,
      versions: raw
          .map(
            (item) =>
                CompensationVersion.fromJson(item as Map<String, dynamic>),
          )
          .toList(),
      resolvedPayrollGroup: resolved is Map<String, dynamic>
          ? ResolvedPayrollGroup.fromJson(resolved)
          : null,
      payrollGroupResolutionSource:
          (data['payroll_group_resolution_source'] ?? 'unresolved').toString(),
    );
  }

  Future<CompensationVersion> create(
    String userId, {
    required String effectiveFrom,
    required String payBasis,
    required num rateAmount,
    required String reason,
    String? payrollGroupId,
  }) async {
    final res = await _client.dio.post(
      '/v1/users/$userId/compensations',
      data: {
        'effective_from': effectiveFrom,
        'pay_basis': payBasis,
        'rate_amount': rateAmount,
        'payroll_group_id': payrollGroupId,
        'reason': reason.trim(),
      },
    );
    return CompensationVersion.fromJson(
      (res.data as Map<String, dynamic>)['compensation']
          as Map<String, dynamic>,
    );
  }
}
