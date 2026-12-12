import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/reports_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'HR report APIs forward exact search/filter/page and export scopes',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.path.endsWith('/export')) {
              return handler.resolve(
                Response<List<int>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: const [1, 2, 3],
                ),
              );
            }
            if (options.path.endsWith('/leave-taken/options')) {
              return handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: const {
                    'leave_types': ['Casual Leave', 'Sick Leave'],
                  },
                ),
              );
            }
            return handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'rows': <Map<String, dynamic>>[],
                  'page': 2,
                  'limit': 50,
                  'total': 73,
                  'totals': <String, dynamic>{},
                  'cost_available': false,
                },
              ),
            );
          },
        ),
      );

      final api = ReportsApi(client);
      const branch = '11111111-1111-1111-1111-111111111111';
      await api.dailyPunch(
        from: '2026-07-01',
        to: '2026-07-13',
        branchId: branch,
        search: '  Asha  ',
        page: 2,
        limit: 50,
        filters: const {'status': 'late'},
      );
      await api.workingHours(
        from: '2026-07-01',
        to: '2026-07-13',
        search: 'E001',
        page: 2,
        limit: 50,
      );
      await api.leaveTaken(
        from: '2026-07-01',
        to: '2026-07-13',
        page: 2,
        limit: 50,
        filters: const {'leave_type': 'Casual Leave', 'paid': 'true'},
      );
      await api.corrections(
        from: '2026-07-01',
        to: '2026-07-13',
        page: 2,
        limit: 50,
        filters: const {'reason_category': 'forgot_punch'},
      );
      final overtime = await api.overtime(
        from: '2026-07-01',
        to: '2026-07-13',
        search: 'HQ',
        page: 2,
        limit: 50,
      );
      await api.dailyPunchCsv(
        from: '2026-07-01',
        to: '2026-07-13',
        branchId: branch,
        search: 'Asha',
        filters: const {'status': 'late'},
      );
      final leaveTypes = await api.leaveTakenTypes(
        from: '2026-07-01',
        to: '2026-07-13',
        branchId: branch,
      );

      expect(overtime.total, 73);
      expect(leaveTypes, ['Casual Leave', 'Sick Leave']);
      expect(requests, hasLength(7));
      expect(requests[0].queryParameters, {
        'from': '2026-07-01',
        'to': '2026-07-13',
        'branch_id': branch,
        'search': 'Asha',
        'page': 2,
        'limit': 50,
        'status': 'late',
      });
      expect(requests[1].queryParameters, {
        'from': '2026-07-01',
        'to': '2026-07-13',
        'search': 'E001',
        'page': 2,
        'limit': 50,
      });
      expect(requests[2].queryParameters, {
        'from': '2026-07-01',
        'to': '2026-07-13',
        'page': 2,
        'limit': 50,
        'leave_type': 'Casual Leave',
        'paid': 'true',
      });
      expect(requests[3].queryParameters['reason_category'], 'forgot_punch');
      expect(requests[4].queryParameters['search'], 'HQ');
      expect(requests[5].queryParameters, {
        'from': '2026-07-01',
        'to': '2026-07-13',
        'branch_id': branch,
        'search': 'Asha',
        'status': 'late',
      });
      expect(requests[6].path, '/v1/reports/hr/leave-taken/options');
    },
  );
}
