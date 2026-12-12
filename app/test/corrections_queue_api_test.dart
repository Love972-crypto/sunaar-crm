import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

const _branchId = '11111111-1111-1111-1111-111111111111';
const _departmentId = '22222222-2222-2222-2222-222222222222';
const _designationId = '33333333-3333-3333-3333-333333333333';

void main() {
  test('correction queue forwards the complete exact 50-row scope', () async {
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
                'corrections': [],
                'total': 71,
                'page': 2,
                'limit': 50,
              },
            ),
          );
        },
      ),
    );

    final result = await AttendanceApi(client).correctionsQueue(
      status: 'pending',
      branchId: _branchId,
      departmentId: _departmentId,
      designationId: _designationId,
      from: '2026-07-01',
      to: '2026-07-13',
      reasonCategory: 'wrong_time',
      search: '  Vipin  ',
      page: 2,
      limit: 50,
    );

    expect(captured?.path, '/v1/attendance/corrections');
    expect(captured?.queryParameters, {
      'status': 'pending',
      'branch_id': _branchId,
      'department_id': _departmentId,
      'designation_id': _designationId,
      'from': '2026-07-01',
      'to': '2026-07-13',
      'reason_category': 'wrong_time',
      'search': 'Vipin',
      'page': 2,
      'limit': 50,
    });
    expect(result.total, 71);
  });

  test('correction CSV carries the same terminal filter scope', () async {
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

    final bytes = await AttendanceApi(client).exportCorrectionsCsv(
      status: 'applied',
      branchId: _branchId,
      departmentId: _departmentId,
      designationId: _designationId,
      from: '2026-07-01',
      to: '2026-07-13',
      reasonCategory: 'on_duty',
      search: '  field visit  ',
    );

    expect(captured?.path, '/v1/attendance/corrections/export');
    expect(captured?.queryParameters, {
      'status': 'applied',
      'branch_id': _branchId,
      'department_id': _departmentId,
      'designation_id': _designationId,
      'from': '2026-07-01',
      'to': '2026-07-13',
      'reason_category': 'on_duty',
      'search': 'field visit',
    });
    expect(bytes, [65, 66]);
  });

  test('correction filter catalog is role and active-tab scoped', () async {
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
              },
            ),
          );
        },
      ),
    );

    final api = AttendanceApi(client);
    final pending = await api.correctionQueueFilterOptions(
      status: 'pending',
      from: '2026-07-01',
      to: '2026-07-13',
    );
    await api.correctionQueueFilterOptions(
      terminalOnly: true,
      from: '2026-07-01',
      to: '2026-07-13',
    );

    expect(captured.first.path, '/v1/attendance/corrections/filter-options');
    expect(captured.first.queryParameters, {
      'status': 'pending',
      'from': '2026-07-01',
      'to': '2026-07-13',
    });
    expect(captured.last.queryParameters, {
      'status_group': 'terminal',
      'from': '2026-07-01',
      'to': '2026-07-13',
    });
    expect(pending.branches, {_branchId: 'Mohali'});
    expect(pending.departments, {_departmentId: 'Sales'});
    expect(pending.designations, {_designationId: 'Executive'});
  });

  test('correction queue rejects a fractional exact total', () async {
    final client = ApiClient(AppState());
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: const {'corrections': [], 'total': 1.5},
          ),
        ),
      ),
    );

    await expectLater(
      AttendanceApi(client).correctionsQueue(),
      throwsA(isA<StateError>()),
    );
  });
}
