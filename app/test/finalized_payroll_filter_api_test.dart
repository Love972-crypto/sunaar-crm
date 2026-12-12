import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

ApiClient _client({
  required Map<String, dynamic> response,
  List<RequestOptions>? requests,
}) {
  final client = ApiClient(AppState());
  client.dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests?.add(options);
        handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: response,
          ),
        );
      },
    ),
  );
  return client;
}

void main() {
  test('payroll run exact page forwards the complete registry scope', () async {
    final requests = <RequestOptions>[];
    final api = PayrollRunApi(
      _client(
        response: const {'data': [], 'page': 2, 'limit': 50, 'total': 0},
        requests: requests,
      ),
    );

    final result = await api.listPaged(
      status: 'finalized',
      periodStartFrom: DateTime(2026, 7, 1),
      periodStartTo: DateTime(2026, 7, 12),
      module: 'Monthly Payroll',
      groupScope: 'group_scoped',
      page: 2,
      limit: 50,
    );

    expect(requests, hasLength(1));
    expect(requests.single.path, '/v1/payroll-runs');
    expect(requests.single.queryParameters, {
      'status': 'finalized',
      'period_start_from': '2026-07-01',
      'period_start_to': '2026-07-12',
      'module': 'Monthly Payroll',
      'group_scope': 'group_scoped',
      'page': 2,
      'limit': 50,
    });
    expect(result.page, 2);
    expect(result.limit, 50);
    expect(result.total, 0);
  });

  test(
    'payroll run exact page fails closed for absent or invalid total',
    () async {
      for (final rawTotal in <Object?>[null, -1, 1.5, double.infinity, '2']) {
        final api = PayrollRunApi(
          _client(response: {'data': const [], 'total': ?rawTotal}),
        );

        await expectLater(
          api.listPaged(page: 1, limit: 50),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'unexpected_payroll_run_total',
            ),
          ),
          reason: 'raw total: $rawTotal',
        );
      }
    },
  );
}
