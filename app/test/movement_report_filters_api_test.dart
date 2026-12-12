import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'trip report page and export forward the same two status predicates',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.path.endsWith('/export')) {
              handler.resolve(
                Response<List<int>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: const [49, 10],
                ),
              );
              return;
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {'rows': [], 'total': 0},
              ),
            );
          },
        ),
      );
      final api = MovementApi(client);

      final page = await api.reports(
        page: 2,
        limit: 50,
        requestStatus: 'approved',
        tripStatus: 'completed',
        branchId: '11111111-1111-4111-8111-111111111111',
        from: '2026-07-01',
        to: '2026-07-12',
        search: '  client visit  ',
      );
      final csv = await api.exportReportsCsv(
        requestStatus: 'approved',
        tripStatus: 'completed',
        branchId: '11111111-1111-4111-8111-111111111111',
        from: '2026-07-01',
        to: '2026-07-12',
        search: '  client visit  ',
      );

      expect(requests, hasLength(2));
      expect(requests[0].path, '/v1/movement/reports');
      expect(requests[0].queryParameters, {
        'page': 2,
        'limit': 50,
        'request_status': 'approved',
        'trip_status': 'completed',
        'branch_id': '11111111-1111-4111-8111-111111111111',
        'from': '2026-07-01',
        'to': '2026-07-12',
        'search': 'client visit',
      });
      expect(requests[1].path, '/v1/movement/reports/export');
      expect(requests[1].queryParameters, {
        'request_status': 'approved',
        'trip_status': 'completed',
        'branch_id': '11111111-1111-4111-8111-111111111111',
        'from': '2026-07-01',
        'to': '2026-07-12',
        'search': 'client visit',
      });
      expect(requests[0].queryParameters, isNot(contains('status')));
      expect(requests[1].queryParameters, isNot(contains('status')));
      expect(page.total, 0);
      expect(csv, const [49, 10]);
    },
  );
}
