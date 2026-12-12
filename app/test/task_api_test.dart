import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/task_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'task page forwards search and complete filter scope before paging',
    () async {
      final client = ApiClient(AppState());
      String? requestedPath;
      Map<String, dynamic>? requestedQuery;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestedPath = options.path;
            requestedQuery = Map<String, dynamic>.from(options.queryParameters);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'data': [
                    {
                      'id': 'task-1',
                      'title': 'Call procurement',
                      'type': 'call',
                      'status': 'pending',
                      'customer_id': 'lead-7',
                      'customer_name': 'Acme Industries',
                    },
                  ],
                  'page': 2,
                  'limit': 50,
                  'total': 57,
                  'filter_options': {
                    'leads': [
                      {'id': 'lead-7', 'name': 'Acme Industries'},
                    ],
                  },
                },
              ),
            );
          },
        ),
      );

      final result = await TaskApi(client).list(
        assignedTo: 'me',
        due: 'upcoming',
        query: '  Acme  ',
        type: 'call',
        dueFrom: DateTime(2026, 7, 1),
        dueTo: DateTime(2026, 7, 13),
        customerId: 'lead-7',
        page: 2,
        limit: 50,
      );

      expect(requestedPath, '/v1/tasks');
      expect(requestedQuery, {
        'assigned_to': 'me',
        'due': 'upcoming',
        'q': 'Acme',
        'type': 'call',
        'due_from': '2026-07-01',
        'due_to': '2026-07-13',
        'customer_id': 'lead-7',
        'page': 2,
        'limit': 50,
      });
      expect(result.total, 57);
      expect(result.items.single.customerId, 'lead-7');
      expect(result.items.single.customerName, 'Acme Industries');
      expect(result.leadOptions.single.name, 'Acme Industries');
    },
  );
}
