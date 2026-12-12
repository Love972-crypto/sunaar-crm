import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/automation_runs_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'run APIs forward identical Event, Outcome and Occurred predicates',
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
                data: options.path.endsWith('/event-types')
                    ? const {
                        'event_types': [
                          'customer.created',
                          'customer.birthday',
                          'task.completed',
                        ],
                      }
                    : options.queryParameters.containsKey('page')
                    ? const {'data': [], 'total': 0}
                    : const {'data': [], 'next_cursor': null},
              ),
            );
          },
        ),
      );
      final api = AutomationRunsApi(client);
      final from = DateTime.utc(2026, 7, 1);
      final to = DateTime.utc(2026, 7, 12, 23, 59, 59, 999);

      expect(await api.eventTypes(), [
        'customer.created',
        'customer.birthday',
        'task.completed',
      ]);
      await api.list(
        eventType: 'customer.birthday',
        outcomeState: 'blocked',
        from: from,
        to: to,
        cursor: 'opaque-cursor',
        limit: 50,
      );
      final page = await api.listPage(
        eventType: 'customer.birthday',
        outcomeState: 'blocked',
        from: from,
        to: to,
        page: 2,
        limit: 50,
      );

      expect(requests, hasLength(3));
      expect(requests[0].path, '/v1/automations/runs/event-types');
      expect(requests[1].path, '/v1/automations/runs');
      expect(requests[1].queryParameters, {
        'event_type': 'customer.birthday',
        'outcome_state': 'blocked',
        'from': '2026-07-01T00:00:00.000Z',
        'to': '2026-07-12T23:59:59.999Z',
        'cursor': 'opaque-cursor',
        'limit': 50,
      });
      expect(requests[2].queryParameters, {
        'event_type': 'customer.birthday',
        'outcome_state': 'blocked',
        'from': '2026-07-01T00:00:00.000Z',
        'to': '2026-07-12T23:59:59.999Z',
        'page': 2,
        'limit': 50,
      });
      expect(page.total, 0);
    },
  );

  test('event catalogue rejects mixed or malformed response values', () async {
    final client = ApiClient(AppState());
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: const {
              'event_types': ['customer.created', 7],
            },
          ),
        ),
      ),
    );

    await expectLater(
      AutomationRunsApi(client).eventTypes(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'unexpected_run_event_types_response',
        ),
      ),
    );
  });
}
