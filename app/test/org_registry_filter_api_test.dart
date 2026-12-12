import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/department_api.dart';
import 'package:anvatrix_crm/services/designation_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'organisation registry APIs forward complete filter and paging scopes',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'data': <Map<String, dynamic>>[],
                  'page': 1,
                  'limit': 50,
                  'total': 0,
                },
              ),
            );
          },
        ),
      );

      await BranchApi(client).listRegistry(
        search: '  HQ  ',
        active: false,
        geofence: 'missing',
        branchType: 'standard',
        page: 2,
        limit: 50,
      );
      await DepartmentApi(client).listRegistry(
        branchId: '11111111-1111-1111-1111-111111111111',
        search: '  Sales  ',
        active: true,
        headState: 'unassigned',
        page: 3,
        limit: 50,
      );
      await DesignationApi(client).listRegistry(
        departmentId: '22222222-2222-2222-2222-222222222222',
        branchId: '11111111-1111-1111-1111-111111111111',
        search: '  Manager  ',
        active: true,
        levelBand: 'four_to_six',
        page: 4,
        limit: 50,
      );
      await ShiftApi(client).listRegistry(
        search: '  Night  ',
        active: false,
        overnight: true,
        weeklyOffDay: '0',
        staffing: 'unassigned',
        page: 5,
        limit: 50,
      );

      expect(requests, hasLength(4));
      expect(requests[0].path, '/v1/branches');
      expect(requests[0].queryParameters, {
        'search': 'HQ',
        'active': 'false',
        'geofence': 'missing',
        'branch_type': 'standard',
        'page': 2,
        'limit': 50,
      });
      expect(requests[1].path, '/v1/departments');
      expect(requests[1].queryParameters, {
        'branch_id': '11111111-1111-1111-1111-111111111111',
        'search': 'Sales',
        'active': 'true',
        'head_state': 'unassigned',
        'page': 3,
        'limit': 50,
      });
      expect(requests[2].path, '/v1/designations');
      expect(requests[2].queryParameters, {
        'department_id': '22222222-2222-2222-2222-222222222222',
        'branch_id': '11111111-1111-1111-1111-111111111111',
        'search': 'Manager',
        'active': 'true',
        'level_band': 'four_to_six',
        'page': 4,
        'limit': 50,
      });
      expect(requests[3].path, '/v1/shifts');
      expect(requests[3].queryParameters, {
        'search': 'Night',
        'active': 'false',
        'overnight': 'true',
        'weekly_off_day': '0',
        'staffing': 'unassigned',
        'page': 5,
        'limit': 50,
      });
    },
  );
}
