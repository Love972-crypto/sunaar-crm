import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/fnf_api.dart';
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
  test(
    'FnF exact page forwards complete search, date, and status scope',
    () async {
      final requests = <RequestOptions>[];
      final api = FnfApi(
        _client(
          response: const {'data': [], 'page': 2, 'limit': 50, 'total': 0},
          requests: requests,
        ),
      );

      final result = await api.listPaged(
        status: 'finalized',
        search: '  EMP-0042  ',
        lastWorkingFrom: DateTime(2026, 7, 1),
        lastWorkingTo: DateTime(2026, 7, 12),
        page: 2,
        limit: 50,
      );

      expect(requests, hasLength(1));
      expect(requests.single.path, '/v1/fnf');
      expect(requests.single.queryParameters, {
        'status': 'finalized',
        'q': 'EMP-0042',
        'last_working_from': '2026-07-01',
        'last_working_to': '2026-07-12',
        'page': 2,
        'limit': 50,
      });
      expect(result.page, 2);
      expect(result.limit, 50);
      expect(result.total, 0);
    },
  );

  test('FnF exact page fails closed when total is absent', () async {
    final api = FnfApi(_client(response: const {'data': []}));

    await expectLater(
      api.listPaged(page: 1, limit: 50),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'unexpected_fnf_total',
        ),
      ),
    );
  });
}
