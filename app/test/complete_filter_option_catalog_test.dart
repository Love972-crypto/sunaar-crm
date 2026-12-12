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
    'shared organization option catalogues exhaust every server page',
    () async {
      final client = ApiClient(AppState());
      final requestedPages = <String, List<int>>{};
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final page = (options.queryParameters['page'] as num).toInt();
            requestedPages.putIfAbsent(options.path, () => []).add(page);
            final indices = page == 1 ? const [1, 2] : const [3];
            Map<String, dynamic> row(int index) => switch (options.path) {
              '/v1/branches' => {
                'id': 'branch-$index',
                'name': 'Branch $index',
              },
              '/v1/departments' => {
                'id': 'department-$index',
                'name': 'Department $index',
                'branch_id': 'branch-1',
              },
              '/v1/designations' => {
                'id': 'designation-$index',
                'name': 'Designation $index',
                'department_id': 'department-1',
              },
              '/v1/shifts' => {
                'id': 'shift-$index',
                'name': 'Shift $index',
                'start_time': '09:00',
                'end_time': '18:00',
              },
              _ => throw StateError('unexpected path ${options.path}'),
            };
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': [for (final index in indices) row(index)],
                  'page': page,
                  'limit': 2,
                  'total': 3,
                },
              ),
            );
          },
        ),
      );

      final branches = await BranchApi(
        client,
      ).listAll(active: true, pageSize: 2);
      final departments = await DepartmentApi(
        client,
      ).listAll(active: true, pageSize: 2);
      final designations = await DesignationApi(
        client,
      ).listAll(active: true, pageSize: 2);
      final shifts = await ShiftApi(client).listAll(active: true, pageSize: 2);

      expect(branches.map((row) => row.id), [
        'branch-1',
        'branch-2',
        'branch-3',
      ]);
      expect(departments, hasLength(3));
      expect(designations, hasLength(3));
      expect(shifts, hasLength(3));
      for (final path in const [
        '/v1/branches',
        '/v1/departments',
        '/v1/designations',
        '/v1/shifts',
      ]) {
        expect(requestedPages[path], [1, 2]);
      }
    },
  );
}
