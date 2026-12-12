import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'Payroll Groups API forwards full registry filters and exact paging',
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
                  'data': <Map<String, dynamic>>[],
                  'page': 3,
                  'limit': 50,
                  'total': 0,
                },
              ),
            );
          },
        ),
      );

      final result = await PayrollGroupApi(client).listRegistry(
        search: '  Factory staff  ',
        dailyWageBasis: 'working_days',
        epfEnabled: true,
        esiEnabled: false,
        isActive: false,
        page: 3,
        limit: 50,
      );

      expect(captured?.path, '/v1/payroll-groups');
      expect(captured?.queryParameters, {
        'search': 'Factory staff',
        'daily_wage_basis': 'working_days',
        'epf_enabled': 'true',
        'esi_enabled': 'false',
        'is_active': 'false',
        'page': 3,
        'limit': 50,
      });
      expect(result.page, 3);
      expect(result.limit, 50);
      expect(result.total, 0);
    },
  );
}
