import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

const _branchId = '11111111-1111-1111-1111-111111111111';
const _departmentId = '22222222-2222-2222-2222-222222222222';
const _designationId = '33333333-3333-3333-3333-333333333333';
const _leaveTypeId = '44444444-4444-4444-4444-444444444444';

void main() {
  test('approval queue forwards the complete exact 50-row scope', () async {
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
              data: const {'requests': [], 'total': 0, 'page': 2, 'limit': 50},
            ),
          );
        },
      ),
    );

    final result = await LeaveApi(client).queue(
      page: 2,
      limit: 50,
      status: 'pending',
      branchId: _branchId,
      departmentId: _departmentId,
      designationId: _designationId,
      from: '2026-07-01',
      to: '2026-07-31',
      leaveTypeId: _leaveTypeId,
      isHalfDay: false,
      search: '  Vipin  ',
    );

    expect(captured?.path, '/v1/leave/requests');
    expect(captured?.queryParameters, {
      'page': 2,
      'limit': 50,
      'exclude_self': true,
      'status': 'pending',
      'branch_id': _branchId,
      'department_id': _departmentId,
      'designation_id': _designationId,
      'from': '2026-07-01',
      'to': '2026-07-31',
      'leave_type_id': _leaveTypeId,
      'is_half_day': 'false',
      'search': 'Vipin',
    });
    expect(result.total, 0);
  });

  test('approval CSV carries the same terminal registry scope', () async {
    final client = ApiClient(AppState());
    RequestOptions? captured;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          captured = options;
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: const [65, 66],
            ),
          );
        },
      ),
    );

    final bytes = await LeaveApi(client).exportLeaveRequestsCsv(
      status: 'rejected',
      terminalOnly: true,
      branchId: _branchId,
      departmentId: _departmentId,
      designationId: _designationId,
      from: '2026-07-01',
      to: '2026-07-31',
      leaveTypeId: _leaveTypeId,
      isHalfDay: true,
      search: '  policy  ',
    );

    expect(captured?.path, '/v1/leave/requests/export');
    expect(captured?.queryParameters, {
      'exclude_self': true,
      'status': 'rejected',
      'status_group': 'terminal',
      'branch_id': _branchId,
      'department_id': _departmentId,
      'designation_id': _designationId,
      'from': '2026-07-01',
      'to': '2026-07-31',
      'leave_type_id': _leaveTypeId,
      'is_half_day': 'true',
      'search': 'policy',
    });
    expect(bytes, [65, 66]);
  });

  test(
    'approval catalogs are complete and scoped outside the row page',
    () async {
      final client = ApiClient(AppState());
      final captured = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            captured.add(options);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'branches': [
                    {'id': _branchId, 'name': 'Mohali'},
                  ],
                  'departments': [
                    {'id': _departmentId, 'name': 'Sales'},
                  ],
                  'designations': [
                    {'id': _designationId, 'name': 'Executive'},
                  ],
                  'leave_types': [
                    {'id': _leaveTypeId, 'name': 'Casual Leave'},
                  ],
                },
              ),
            );
          },
        ),
      );

      final api = LeaveApi(client);
      final options = await api.approvalFilterOptions(
        status: 'pending',
        from: '2026-07-01',
        to: '2026-07-31',
      );
      await api.approvalFilterOptions(
        terminalOnly: true,
        from: '2026-07-01',
        to: '2026-07-31',
      );

      expect(captured.first.path, '/v1/leave/requests/filter-options');
      expect(captured.first.queryParameters, {
        'status': 'pending',
        'exclude_self': 'true',
        'from': '2026-07-01',
        'to': '2026-07-31',
      });
      expect(captured.last.queryParameters, {
        'status_group': 'terminal',
        'exclude_self': 'true',
        'from': '2026-07-01',
        'to': '2026-07-31',
      });
      expect(options.branches, {_branchId: 'Mohali'});
      expect(options.departments, {_departmentId: 'Sales'});
      expect(options.designations, {_designationId: 'Executive'});
      expect(options.leaveTypes, {_leaveTypeId: 'Casual Leave'});
    },
  );
}
