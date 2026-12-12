import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'My Leave forwards the exact header-filter scope before paging',
    () async {
      final client = ApiClient(AppState());
      RequestOptions? captured;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            captured = options;
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'requests': [],
                  'total': 0,
                  'page': 2,
                  'limit': 50,
                },
              ),
            );
          },
        ),
      );

      final result = await LeaveApi(client).myRequestsPage(
        page: 2,
        limit: 50,
        status: 'cancelled',
        from: '2026-07-01',
        to: '2026-07-12',
        leaveTypeId: '11111111-1111-1111-1111-111111111111',
        isHalfDay: false,
      );

      expect(captured?.path, '/v1/leave/requests');
      expect(captured?.queryParameters, {
        'page': 2,
        'limit': 50,
        'status': 'cancelled',
        'from': '2026-07-01',
        'to': '2026-07-12',
        'leave_type_id': '11111111-1111-1111-1111-111111111111',
        'is_half_day': 'false',
      });
      expect(result.total, 0);
    },
  );

  test(
    'My Leave loads complete leave-type options outside the row page',
    () async {
      final client = ApiClient(AppState());
      RequestOptions? captured;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            captured = options;
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'leave_types': [
                    {
                      'id': '22222222-2222-2222-2222-222222222222',
                      'name': 'Casual Leave',
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final options = await LeaveApi(
        client,
      ).requestFilterOptions(from: '2026-04-01');

      expect(captured?.path, '/v1/leave/requests/filter-options');
      expect(captured?.queryParameters, {'from': '2026-04-01'});
      expect(options, {'22222222-2222-2222-2222-222222222222': 'Casual Leave'});
    },
  );
}
